#include "s9_panasonic_backend.h"

#include <algorithm>
#include <cmath>

namespace lut_engine::color {

namespace {

inline float Clamp01(float x) noexcept {
    return (std::min)((std::max)(x, 0.0f), 1.0f);
}

inline float Lerp(float a, float b, float t) noexcept {
    return a + (b - a) * t;
}

inline Vec3f LerpVec3(const Vec3f& a, const Vec3f& b, float t) noexcept {
    return Vec3f{Lerp(a.r, b.r, t), Lerp(a.g, b.g, t), Lerp(a.b, b.b, t)};
}

inline Vec3f LutNodeAt(const Vec3f* lut_data, int dim, int ir, int ig, int ib) noexcept {
    const int idx = ir + dim * (ig + dim * ib);
    return lut_data[idx];
}

} // namespace

Vec3f ApplyLinearExposureAndHalation(const Vec3f& scene_linear_2020, float linear_exposure_makeup_gain,
                                     const Vec3f& halation_scatter, float halation_strength) noexcept {
    const float gain = (std::max)(linear_exposure_makeup_gain, 0.0f);
    const Vec3f scatter{
        (std::max)(halation_scatter.r, 0.0f),
        (std::max)(halation_scatter.g, 0.0f),
        (std::max)(halation_scatter.b, 0.0f)};
    const float halo = (std::max)(halation_strength, 0.0f);
    return scene_linear_2020 * gain + scatter * halo;
}

namespace {

float RgcCompressChannel(float dist, float th, float lim, float power) noexcept {
    if (dist <= th) {
        return dist;
    }
    const float range = (std::max)(lim - th, 1e-4f);
    const float t_norm = (std::min)((std::max)((1.0f - th) / range, 1e-4f), 0.9999f);
    const float s = range / std::pow(std::pow(t_norm, -power) - 1.0f, 1.0f / power);
    const float nd = (dist - th) / (std::max)(s, 1e-4f);
    return th + s * nd / std::pow(1.0f + std::pow(nd, power), 1.0f / power);
}

} // namespace

Vec3f ApplyLightweightAcesRgc(const Vec3f& rgb) noexcept {
    const float achromatic = (std::max)((std::max)(rgb.r, rgb.g), rgb.b);
    if (achromatic <= 1e-6f) {
        return Vec3f{
            (std::max)(rgb.r, 0.0f),
            (std::max)(rgb.g, 0.0f),
            (std::max)(rgb.b, 0.0f)};
    }

    constexpr float k_th_r = 0.815f;
    constexpr float k_th_g = 0.803f;
    constexpr float k_th_b = 0.880f;
    constexpr float k_lim_r = 1.350f;
    constexpr float k_lim_g = 1.350f;
    constexpr float k_lim_b = 1.400f;
    constexpr float k_power = 1.20f;

    const float inv_a = 1.0f / achromatic;
    const Vec3f d{
        (achromatic - rgb.r) * inv_a,
        (achromatic - rgb.g) * inv_a,
        (achromatic - rgb.b) * inv_a};

    const Vec3f d_compressed{
        RgcCompressChannel(d.r, k_th_r, k_lim_r, k_power),
        RgcCompressChannel(d.g, k_th_g, k_lim_g, k_power),
        RgcCompressChannel(d.b, k_th_b, k_lim_b, k_power)};

    return Vec3f{
        (std::max)(achromatic * (1.0f - d_compressed.r), 0.0f),
        (std::max)(achromatic * (1.0f - d_compressed.g), 0.0f),
        (std::max)(achromatic * (1.0f - d_compressed.b), 0.0f)};
}

Vec3f LinearBt2020ToPanasonicVGamut(const Vec3f& rgb2020) noexcept {
    const Vec3f vgamut{
        0.9298549537f * rgb2020.r + 0.0123657553f * rgb2020.g + 0.0577792909f * rgb2020.b,
        0.0265632000f * rgb2020.r + 0.8721362441f * rgb2020.g + 0.1013005559f * rgb2020.b,
        0.0079599381f * rgb2020.r + 0.0292031662f * rgb2020.g + 0.9628368958f * rgb2020.b};
    return ApplyLightweightAcesRgc(vgamut);
}

float S9LinearToPanasonicVLog1D(float x) noexcept {
    constexpr float k_cut1 = 0.01f;
    constexpr float k_b = 0.00873f;
    constexpr float k_c = 0.241514f;
    constexpr float k_d = 0.598206f;

    if (x < k_cut1) {
        return 5.6f * (std::max)(x, 0.0f) + 0.125f;
    }
    return k_c * std::log10(x + k_b) + k_d;
}

Vec3f EncodeLinearVGamutToVLog(const Vec3f& linear_vgamut) noexcept {
    return Vec3f{
        Clamp01(S9LinearToPanasonicVLog1D(linear_vgamut.r)),
        Clamp01(S9LinearToPanasonicVLog1D(linear_vgamut.g)),
        Clamp01(S9LinearToPanasonicVLog1D(linear_vgamut.b))};
}

Vec3f SampleCubeLut3DTrilinear(const Vec3f& vlog_rgb, const Vec3f* lut_data, int dim) noexcept {
    const int n = (std::max)(dim, 2);
    const float max_idx = static_cast<float>(n - 1);

    const float r_clamped = Clamp01(vlog_rgb.r);
    const float g_clamped = Clamp01(vlog_rgb.g);
    const float b_clamped = Clamp01(vlog_rgb.b);

    const float r_scaled = r_clamped * max_idx;
    const float g_scaled = g_clamped * max_idx;
    const float b_scaled = b_clamped * max_idx;

    const int r0 = static_cast<int>(std::floor(r_scaled));
    const int g0 = static_cast<int>(std::floor(g_scaled));
    const int b0 = static_cast<int>(std::floor(b_scaled));
    const int r1 = (std::min)(r0 + 1, n - 1);
    const int g1 = (std::min)(g0 + 1, n - 1);
    const int b1 = (std::min)(b0 + 1, n - 1);

    const float tr = r_scaled - static_cast<float>(r0);
    const float tg = g_scaled - static_cast<float>(g0);
    const float tb = b_scaled - static_cast<float>(b0);

    const Vec3f c000 = LutNodeAt(lut_data, n, r0, g0, b0);
    const Vec3f c100 = LutNodeAt(lut_data, n, r1, g0, b0);
    const Vec3f c010 = LutNodeAt(lut_data, n, r0, g1, b0);
    const Vec3f c110 = LutNodeAt(lut_data, n, r1, g1, b0);
    const Vec3f c001 = LutNodeAt(lut_data, n, r0, g0, b1);
    const Vec3f c101 = LutNodeAt(lut_data, n, r1, g0, b1);
    const Vec3f c011 = LutNodeAt(lut_data, n, r0, g1, b1);
    const Vec3f c111 = LutNodeAt(lut_data, n, r1, g1, b1);

    const Vec3f c00 = LerpVec3(c000, c100, tr);
    const Vec3f c10 = LerpVec3(c010, c110, tr);
    const Vec3f c01 = LerpVec3(c001, c101, tr);
    const Vec3f c11 = LerpVec3(c011, c111, tr);
    const Vec3f c0 = LerpVec3(c00, c10, tg);
    const Vec3f c1 = LerpVec3(c01, c11, tg);
    return LerpVec3(c0, c1, tb);
}

Vec3f RenderS9RealtimeLutPipeline(const Vec3f& input_signal, S9CaptureTier active_tier,
                                  float linear_exposure_makeup_gain, const Vec3f* lut_data, int lut_dim,
                                  const Vec3f& halation_scatter, float halation_strength) noexcept {
    Vec3f scene_linear_2020;
    if (active_tier == S9CaptureTier::kTierS_AppleLog) {
        scene_linear_2020 = DecodeTierSAppleLogToLinearBt2020(input_signal);
    } else {
        scene_linear_2020 = DecodeTierAHlgToAlignedLinearBt2020(input_signal);
    }

    scene_linear_2020 = ApplyLinearExposureAndHalation(
        scene_linear_2020, linear_exposure_makeup_gain, halation_scatter, halation_strength);

    const Vec3f linear_vgamut = LinearBt2020ToPanasonicVGamut(scene_linear_2020);
    const Vec3f vlog_rgb = EncodeLinearVGamutToVLog(linear_vgamut);
    const Vec3f lut_out = SampleCubeLut3DTrilinear(vlog_rgb, lut_data, lut_dim);

    return Vec3f{
        Clamp01(lut_out.r),
        Clamp01(lut_out.g),
        Clamp01(lut_out.b)};
}

} // namespace lut_engine::color