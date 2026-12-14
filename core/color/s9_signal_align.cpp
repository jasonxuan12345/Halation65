#include "s9_signal_align.h"

#include <algorithm>
#include <cmath>

namespace lut_engine::color {

namespace {

inline constexpr float kBt2020LumaR = 0.2627f;
inline constexpr float kBt2020LumaG = 0.6780f;
inline constexpr float kBt2020LumaB = 0.0593f;

inline float Bt2020Luma(const Vec3f& c) noexcept {
    return kBt2020LumaR * c.r + kBt2020LumaG * c.g + kBt2020LumaB * c.b;
}

inline float Clamp01(float x) noexcept {
    return (std::min)((std::max)(x, 0.0f), 1.0f);
}

} // namespace

Vec3f Ycbcr10BitVideoRangeToBt2020Rgb(float y_raw, float cb_raw, float cr_raw) noexcept {
    const float y_min = 64.0f / 1023.0f;
    const float y_scale = 1023.0f / (940.0f - 64.0f);
    const float c_mid = 512.0f / 1023.0f;
    const float c_scale = 1023.0f / (960.0f - 64.0f);

    const float y = Clamp01((y_raw - y_min) * y_scale);
    const float cb = (cb_raw - c_mid) * c_scale;
    const float cr = (cr_raw - c_mid) * c_scale;

    const float r = Clamp01(y + 1.47460f * cr);
    const float g = Clamp01(y - 0.16455f * cb - 0.57135f * cr);
    const float b = Clamp01(y + 1.88140f * cb);
    return Vec3f{r, g, b};
}

float S9AppleLogToLinear1D(float code) noexcept {
    constexpr float k_r0 = -0.05641088f;
    constexpr float k_c = 47.28711236f;
    constexpr float k_beta = 0.00964052f;
    constexpr float k_gamma = 0.08550479f;
    constexpr float k_delta = 0.69336945f;
    constexpr float k_pt = 0.20886129f;

    if (code >= k_pt) {
        return std::exp2((code - k_delta) / k_gamma) - k_beta;
    }
    if (code >= 0.0f) {
        return std::sqrt(code / k_c) + k_r0;
    }
    return k_r0;
}

Vec3f DecodeTierSAppleLogToLinearBt2020(const Vec3f& log_rgb) noexcept {
    return Vec3f{
        (std::max)(S9AppleLogToLinear1D(log_rgb.r), 0.0f),
        (std::max)(S9AppleLogToLinear1D(log_rgb.g), 0.0f),
        (std::max)(S9AppleLogToLinear1D(log_rgb.b), 0.0f)};
}

float S9HlgInverseOetf1D(float e_prime) noexcept {
    constexpr float k_a = 0.17883277f;
    constexpr float k_b = 0.28466892f;
    constexpr float k_c = 0.55991073f;

    const float e_clamped = (std::max)(e_prime, 0.0f);
    if (e_clamped <= 0.5f) {
        return (e_clamped * e_clamped) / 3.0f;
    }
    return (std::exp((e_clamped - k_c) / k_a) + k_b) / 12.0f;
}

Vec3f DecodeTierAHlgToAlignedLinearBt2020(const Vec3f& hlg_rgb) noexcept {
    const Vec3f e{
        S9HlgInverseOetf1D(hlg_rgb.r),
        S9HlgInverseOetf1D(hlg_rgb.g),
        S9HlgInverseOetf1D(hlg_rgb.b)};

    constexpr float k_inv_gamma_exp = -0.1666667f;
    constexpr float k_mid_gray_gain = 1.427546f;

    const float y_s = (std::max)(Bt2020Luma(e), 1e-6f);
    const float inv_ootf = std::pow(y_s, k_inv_gamma_exp);
    Vec3f scene_linear = e * (inv_ootf * k_mid_gray_gain);

    const float y_lin = (std::max)(Bt2020Luma(scene_linear), 1e-5f);
    constexpr float k_knee = 1.20f;
    if (y_lin > k_knee) {
        const float excess = y_lin - k_knee;
        const float y_expanded = k_knee + excess * (1.0f + 0.35f * excess);
        scene_linear = scene_linear * (y_expanded / y_lin);
    }

    const float y_final = Bt2020Luma(scene_linear);
    const Vec3f chroma = scene_linear - Vec3f{y_final, y_final, y_final};
    const Vec3f out{y_final + 0.92f * chroma.r, y_final + 0.92f * chroma.g, y_final + 0.92f * chroma.b};
    return Vec3f{
        (std::max)(out.r, 0.0f),
        (std::max)(out.g, 0.0f),
        (std::max)(out.b, 0.0f)};
}

float ApplyTierALumaDesharp(float y_center, float y_neighbor_avg, S9CaptureTier tier,
                            float desharp_strength) noexcept {
    if (tier == S9CaptureTier::kTierS_AppleLog) {
        return y_center;
    }
    const float strength = Clamp01(desharp_strength);
    const float high_freq = y_center - y_neighbor_avg;
    return Clamp01(y_center - high_freq * strength);
}

Vec3f DecodeFrontendSignalToLinearBt2020(float y_raw, float cb_raw, float cr_raw, float y_neighbor_avg,
                                         S9CaptureTier tier, float desharp_strength) noexcept {
    const float y_desharp =
        ApplyTierALumaDesharp(y_raw, y_neighbor_avg, tier, desharp_strength);
    const Vec3f rgb = Ycbcr10BitVideoRangeToBt2020Rgb(y_desharp, cb_raw, cr_raw);
    if (tier == S9CaptureTier::kTierS_AppleLog) {
        return DecodeTierSAppleLogToLinearBt2020(rgb);
    }
    return DecodeTierAHlgToAlignedLinearBt2020(rgb);
}

} // namespace lut_engine::color