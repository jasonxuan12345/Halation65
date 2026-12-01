/**
 * @file test_identity_lut_accuracy.cpp
 * @brief M1 Step 1 验收压测 (ISSUE-M1-02)：恒等 33^3 LUT 插值误差与对角线连续性
 *
 * 验收门禁（对应 TRACKING_LIST.md ISSUE-M1-02）：
 *  1. 构造标准单位恒等 33^3 3D LUT（节点值严格等于归一化网格坐标）；
 *  2. 随机采样 100,000+ 归一化 RGB 坐标，覆盖全对角线 R=G=B、四面体分界面
 *     R=G / G=B / B=R、网格节点与极端 NaN/Inf 输入；
 *  3. SampleLutTetrahedral (FP32) 最大绝对误差 < 1e-6；
 *  4. SampleBakedLut33Tetrahedral (FP16) 最大绝对误差 < 5e-4，且沿对角线
 *     与四面体分界面方向无阶跃跳变（连续性扫描）。
 *
 * 附加加固覆盖（ISSUE-M1-04 软浮点转换验证）：
 *  5. Float32ToFloat16 / Float16ToFloat32 全 65536 位型穷举回环一致性；
 *  6. 次正规数偶数舍入边界（2^-25 / 1.5*2^-25 / 2^-24）与溢出 ties-to-even；
 *  7. 非默认 Domain 与退化 Domain 快速通道正确性（ISSUE-M1-05 契约前置）。
 */
#include "tetrahedral_ref.h"

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <limits>
#include <random>
#include <vector>

namespace {

using lut_engine::color::BakedLut33;
using lut_engine::color::Float16ToFloat32;
using lut_engine::color::Float32ToFloat16;
using lut_engine::color::ParsedCubeLut;
using lut_engine::color::SampleBakedLut33Tetrahedral;
using lut_engine::color::SampleLutTetrahedral;
using lut_engine::color::Vec3f;

constexpr float kFp32Tolerance = 1.0e-6f;  ///< ISSUE-M1-02 门禁: FP32 误差 < 1e-6
constexpr float kFp16Tolerance = 5.0e-4f;  ///< ISSUE-M1-02 门禁: FP16 误差 < 5e-4

/// 对角线 / 分界面连续性扫描的单步差分上限（FP16 [0.5,1) 区间 ulp ≈ 4.883e-4 + 噪声余量）
constexpr float kContinuityDeltaBound = 6.0e-4f;

int g_failed_checks = 0;

void Check(bool passed, const char* label) {
    std::printf("  [%s] %s\n", passed ? "PASS" : "FAIL", label);
    if (!passed) {
        g_failed_checks++;
    }
}

/// 恒等 LUT: 节点输出值严格等于该节点的归一化网格坐标
ParsedCubeLut MakeIdentityCubeLut(uint32_t n) {
    ParsedCubeLut lut;
    lut.dimension = n;
    lut.grid.resize(static_cast<size_t>(n) * n * n);
    const float max_idx = static_cast<float>(n - 1u);
    for (uint32_t ib = 0; ib < n; ++ib) {
        for (uint32_t ig = 0; ig < n; ++ig) {
            for (uint32_t ir = 0; ir < n; ++ir) {
                const size_t idx = (static_cast<size_t>(ib) * n + ig) * n + ir;
                lut.grid[idx] = Vec3f(
                    static_cast<float>(ir) / max_idx,
                    static_cast<float>(ig) / max_idx,
                    static_cast<float>(ib) / max_idx);
            }
        }
    }
    return lut;
}

/// 恒等 33^3 RGBA16F 烘焙 LUT（经 IEEE 754 FP16 编解码）
BakedLut33 MakeIdentityBakedLut33() {
    BakedLut33 baked{};
    constexpr uint32_t kDim = BakedLut33::kDim;
    const float max_idx = static_cast<float>(kDim - 1u);
    for (uint32_t ib = 0; ib < kDim; ++ib) {
        for (uint32_t ig = 0; ig < kDim; ++ig) {
            for (uint32_t ir = 0; ir < kDim; ++ir) {
                const size_t idx = (static_cast<size_t>(ib) * kDim + ig) * kDim + ir;
                baked.rgba16f[idx * 4u + 0u] =
                    Float32ToFloat16(static_cast<float>(ir) / max_idx);
                baked.rgba16f[idx * 4u + 1u] =
                    Float32ToFloat16(static_cast<float>(ig) / max_idx);
                baked.rgba16f[idx * 4u + 2u] =
                    Float32ToFloat16(static_cast<float>(ib) / max_idx);
                baked.rgba16f[idx * 4u + 3u] = 0u;
            }
        }
    }
    return baked;
}

float MaxChannelDiff(const Vec3f& sampled, const Vec3f& reference) {
    const float dr = std::fabs(sampled.r - reference.r);
    const float dg = std::fabs(sampled.g - reference.g);
    const float db = std::fabs(sampled.b - reference.b);
    return dr > dg ? (dr > db ? dr : db) : (dg > db ? dg : db);
}

bool AllFinite(const Vec3f& v) {
    return std::isfinite(v.r) && std::isfinite(v.g) && std::isfinite(v.b);
}

bool InUnitRange(const Vec3f& v) {
    return v.r >= -kFp32Tolerance && v.r <= 1.0f + kFp32Tolerance
        && v.g >= -kFp32Tolerance && v.g <= 1.0f + kFp32Tolerance
        && v.b >= -kFp32Tolerance && v.b <= 1.0f + kFp32Tolerance;
}

/// 逐点压测一批采样点，返回最大误差并同步更新 pass/fail 计数
float RunSampleSuite(const char* label, const std::vector<Vec3f>& points,
                     const ParsedCubeLut& identity, const BakedLut33& baked_identity,
                     float fp32_max[], float fp16_max[]) {
    float local_fp32_max = 0.0f;
    float local_fp16_max = 0.0f;
    for (const Vec3f& p : points) {
        const Vec3f out32 = SampleLutTetrahedral(identity, p);
        const Vec3f out16 = SampleBakedLut33Tetrahedral(baked_identity, p);
        const float err32 = MaxChannelDiff(out32, p);
        const float err16 = MaxChannelDiff(out16, p);
        if (err32 > local_fp32_max) {
            local_fp32_max = err32;
        }
        if (err16 > local_fp16_max) {
            local_fp16_max = err16;
        }
    }
    if (local_fp32_max > fp32_max[0]) {
        fp32_max[0] = local_fp32_max;
    }
    if (local_fp16_max > fp16_max[0]) {
        fp16_max[0] = local_fp16_max;
    }
    std::printf("    %-34s n=%7zu  FP32 max=%.3e  FP16 max=%.3e\n",
                label, points.size(),
                static_cast<double>(local_fp32_max),
                static_cast<double>(local_fp16_max));
    return local_fp32_max;
}

} // namespace

