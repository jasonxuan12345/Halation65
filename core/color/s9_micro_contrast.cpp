#include "s9_micro_contrast.h"

#include <cmath>

namespace lut_engine::color {

namespace {

constexpr float kBt2020LumaR = 0.2627f;
constexpr float kBt2020LumaG = 0.6780f;
constexpr float kBt2020LumaB = 0.0593f;

inline float Bt2020Luma(const Vec3f& rgb) noexcept {
    return rgb.r * kBt2020LumaR + rgb.g * kBt2020LumaG + rgb.b * kBt2020LumaB;
}

inline float Clamp01(float v) noexcept {
    return (std::min)((std::max)(v, 0.0f), 1.0f);
}

inline float Smoothstep(float edge0, float edge1, float x) noexcept {
    const float t = Clamp01((x - edge0) / (edge1 - edge0));
    return t * t * (3.0f - 2.0f * t);
}

} // namespace

Vec3f LinearRgbToYCoCg(const Vec3f& rgb) noexcept {
    return Vec3f{
        0.25f * rgb.r + 0.5f * rgb.g + 0.25f * rgb.b,
        rgb.r - rgb.b,
        rgb.g - 0.5f * (rgb.r + rgb.b)};
}

Vec3f YCoCgToLinearRgb(float y_orig, float co, float cg) noexcept {
    const float tmp = y_orig - 0.5f * cg;
    const float g = cg + tmp;
    const float b = tmp - 0.5f * co;
    const float r = b + co;
    return Vec3f{
        (std::max)(r, 0.0f),
        (std::max)(g, 0.0f),
        (std::max)(b, 0.0f)};
}

Vec3f ApplyCameraOpticsMicroContrastAndChromaClean(
    const Vec3f& center_linear_2020,
    float fine_neighborhood_y,
    float medium_neighborhood_y,
    float filtered_co,
    float filtered_cg,
    float micro_contrast_amount,
    float iso_gate) noexcept {
    const float y = (std::max)(Bt2020Luma(center_linear_2020), 1.0e-5f);

    const float log_y = std::log2(y + 1.0e-4f);
    const float log_fine = std::log2((std::max)(fine_neighborhood_y, 1.0e-5f) + 1.0e-4f);
    const float log_medium = std::log2((std::max)(medium_neighborhood_y, 1.0e-5f) + 1.0e-4f);

    const float detail_high = log_y - log_fine;
    const float detail_mid = log_fine - log_medium;

    const float clamped_gate = Clamp01(iso_gate);
    const float w_mc = (1.0f - clamped_gate) + clamped_gate * Smoothstep(0.004f, 0.024f, y);
    const float boosted_mid = micro_contrast_amount * w_mc * std::tanh(detail_mid * 2.5f);
    const float new_log_y = log_medium + detail_mid + boosted_mid + 0.80f * detail_high;
    const float new_y = (std::max)(std::exp2(new_log_y) - 1.0e-4f, 0.0f);

    const float y_orig = 0.25f * center_linear_2020.r + 0.50f * center_linear_2020.g
        + 0.25f * center_linear_2020.b;
    const Vec3f clean_rgb = YCoCgToLinearRgb(y_orig, filtered_co, filtered_cg);

    const float clean_y = (std::max)(Bt2020Luma(clean_rgb), 1.0e-5f);
    return clean_rgb * (new_y / clean_y);
}

void FilterYCoCgChromaBilateralPatch(
    const Vec3f* patch_5x5,
    float sigma_spatial,
    float sigma_luma_rel,
    float sigma_chroma_rel,
    float& out_co,
    float& out_cg) noexcept {
    constexpr int k_center = 12;
    const Vec3f& center = patch_5x5[k_center];
    const float y0 = Bt2020Luma(center);
    const float y_denom = (std::max)(y0, 0.02f);

    const Vec3f center_ycocg = LinearRgbToYCoCg(center);
    const float co0 = center_ycocg.g;
    const float cg0 = center_ycocg.b;

    const float inv_sigma_spatial_sq = 1.0f / (sigma_spatial * sigma_spatial);
    const float inv_sigma_luma_sq = 1.0f / (sigma_luma_rel * sigma_luma_rel);
    const float inv_sigma_chroma_sq = 1.0f / (sigma_chroma_rel * sigma_chroma_rel);

    float sum_w = 0.0f;
    float sum_co = 0.0f;
    float sum_cg = 0.0f;

    for (int iy = 0; iy < 5; ++iy) {
        for (int ix = 0; ix < 5; ++ix) {
            const int idx = iy * 5 + ix;
            const Vec3f& px = patch_5x5[idx];
            const float dx = static_cast<float>(ix - 2);
            const float dy = static_cast<float>(iy - 2);

            const float spatial_w = std::exp(-0.5f * (dx * dx + dy * dy) * inv_sigma_spatial_sq);

            const float yn = Bt2020Luma(px);
            const float norm_luma = (yn - y0) / y_denom;
            const float luma_w = std::exp(-0.5f * norm_luma * norm_luma * inv_sigma_luma_sq);

            const Vec3f yc = LinearRgbToYCoCg(px);
            const float d_co = yc.g - co0;
            const float d_cg = yc.b - cg0;
            const float norm_chroma = std::sqrt(d_co * d_co + d_cg * d_cg) / y_denom;
            const float chroma_w = std::exp(-0.5f * norm_chroma * norm_chroma * inv_sigma_chroma_sq);

            const float w = spatial_w * luma_w * chroma_w;
            sum_co += yc.g * w;
            sum_cg += yc.b * w;
            sum_w += w;
        }
    }

    const float inv_w = 1.0f / sum_w;
    out_co = sum_co * inv_w;
    out_cg = sum_cg * inv_w;
}

} // namespace lut_engine::color