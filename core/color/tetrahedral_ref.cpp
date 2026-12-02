#include "tetrahedral_ref.h"
#include <algorithm>
#include <cmath>

namespace lut_engine::color {

namespace {

/**
 * @brief NaN 安全的 [0, 1] 钳制函数
 * 当 v <= 0.0f 或 v 为 NaN 时 (!(v > 0.0f) 为 true) 确定性返回 0.0f，
 * 彻底杜绝后续 static_cast<uint32_t> 在 UBSan 下触发浮点转整数未定义行为。
 */
inline float Clamp01(float v) noexcept {
    if (!(v > 0.0f)) {
        return 0.0f;
    }
    return (v < 1.0f) ? v : 1.0f;
}

inline float NormalizeChannelFast(
    float val, float min_v, float max_v, float inv_span, bool has_precomputed_inv) noexcept {
    // 99.9% 标准 .cube 快速通道：默认 [0, 1] 定义域零减法、零除法
    if (min_v == 0.0f && max_v == 1.0f) {
        return Clamp01(val);
    }
    if (has_precomputed_inv) {
        return (inv_span > 0.0f) ? Clamp01((val - min_v) * inv_span) : Clamp01(val);
    }
    const float span = max_v - min_v;
    if (!(span > 1e-6f)) {
        return Clamp01(val);
    }
    return Clamp01((val - min_v) / span);
}

/**
 * @brief 无分支四面体排序结果（一维步长偏移 + 递推小数余量）
 *
 * 【GPU Pass 1 GLSL 同构契约】：
 * 采用主对角线 (0,0,0)->(1,1,1) 共享的 Kuhn 6-四面体剖分，相等分量时严格保持 R >= G >= B 优先级，
 * 确保任意中性灰输入 (R == G == B) 100% 仅沿主对角线相邻灰阶节点做一维线性插值，零色度串扰。
 */
struct BranchlessTetraPlan {
    float f0;      ///< f_max
    float f1;      ///< f_mid
    float f2;      ///< f_min
    size_t off_v1; ///< d_max
    size_t off_v2; ///< d_max + d_mid
    size_t off_v3; ///< d_max + d_mid + d_min (即 c111 相对 c000 的偏移)
};

inline BranchlessTetraPlan BuildBranchlessTetraPlan(
    float fr, float fg, float fb,
    size_t dr, size_t dg, size_t db) noexcept {

    float f0 = fr, f1 = fg, f2 = fb;
    size_t d0 = dr, d1 = dg, d2 = db;

    // 稳定无分支比较交换器：严格 '<' 确保相等时不交换，100% 复现 R -> G -> B 优先级链
    auto cswap = [](float& fa, size_t& da, float& fb_in, size_t& db_in) noexcept {
        const bool do_swap = (fa < fb_in);
        const float tf = do_swap ? fb_in : fa;
        const size_t td = do_swap ? db_in : da;
        fb_in = do_swap ? fa : fb_in;
        db_in = do_swap ? da : db_in;
        fa = tf;
        da = td;
    };

    // 3 比较器排序网络 (编译为 ARM FCSEL/CSEL 或 x86 CMOV，0 分支跳转)
    cswap(f0, d0, f1, d1);
    cswap(f1, d1, f2, d2);
    cswap(f0, d0, f1, d1);

    const size_t v1 = d0;
    const size_t v2 = d0 + d1;
    const size_t v3 = v2 + d2;
    return {f0, f1, f2, v1, v2, v3};
}

} // namespace

Vec3f SampleLutTetrahedral(const ParsedCubeLut& lut, Vec3f rgb) noexcept {
    const uint32_t N = lut.dimension;
    const size_t n_sz = static_cast<size_t>(N);
    // 防御 N < 2 或超大恶意维度导致 N^3 整数溢出及越界访问
    if (N < 2u || N > 1024u || lut.grid.size() < n_sz * n_sz * n_sz) {
        return rgb;
    }

    const float u = NormalizeChannelFast(
        rgb.r, lut.domain_min.r, lut.domain_max.r, lut.domain_inv_span.r, lut.has_custom_domain);
    const float v = NormalizeChannelFast(
        rgb.g, lut.domain_min.g, lut.domain_max.g, lut.domain_inv_span.g, lut.has_custom_domain);
    const float w = NormalizeChannelFast(
        rgb.b, lut.domain_min.b, lut.domain_max.b, lut.domain_inv_span.b, lut.has_custom_domain);

    const uint32_t max_u = N - 1u;
    const float max_idx = static_cast<float>(max_u);
    const float pr = u * max_idx;
    const float pg = v * max_idx;
    const float pb = w * max_idx;

    const uint32_t i0r = std::min(static_cast<uint32_t>(pr), max_u);
    const uint32_t i0g = std::min(static_cast<uint32_t>(pg), max_u);
    const uint32_t i0b = std::min(static_cast<uint32_t>(pb), max_u);

    const uint32_t i1r = std::min(i0r + 1u, max_u);
    const uint32_t i1g = std::min(i0g + 1u, max_u);
    const uint32_t i1b = std::min(i0b + 1u, max_u);

    const float fr = pr - static_cast<float>(i0r);
    const float fg = pg - static_cast<float>(i0g);
    const float fb = pb - static_cast<float>(i0b);

    // .cube 规范：Red 轴变化最快，基础下标 base = (i0b * N + i0g) * N + i0r
    const size_t stride_g = n_sz;
    const size_t stride_b = n_sz * n_sz;
    const size_t base_idx = (static_cast<size_t>(i0b) * n_sz + static_cast<size_t>(i0g)) * n_sz
                          + static_cast<size_t>(i0r);

    const size_t dr = static_cast<size_t>(i1r - i0r);
    const size_t dg = static_cast<size_t>(i1g - i0g) * stride_g;
    const size_t db = static_cast<size_t>(i1b - i0b) * stride_b;

    const auto plan = BuildBranchlessTetraPlan(fr, fg, fb, dr, dg, db);

    const Vec3f& c000 = lut.grid[base_idx];
    const Vec3f& cv1  = lut.grid[base_idx + plan.off_v1];
    const Vec3f& cv2  = lut.grid[base_idx + plan.off_v2];
    const Vec3f& c111 = lut.grid[base_idx + plan.off_v3];

    // 递推差分 FMA 形式：平坦常数区 100% 零浮点舍入漂移，且仅需 3 条向量融合乘加指令
    return c000 + plan.f0 * (cv1 - c000) + plan.f1 * (cv2 - cv1) + plan.f2 * (c111 - cv2);
}

Vec3f SampleBakedLut33Tetrahedral(const BakedLut33& baked, Vec3f rgb) noexcept {
    constexpr uint32_t kDim = BakedLut33::kDim; // 33
    constexpr uint32_t kMaxU = kDim - 1u;       // 32
    constexpr float kMaxIdx = static_cast<float>(kMaxU);
    constexpr size_t kStrideG = static_cast<size_t>(kDim);
    constexpr size_t kStrideB = static_cast<size_t>(kDim * kDim);

    const float u = Clamp01(rgb.r);
    const float v = Clamp01(rgb.g);
    const float w = Clamp01(rgb.b);

    const float pr = u * kMaxIdx;
    const float pg = v * kMaxIdx;
    const float pb = w * kMaxIdx;

    const uint32_t i0r = std::min(static_cast<uint32_t>(pr), kMaxU);
    const uint32_t i0g = std::min(static_cast<uint32_t>(pg), kMaxU);
    const uint32_t i0b = std::min(static_cast<uint32_t>(pb), kMaxU);

    const uint32_t i1r = std::min(i0r + 1u, kMaxU);
    const uint32_t i1g = std::min(i0g + 1u, kMaxU);
    const uint32_t i1b = std::min(i0b + 1u, kMaxU);

    const float fr = pr - static_cast<float>(i0r);
    const float fg = pg - static_cast<float>(i0g);
    const float fb = pb - static_cast<float>(i0b);

    const size_t base_node = (static_cast<size_t>(i0b) * kStrideG + static_cast<size_t>(i0g)) * kStrideG
                           + static_cast<size_t>(i0r);

    const size_t dr = static_cast<size_t>(i1r - i0r);
    const size_t dg = static_cast<size_t>(i1g - i0g) * kStrideG;
    const size_t db = static_cast<size_t>(i1b - i0b) * kStrideB;

    const auto plan = BuildBranchlessTetraPlan(fr, fg, fb, dr, dg, db);

    auto read_baked_node = [&](size_t node_idx) noexcept -> Vec3f {
        const size_t offset = node_idx * 4u;
        return {
            Float16ToFloat32(baked.rgba16f[offset + 0u]),
            Float16ToFloat32(baked.rgba16f[offset + 1u]),
            Float16ToFloat32(baked.rgba16f[offset + 2u])
        };
    };

    const Vec3f c000 = read_baked_node(base_node);
    const Vec3f cv1  = read_baked_node(base_node + plan.off_v1);
    const Vec3f cv2  = read_baked_node(base_node + plan.off_v2);
    const Vec3f c111 = read_baked_node(base_node + plan.off_v3);

    return c000 + plan.f0 * (cv1 - c000) + plan.f1 * (cv2 - cv1) + plan.f2 * (c111 - cv2);
}

} // namespace lut_engine::color
