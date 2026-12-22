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

inline float Smoothstep(float edge0, float edge1, float x) noexcept {
    const float t = Clamp01((x - edge0) / (edge1 - edge0));
    return t * t * (3.0f - 2.0f * t);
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
    const float w_ootf = Smoothstep(0.0f, 0.015f, y_s);
    const float alpha = k_inv_gamma_exp * w_ootf;
    const float inv_ootf = std::pow(y_s, alpha);
    Vec3f scene_linear = e * (inv_ootf * k_mid_gray_gain);

    const float y_lin = (std::max)(Bt2020Luma(scene_linear), 1e-5f);
    const float hi_gate = Smoothstep(1.0f, 4.5f, y_lin);
    const float mix_amt = hi_gate * 0.28f;
    const Vec3f out{
        scene_linear.r + (y_lin - scene_linear.r) * mix_amt,
        scene_linear.g + (y_lin - scene_linear.g) * mix_amt,
        scene_linear.b + (y_lin - scene_linear.b) * mix_amt};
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

float ComputeS9SoftBlackToeFactor(float current_iso, S9CaptureTier tier) noexcept {
    const float w_iso = Smoothstep(200.0f, 800.0f, current_iso);
    const float f_max = (tier == S9CaptureTier::kTierA_Hlg) ? 0.0025f : 0.0008f;
    return f_max * w_iso;
}

Vec3f ApplyS9SoftBlackToe(const Vec3f& scene_linear, float soft_toe_f) noexcept {
    if (soft_toe_f <= 1e-7f) {
        return scene_linear;
    }
    const float y = (std::max)(Bt2020Luma(scene_linear), 0.0f);
    const float g_toe = y / (y + soft_toe_f + 1e-6f);
    return scene_linear * g_toe;
}

Vec3f ApplyS9DualIlluminantDarkWb(const Vec3f& lin2020, float mu_y, float retained_warm_mired,
                                  float iso_gate) noexcept {
    const float y_pix = (std::max)(Bt2020Luma(lin2020), 0.0f);
    const float e_stop = Smoothstep(0.008f, 0.040f, std::fabs(y_pix - mu_y));
    const float i_guided = (1.0f - e_stop) * (std::max)(mu_y, y_pix) + e_stop * y_pix;
    const float w_dark = 1.0f - Smoothstep(0.003f, 0.022f, i_guided);

    Vec3f c_wb = lin2020;
    if (retained_warm_mired > 0.5f && w_dark > 1e-4f) {
        const float t_warm = 1e6f / (153.75f + retained_warm_mired);
        const float t = (std::max)(t_warm, 1.0f);
        const float t2 = t * t;
        const float u0 = (0.860117757f + 1.54118254e-4f * t + 1.28641212e-7f * t2)
                       / (1.0f + 8.42420235e-4f * t + 7.08145163e-7f * t2);
        const float v0 = (0.317398726f + 4.22806245e-5f * t + 4.20481691e-8f * t2)
                       / (1.0f - 2.89741816e-5f * t + 1.61456053e-7f * t2);
        const float denom = 2.0f * u0 - 8.0f * v0 + 4.0f;
        const float x_warm = 3.0f * u0 / denom;
        const float y_warm = 2.0f * v0 / denom;
        const float x_tgt = x_warm / y_warm;
        const float y_tgt = 1.0f;
        const float z_tgt = (1.0f - x_warm - y_warm) / y_warm;

        const float l_warm = 0.401288f * x_tgt + 0.650173f * y_tgt - 0.051461f * z_tgt;
        const float m_warm = -0.250268f * x_tgt + 1.204414f * y_tgt + 0.045854f * z_tgt;
        const float s_warm = -0.002079f * x_tgt + 0.048952f * y_tgt + 0.953127f * z_tgt;

        constexpr float l_65 = 0.97553556f;
        constexpr float m_65 = 1.01648295f;
        constexpr float s_65 = 1.08498635f;

        const float gain_l = l_65 / l_warm;
        const float gain_m = m_65 / m_warm;
        const float gain_s = s_65 / s_warm;

        const float l = 0.42640421f * lin2020.r + 0.49740442f * lin2020.g + 0.05172693f * lin2020.b;
        const float m = 0.15698960f * lin2020.r + 0.78168463f * lin2020.g + 0.07780872f * lin2020.b;
        const float s = 0.01153546f * lin2020.r + 0.05964554f * lin2020.g + 1.01380534f * lin2020.b;

        const float l_adapt = l * gain_l;
        const float m_adapt = m * gain_m;
        const float s_adapt = s * gain_s;

        const Vec3f c_adapt{
            3.06270283f * l_adapt - 1.94835656f * m_adapt - 0.00673215f * s_adapt,
            -0.61523191f * l_adapt + 1.67820770f * m_adapt - 0.09741036f * s_adapt,
            0.00134754f * l_adapt - 0.07656540f * m_adapt + 0.99219023f * s_adapt
        };

        const float l_w_adapt = l_65 * gain_l;
        const float m_w_adapt = m_65 * gain_m;
        const float s_w_adapt = s_65 * gain_s;
        const float w_r = 3.06270283f * l_w_adapt - 1.94835656f * m_w_adapt - 0.00673215f * s_w_adapt;
        const float w_g = -0.61523191f * l_w_adapt + 1.67820770f * m_w_adapt - 0.09741036f * s_w_adapt;
        const float w_b = 0.00134754f * l_w_adapt - 0.07656540f * m_w_adapt + 0.99219023f * s_w_adapt;
        const float y_out = kBt2020LumaR * w_r + kBt2020LumaG * w_g + kBt2020LumaB * w_b;
        const float norm_scale = (y_out > 1e-6f) ? (1.0f / y_out) : 1.0f;

        const Vec3f c_neutral = c_adapt * norm_scale;
        c_wb = lin2020 * (1.0f - w_dark) + c_neutral * w_dark;
    }

    const float w_desat = 0.55f * Clamp01(iso_gate) * (1.0f - Smoothstep(0.0008f, 0.0060f, y_pix));
    return c_wb * (1.0f - w_desat) + Vec3f{y_pix, y_pix, y_pix} * w_desat;
}

} // namespace lut_engine::color
