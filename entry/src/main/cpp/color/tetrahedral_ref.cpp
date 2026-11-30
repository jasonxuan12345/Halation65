#include "tetrahedral_ref.h"
#include <algorithm>
#include <cmath>

namespace lut_engine::color {

namespace {

inline float Clamp01(float v) noexcept {
    return std::max(0.0f, std::min(1.0f, v));
}

inline float SafeNormalizeDomain(float val, float min_v, float max_v) noexcept {
    const float span = max_v - min_v;
    if (span <= 1e-6f) {
        return Clamp01(val);
    }
    return Clamp01((val - min_v) / span);
}

struct TetraWeightsAndOffsets {
    float w0;
    float w1;
    float w2;
    float w3;
    uint32_t v1_r, v1_g, v1_b;
    uint32_t v2_r, v2_g, v2_b;
};

inline TetraWeightsAndOffsets ComputeTetrahedralWeightsAndOffsets(
    float fr, float fg, float fb,
    uint32_t i0r, uint32_t i0g, uint32_t i0b,
    uint32_t i1r, uint32_t i1g, uint32_t i1b) noexcept {

    TetraWeightsAndOffsets res;

    // 严格互斥6分支排序置换，确保对角线 fr == fg == fb 时绝对平滑连续
    if (fr >= fg) {
        if (fg >= fb) {
            // fr >= fg >= fb
            res.w0 = 1.0f - fr;
            res.w1 = fr - fg;
            res.w2 = fg - fb;
            res.w3 = fb;
            res.v1_r = i1r; res.v1_g = i0g; res.v1_b = i0b; // (1, 0, 0)
            res.v2_r = i1r; res.v2_g = i1g; res.v2_b = i0b; // (1, 1, 0)
        } else if (fr >= fb) {
            // fr >= fb > fg
            res.w0 = 1.0f - fr;
            res.w1 = fr - fb;
            res.w2 = fb - fg;
            res.w3 = fg;
            res.v1_r = i1r; res.v1_g = i0g; res.v1_b = i0b; // (1, 0, 0)
            res.v2_r = i1r; res.v2_g = i0g; res.v2_b = i1b; // (1, 0, 1)
        } else {
            // fb > fr >= fg
            res.w0 = 1.0f - fb;
            res.w1 = fb - fr;
            res.w2 = fr - fg;
            res.w3 = fg;
            res.v1_r = i0r; res.v1_g = i0g; res.v1_b = i1b; // (0, 0, 1)
            res.v2_r = i1r; res.v2_g = i0g; res.v2_b = i1b; // (1, 0, 1)
        }
    } else {
        if (fr >= fb) {
            // fg > fr >= fb
            res.w0 = 1.0f - fg;
            res.w1 = fg - fr;
            res.w2 = fr - fb;
            res.w3 = fb;
            res.v1_r = i0r; res.v1_g = i1g; res.v1_b = i0b; // (0, 1, 0)
            res.v2_r = i1r; res.v2_g = i1g; res.v2_b = i0b; // (1, 1, 0)
        } else if (fg >= fb) {
            // fg >= fb > fr
            res.w0 = 1.0f - fg;
            res.w1 = fg - fb;
            res.w2 = fb - fr;
            res.w3 = fr;
            res.v1_r = i0r; res.v1_g = i1g; res.v1_b = i0b; // (0, 1, 0)
            res.v2_r = i0r; res.v2_g = i1g; res.v2_b = i1b; // (0, 1, 1)
        } else {
            // fb > fg > fr
            res.w0 = 1.0f - fb;
            res.w1 = fb - fg;
            res.w2 = fg - fr;
            res.w3 = fr;
            res.v1_r = i0r; res.v1_g = i0g; res.v1_b = i1b; // (0, 0, 1)
            res.v2_r = i0r; res.v2_g = i1g; res.v2_b = i1b; // (0, 1, 1)
        }
    }

    return res;
}

} // namespace

Vec3f SampleLutTetrahedral(const ParsedCubeLut& lut, Vec3f rgb) noexcept {
    const uint32_t N = lut.dimension;
    if (N < 2u || lut.grid.size() < static_cast<size_t>(N * N * N)) {
        return rgb;
    }

    const float u = SafeNormalizeDomain(rgb.r, lut.domain_min.r, lut.domain_max.r);
    const float v = SafeNormalizeDomain(rgb.g, lut.domain_min.g, lut.domain_max.g);
    const float w = SafeNormalizeDomain(rgb.b, lut.domain_min.b, lut.domain_max.b);

    const float max_idx = static_cast<float>(N - 1u);
    const float pr = u * max_idx;
    const float pg = v * max_idx;
    const float pb = w * max_idx;

    const uint32_t i0r = std::min(static_cast<uint32_t>(pr), N - 1u);
    const uint32_t i0g = std::min(static_cast<uint32_t>(pg), N - 1u);
    const uint32_t i0b = std::min(static_cast<uint32_t>(pb), N - 1u);

    const uint32_t i1r = std::min(i0r + 1u, N - 1u);
    const uint32_t i1g = std::min(i0g + 1u, N - 1u);
    const uint32_t i1b = std::min(i0b + 1u, N - 1u);

    const float fr = pr - static_cast<float>(i0r);
    const float fg = pg - static_cast<float>(i0g);
    const float fb = pb - static_cast<float>(i0b);

    const auto t = ComputeTetrahedralWeightsAndOffsets(fr, fg, fb, i0r, i0g, i0b, i1r, i1g, i1b);

    // .cube 规范：Red 最快变化，线性索引 = (ib * N + ig) * N + ir
    auto node_at = [&](uint32_t r, uint32_t g, uint32_t b) noexcept -> const Vec3f& {
        const size_t idx = static_cast<size_t>((b * N + g) * N + r);
        return lut.grid[idx];
    };

    const Vec3f& c000 = node_at(i0r, i0g, i0b);
    const Vec3f& cv1  = node_at(t.v1_r, t.v1_g, t.v1_b);
    const Vec3f& cv2  = node_at(t.v2_r, t.v2_g, t.v2_b);
    const Vec3f& c111 = node_at(i1r, i1g, i1b);

    return (t.w0 * c000) + (t.w1 * cv1) + (t.w2 * cv2) + (t.w3 * c111);
}

Vec3f SampleBakedLut33Tetrahedral(const BakedLut33& baked, Vec3f rgb) noexcept {
    constexpr uint32_t kDim = BakedLut33::kDim; // 33
    constexpr float kMaxIdx = static_cast<float>(kDim - 1u); // 32.0f

    const float u = Clamp01(rgb.r);
    const float v = Clamp01(rgb.g);
    const float w = Clamp01(rgb.b);

    const float pr = u * kMaxIdx;
    const float pg = v * kMaxIdx;
    const float pb = w * kMaxIdx;

    const uint32_t i0r = std::min(static_cast<uint32_t>(pr), kDim - 1u);
    const uint32_t i0g = std::min(static_cast<uint32_t>(pg), kDim - 1u);
    const uint32_t i0b = std::min(static_cast<uint32_t>(pb), kDim - 1u);

    const uint32_t i1r = std::min(i0r + 1u, kDim - 1u);
    const uint32_t i1g = std::min(i0g + 1u, kDim - 1u);
    const uint32_t i1b = std::min(i0b + 1u, kDim - 1u);

    const float fr = pr - static_cast<float>(i0r);
    const float fg = pg - static_cast<float>(i0g);
    const float fb = pb - static_cast<float>(i0b);

    const auto t = ComputeTetrahedralWeightsAndOffsets(fr, fg, fb, i0r, i0g, i0b, i1r, i1g, i1b);

    auto read_baked = [&](uint32_t r, uint32_t g, uint32_t b) noexcept -> Vec3f {
        const size_t node_idx = static_cast<size_t>((b * kDim + g) * kDim + r);
        const size_t offset = node_idx * 4u;
        return {
            Float16ToFloat32(baked.rgba16f[offset + 0]),
            Float16ToFloat32(baked.rgba16f[offset + 1]),
            Float16ToFloat32(baked.rgba16f[offset + 2])
        };
    };

    const Vec3f c000 = read_baked(i0r, i0g, i0b);
    const Vec3f cv1  = read_baked(t.v1_r, t.v1_g, t.v1_b);
    const Vec3f cv2  = read_baked(t.v2_r, t.v2_g, t.v2_b);
    const Vec3f c111 = read_baked(i1r, i1g, i1b);

    return (t.w0 * c000) + (t.w1 * cv1) + (t.w2 * cv2) + (t.w3 * c111);
}

} // namespace lut_engine::color