int main() {
    std::printf("=== Halation65 M1 Step 1 Acceptance (ISSUE-M1-02) ===\n");
    std::printf("Tolerances: FP32 < %.1e, FP16 < %.1e\n\n",
                static_cast<double>(kFp32Tolerance), static_cast<double>(kFp16Tolerance));

    const ParsedCubeLut identity = MakeIdentityCubeLut(33u);
    const BakedLut33 baked_identity = MakeIdentityBakedLut33();

    // ---------------------------------------------------------------
    // [Gate 0] 网格节点位级精确性：恒等 LUT 节点处必须 100% 零浮点漂移
    // ---------------------------------------------------------------
    std::printf("[Gate 0] Grid-node bit-exactness (all 35937 nodes)\n");
    bool nodes_bit_exact = true;
    for (uint32_t ib = 0; ib < 33u && nodes_bit_exact; ++ib) {
        for (uint32_t ig = 0; ig < 33u && nodes_bit_exact; ++ig) {
            for (uint32_t ir = 0; ir < 33u && nodes_bit_exact; ++ir) {
                const Vec3f coord(
                    static_cast<float>(ir) / 32.0f,
                    static_cast<float>(ig) / 32.0f,
                    static_cast<float>(ib) / 32.0f);
                const Vec3f out = SampleLutTetrahedral(identity, coord);
                const Vec3f ref = SampleBakedLut33Tetrahedral(baked_identity, coord);
                if (out.r != coord.r || out.g != coord.g || out.b != coord.b
                    || ref.r != coord.r || ref.g != coord.g || ref.b != coord.b) {
                    nodes_bit_exact = false;
                }
            }
        }
    }
    Check(nodes_bit_exact, "35937 nodes bit-exact (FP32 & FP16 baked)");

    // ---------------------------------------------------------------
    // [Gate 1] 随机采样 100,000 点 (FP32 < 1e-6 / FP16 < 5e-4)
    // ---------------------------------------------------------------
    std::printf("[Gate 1] 100k uniform random samples\n");
    std::mt19937_64 rng(0x48616C61363555ULL); // "Hala65U" 固定种子，可复现
    std::uniform_real_distribution<float> uni01(0.0f, 1.0f);
    float fp32_max = 0.0f;
    float fp16_max = 0.0f;
    {
        std::vector<Vec3f> random_points;
        random_points.reserve(100000u);
        for (uint32_t i = 0; i < 100000u; ++i) {
            random_points.emplace_back(uni01(rng), uni01(rng), uni01(rng));
        }
        RunSampleSuite("uniform random", random_points, identity,
                       baked_identity, &fp32_max, &fp16_max);
    }
    Check(fp32_max < kFp32Tolerance, "FP32 random max err < 1e-6");
    Check(fp16_max < kFp16Tolerance, "FP16 random max err < 5e-4");

    // ---------------------------------------------------------------
    // [Gate 2] 结构化靶向集：全对角线 + 四面体分界面 (R=G / G=B / B=R)
    // ---------------------------------------------------------------
    std::printf("[Gate 2] Targeted: diagonal & tetrahedral interface planes\n");
    fp32_max = 0.0f;
    fp16_max = 0.0f;
    {
        std::vector<Vec3f> diag;
        std::vector<Vec3f> plane_rg;
        std::vector<Vec3f> plane_gb;
        std::vector<Vec3f> plane_br;
        diag.reserve(20000u);
        plane_rg.reserve(20000u);
        plane_gb.reserve(20000u);
        plane_br.reserve(20000u);
        for (uint32_t i = 0; i < 20000u; ++i) {
            const float a = uni01(rng);
            const float b = uni01(rng);
            diag.emplace_back(a, a, a);
            plane_rg.emplace_back(a, a, b);
            plane_gb.emplace_back(b, a, a);
            plane_br.emplace_back(a, b, a);
        }
        RunSampleSuite("diagonal R=G=B", diag, identity, baked_identity,
                       &fp32_max, &fp16_max);
        RunSampleSuite("plane R=G", plane_rg, identity, baked_identity,
                       &fp32_max, &fp16_max);
        RunSampleSuite("plane G=B", plane_gb, identity, baked_identity,
                       &fp32_max, &fp16_max);
        RunSampleSuite("plane B=R", plane_br, identity, baked_identity,
                       &fp32_max, &fp16_max);
    }
    Check(fp32_max < kFp32Tolerance, "FP32 targeted max err < 1e-6");
    Check(fp16_max < kFp16Tolerance, "FP16 targeted max err < 5e-4");

    // ---------------------------------------------------------------
    // [Gate 3] 对角线 / 分界面连续性扫描（无阶跃跳变 + 单调性）
    // ---------------------------------------------------------------
    std::printf("[Gate 3] Diagonal & interface continuity sweep\n");
    {
        constexpr uint32_t kSteps = 1000000u;
        const float dt = 1.0f / static_cast<float>(kSteps);
        bool monotonic = true;
        bool delta_ok = true;
        Vec3f prev(0.0f, 0.0f, 0.0f);
        for (uint32_t i = 1u; i <= kSteps; ++i) {
            const float t = static_cast<float>(i) * dt;
            const Vec3f out = SampleBakedLut33Tetrahedral(baked_identity, Vec3f(t, t, t));
            if (out.r < prev.r || out.g < prev.g || out.b < prev.b) {
                monotonic = false;
            }
            if (std::fabs(out.r - prev.r) > kContinuityDeltaBound
                || std::fabs(out.g - prev.g) > kContinuityDeltaBound
                || std::fabs(out.b - prev.b) > kContinuityDeltaBound) {
                delta_ok = false;
            }
            prev = out;
        }
        Check(monotonic, "diagonal monotonic non-decreasing");
        Check(delta_ok, "diagonal step delta <= 6e-4 (no stair jump)");

        // R=G 分界面横扫：相等分量触发稳定排序网络的 R 优先级链
        const float fixed_b = 0.3719f;
        bool plane_delta_ok = true;
        Vec3f prev_plane = SampleBakedLut33Tetrahedral(
            baked_identity, Vec3f(0.0f, 0.0f, fixed_b));
        for (uint32_t i = 1u; i <= kSteps; ++i) {
            const float t = static_cast<float>(i) * dt;
            const Vec3f out = SampleBakedLut33Tetrahedral(
                baked_identity, Vec3f(t, t, fixed_b));
            if (std::fabs(out.r - prev_plane.r) > kContinuityDeltaBound
                || std::fabs(out.g - prev_plane.g) > kContinuityDeltaBound
                || std::fabs(out.b - prev_plane.b) > kContinuityDeltaBound) {
                plane_delta_ok = false;
            }
            prev_plane = out;
        }
        Check(plane_delta_ok, "R=G plane step delta <= 6e-4");

        // 分界面跨越对：关于 R=G 平面对称的近邻点输出差应有界
        bool straddle_ok = true;
        for (uint32_t i = 0; i < 20000u; ++i) {
            const float x = uni01(rng);
            const float z = uni01(rng);
            constexpr float kEps = 1.0e-4f;
            const Vec3f p_plus = SampleBakedLut33Tetrahedral(
                baked_identity, Vec3f(x + kEps, x, z));
            const Vec3f p_minus = SampleBakedLut33Tetrahedral(
                baked_identity, Vec3f(x - kEps, x, z));
            if (MaxChannelDiff(p_plus, p_minus) > kContinuityDeltaBound) {
                straddle_ok = false;
            }
        }
        Check(straddle_ok, "R=G straddle pairs bounded");
    }

    // ---------------------------------------------------------------
    // [Gate 4] 极端输入健壮性：NaN / +/-Inf / 极端有限值
    // ---------------------------------------------------------------
    std::printf("[Gate 4] NaN / Inf robustness\n");
    {
        const float nan_v = std::numeric_limits<float>::quiet_NaN();
        const float inf_v = std::numeric_limits<float>::infinity();
        const Vec3f extreme_inputs[] = {
            Vec3f(nan_v, nan_v, nan_v),
            Vec3f(0.5f, nan_v, 0.2f),
            Vec3f(inf_v, -inf_v, 0.5f),
            Vec3f(0.5f, inf_v, nan_v),
            Vec3f(-1.0e30f, 1.0e30f, -1.0e-30f),
            Vec3f(-1.0f, 2.0f, 0.5f),
        };
        bool robust = true;
        for (const Vec3f& p : extreme_inputs) {
            const Vec3f out32 = SampleLutTetrahedral(identity, p);
            const Vec3f out16 = SampleBakedLut33Tetrahedral(baked_identity, p);
            if (!AllFinite(out32) || !InUnitRange(out32)
                || !AllFinite(out16) || !InUnitRange(out16)) {
                robust = false;
            }
        }
        Check(robust, "NaN/Inf/extreme inputs -> finite & clamped [0,1]");
    }

    // ---------------------------------------------------------------
    // [Gate 5] 非默认 Domain 精度 + 退化 Domain 快速通道 (ISSUE-M1-05 前置)
    // ---------------------------------------------------------------
    std::printf("[Gate 5] Non-default & degenerate domain\n");
    {
        ParsedCubeLut wide = MakeIdentityCubeLut(33u);
        wide.domain_min = Vec3f(-1.0f, -1.0f, -1.0f);
        wide.domain_max = Vec3f(2.0f, 2.0f, 2.0f);
        wide.UpdateDomainInvSpan();
        std::uniform_real_distribution<float> uni_wide(-1.0f, 2.0f);
        float wide_max_err = 0.0f;
        for (uint32_t i = 0; i < 50000u; ++i) {
            const float x = uni_wide(rng);
            const float y = uni_wide(rng);
            const float z = uni_wide(rng);
            const Vec3f out = SampleLutTetrahedral(wide, Vec3f(x, y, z));
            const Vec3f expected(
                (x + 1.0f) / 3.0f, (y + 1.0f) / 3.0f, (z + 1.0f) / 3.0f);
            const float err = MaxChannelDiff(out, expected);
            if (err > wide_max_err) {
                wide_max_err = err;
            }
        }
        std::printf("    domain [-1,2] max err = %.3e\n",
                    static_cast<double>(wide_max_err));
        Check(wide_max_err < kFp32Tolerance, "domain [-1,2] max err < 1e-6");

        // 退化 Domain (span <= 1e-6)：inv_span 归零，必须零除法透传且无 NaN
        ParsedCubeLut degenerate = MakeIdentityCubeLut(33u);
        degenerate.domain_min = Vec3f(0.5f, 0.5f, 0.5f);
        degenerate.domain_max = Vec3f(0.5f, 0.5f, 0.5f);
        degenerate.UpdateDomainInvSpan();
        bool degenerate_ok = true;
        for (uint32_t i = 0; i < 1000u; ++i) {
            const Vec3f out = SampleLutTetrahedral(
                degenerate, Vec3f(uni01(rng), uni01(rng), uni01(rng)));
            if (!AllFinite(out) || !InUnitRange(out)) {
                degenerate_ok = false;
            }
        }
        Check(degenerate_ok, "degenerate domain no div-by-zero, finite output");
    }

    // ---------------------------------------------------------------
    // [Gate 6] FP16 转换：全 65536 位型穷举回环 + 已知向量 + 次正规偶数舍入
    // ---------------------------------------------------------------
    std::printf("[Gate 6] FP16 conversion exhaustive roundtrip\n");
    {
        bool roundtrip_ok = true;
        for (uint32_t h = 0u; h <= 0xFFFFu; ++h) {
            const uint16_t bits = static_cast<uint16_t>(h);
            const float f = Float16ToFloat32(bits);
            if (std::isnan(f)) {
                // NaN 载荷允许静默化归一，但必须保持 NaN 与符号
                if (!std::isnan(Float16ToFloat32(Float32ToFloat16(f)))) {
                    roundtrip_ok = false;
                    break;
                }
            } else if (Float32ToFloat16(f) != bits) {
                roundtrip_ok = false;
                std::printf("    roundtrip mismatch at 0x%04X\n",
                            static_cast<unsigned>(bits));
                break;
            }
        }
        Check(roundtrip_ok, "all 65536 FP16 bit patterns roundtrip bit-exact");

        // 已知值向量（含被修补的次正规偶数舍入边界）
        struct KnownPair { float f32; uint16_t f16; const char* note; };
        const KnownPair known[] = {
            {0.0f,        0x0000u, "+0.0"},
            {-0.0f,       0x8000u, "-0.0"},
            {1.0f,        0x3C00u, "1.0"},
            {-1.0f,       0xBC00u, "-1.0"},
            {0.5f,        0x3800u, "0.5"},
            {2.0f,        0x4000u, "2.0"},
            {65504.0f,    0x7BFFu, "max finite"},
            {65520.0f,    0x7C00u, "ties-to-even overflow -> inf"},
            {6.1035156e-5f,  0x0400u, "2^-14 (min normal)"},
            {3.0517578e-5f,  0x0200u, "2^-15 (mid subnormal)"},
            {5.9604645e-8f,  0x0001u, "2^-24 (min subnormal)"},
            {2.9802322e-8f,  0x0000u, "2^-25 tie -> zero (even)"},
            {4.4703484e-8f,  0x0001u, "1.5*2^-25 -> carry to 1"},
        };
        bool known_ok = true;
        for (const KnownPair& k : known) {
            const uint16_t got = Float32ToFloat16(k.f32);
            if (got != k.f16) {
                known_ok = false;
                std::printf("    known-vector FAIL %-28s got=0x%04X want=0x%04X\n",
                            k.note, static_cast<unsigned>(got),
                            static_cast<unsigned>(k.f16));
            }
        }
        Check(known_ok, "known vectors (subnormal RNE + overflow tie)");

        // 正数域 FP32->FP16 单调性采样扫描
        bool monotonic_conv = true;
        uint16_t prev_h = Float32ToFloat16(0.0f);
        for (uint32_t i = 1u; i <= 2000000u; ++i) {
            const float x = static_cast<float>(i) * 3.0e-2f;
            if (x > 65504.0f) {
                break;
            }
            const uint16_t h = Float32ToFloat16(x);
            if (h < prev_h) {
                monotonic_conv = false;
                break;
            }
            prev_h = h;
        }
        Check(monotonic_conv, "FP32->FP16 monotonic on positive range");
    }

    // ---------------------------------------------------------------
    // 汇总
    // ---------------------------------------------------------------
    std::printf("\n=== Verdict: %s (%d failed check(s)) ===\n",
                g_failed_checks == 0 ? "ACCEPTED" : "REJECTED", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}
