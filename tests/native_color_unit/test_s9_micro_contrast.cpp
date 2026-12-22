/**
 * @file test_s9_micro_contrast.cpp
 * @brief V2.1 Merged Pass 3：YCoCg 双边去彩噪 + 拉普拉斯中频微反差单测
 */
#include "s9_micro_contrast.h"

#include <cmath>
#include <cstdio>

namespace {

using lut_engine::color::ApplyCameraOpticsMicroContrastAndChromaClean;
using lut_engine::color::FilterYCoCgChromaBilateralPatch;
using lut_engine::color::LinearRgbToYCoCg;
using lut_engine::color::Vec3f;
using lut_engine::color::YCoCgToLinearRgb;

int g_failed_checks = 0;

void Check(bool passed, const char* label) {
    std::printf("  [%s] %s\n", passed ? "PASS" : "FAIL", label);
    if (!passed) {
        g_failed_checks++;
    }
}

bool Near(float a, float b, float eps) noexcept {
    return std::fabs(a - b) <= eps;
}

float Bt2020Luma(const Vec3f& rgb) noexcept {
    return rgb.r * 0.2627f + rgb.g * 0.6780f + rgb.b * 0.0593f;
}

Vec3f ApplyPyramidOnly(const Vec3f& center, float fine_y, float medium_y, float co, float cg,
                       float amount) noexcept {
    return ApplyCameraOpticsMicroContrastAndChromaClean(center, fine_y, medium_y, co, cg, amount);
}

} // namespace

int main() {
    std::printf("[S9 Micro Contrast + YCoCg Chroma Clean V2.1]\n");

    const Vec3f probe{0.42f, 0.35f, 0.28f};
    const Vec3f yc = LinearRgbToYCoCg(probe);
    const Vec3f roundtrip = YCoCgToLinearRgb(yc.r, yc.g, yc.b);
    Check(Near(roundtrip.r, probe.r, 1e-6f) && Near(roundtrip.g, probe.g, 1e-6f)
              && Near(roundtrip.b, probe.b, 1e-6f),
          "YCoCg lossless round-trip");

    const float gray = 0.18f;
    const Vec3f gray_rgb{gray, gray, gray};
    const Vec3f gray_out = ApplyPyramidOnly(gray_rgb, gray, gray, 0.0f, 0.0f, 0.22f);
    Check(Near(gray_out.r, gray, 2e-4f) && Near(gray_out.g, gray, 2e-4f) && Near(gray_out.b, gray, 2e-4f),
          "Uniform gray block unchanged");

    const float y_center = 0.40f;
    const float y_fine = 0.32f;
    const float y_medium = 0.20f;
    const Vec3f flat_rgb{y_center, y_center, y_center};
    const Vec3f with_boost = ApplyPyramidOnly(flat_rgb, y_fine, y_medium, 0.0f, 0.0f, 0.22f);
    const Vec3f without_boost = ApplyPyramidOnly(flat_rgb, y_fine, y_medium, 0.0f, 0.0f, 0.0f);
    Check(Bt2020Luma(with_boost) > Bt2020Luma(without_boost), "Positive detailMid gain (P0 detailMid retained)");

    const float y_hi = 0.55f;
    const float y_lo_fine = 0.54f;
    const float y_lo_medium = 0.53f;
    const Vec3f hi_rgb{y_hi, y_hi, y_hi};
    const Vec3f full_high = ApplyPyramidOnly(hi_rgb, y_lo_fine, y_lo_medium, 0.0f, 0.0f, 0.0f);
    const Vec3f natural = {y_hi, y_hi, y_hi};
    const float log_y = std::log2(y_hi + 1.0e-4f);
    const float log_fine = std::log2(y_lo_fine + 1.0e-4f);
    const float log_medium = std::log2(y_lo_medium + 1.0e-4f);
    const float detail_high = log_y - log_fine;
    const float detail_mid = log_fine - log_medium;
    const float expected_log = log_medium + detail_mid + 0.80f * detail_high;
    const float expected_y = (std::max)(std::exp2(expected_log) - 1.0e-4f, 0.0f);
    Check(Near(Bt2020Luma(full_high), expected_y, 2e-4f), "High-frequency detail scaled by 0.80x");
    Check(Bt2020Luma(full_high) < y_hi, "High-frequency attenuation vs unfiltered pulse");

    const Vec3f chroma_shifted{0.18f, 0.22f, 0.14f};
    const float co = LinearRgbToYCoCg(chroma_shifted).g;
    const float cg = LinearRgbToYCoCg(chroma_shifted).b;
    const Vec3f scaled = ApplyPyramidOnly(chroma_shifted, gray, gray, co, cg, 0.0f);
    const float y_in = (std::max)(Bt2020Luma(chroma_shifted), 1.0e-5f);
    const float log_y_in = std::log2(y_in + 1.0e-4f);
    const float log_fine_g = std::log2(gray + 1.0e-4f);
    const float log_medium_g = std::log2(gray + 1.0e-4f);
    const float detail_mid_g = log_fine_g - log_medium_g;
    const float boosted = 0.0f;
    const float new_log_y = log_medium_g + detail_mid_g + boosted + 0.80f * (log_y_in - log_fine_g);
    const float target_y = (std::max)(std::exp2(new_log_y) - 1.0e-4f, 0.0f);
    Check(Near(Bt2020Luma(scaled), target_y, 2e-4f), "cleanY denominator yields exact newY luminance");

    Vec3f patch[25];
    const float base = 0.20f;
    for (int i = 0; i < 25; ++i) {
        patch[i] = Vec3f{base, base, base};
    }
    patch[12] = Vec3f{base + 0.10f, base, base - 0.10f};
    float filtered_co = 0.0f;
    float filtered_cg = 0.0f;
    FilterYCoCgChromaBilateralPatch(patch, 1.5f, 0.20f, 0.14f, filtered_co, filtered_cg);
  const Vec3f center_before = patch[12];
    const Vec3f center_after = YCoCgToLinearRgb(
        LinearRgbToYCoCg(center_before).r, filtered_co, filtered_cg);
    const float chroma_err_before = std::fabs(center_before.r - center_before.b);
    const float chroma_err_after = std::fabs(center_after.r - center_after.b);
    Check(chroma_err_after < chroma_err_before, "5x5 bilateral suppresses red-green chroma noise");
    Check(Near(Bt2020Luma(center_after), Bt2020Luma(center_before), 0.05f),
          "Bilateral keeps luma edge (Y unchanged in Co/Cg-only filter)");

    // Phase 3: ISO gate dark floor micro-contrast checks
    // 1. iso_gate == 0 yields bit-identical results to default
    const Vec3f test_px{0.25f, 0.30f, 0.20f};
    const Vec3f out_default = ApplyCameraOpticsMicroContrastAndChromaClean(
        test_px, 0.22f, 0.18f, 0.01f, -0.01f, 0.22f);
    const Vec3f out_gate0 = ApplyCameraOpticsMicroContrastAndChromaClean(
        test_px, 0.22f, 0.18f, 0.01f, -0.01f, 0.22f, 0.0f);
    Check(Near(out_gate0.r, out_default.r, 1e-6f) && Near(out_gate0.g, out_default.g, 1e-6f)
              && Near(out_gate0.b, out_default.b, 1e-6f),
          "Phase 3: iso_gate==0 is identity with default");

    // 2. iso_gate == 1: extremely dark region (Y < 0.004) has w_mc == 0, mid-frequency micro-contrast not boosted
    const Vec3f dark_px{0.002f, 0.002f, 0.002f};
    const float dark_fine = 0.0025f;
    const float dark_medium = 0.0015f;
    const Vec3f dark_boosted_gate1 = ApplyCameraOpticsMicroContrastAndChromaClean(
        dark_px, dark_fine, dark_medium, 0.0f, 0.0f, 0.22f, 1.0f);
    const Vec3f dark_noband_gate1 = ApplyCameraOpticsMicroContrastAndChromaClean(
        dark_px, dark_fine, dark_medium, 0.0f, 0.0f, 0.0f, 1.0f);
    Check(Near(dark_boosted_gate1.r, dark_noband_gate1.r, 1e-6f)
              && Near(dark_boosted_gate1.g, dark_noband_gate1.g, 1e-6f)
              && Near(dark_boosted_gate1.b, dark_noband_gate1.b, 1e-6f),
          "Phase 3: iso_gate==1 suppresses mid detail boost in extreme dark (Y < 0.004)");

    // 3. iso_gate == 1: mid-gray and highlight (Y >= 0.024) has w_mc == 1.0, micro-contrast 100% retained
    const Vec3f mid_px{0.18f, 0.18f, 0.18f};
    const float mid_fine = 0.22f;
    const float mid_medium = 0.14f;
    const Vec3f mid_gate1 = ApplyCameraOpticsMicroContrastAndChromaClean(
        mid_px, mid_fine, mid_medium, 0.0f, 0.0f, 0.22f, 1.0f);
    const Vec3f mid_gate0 = ApplyCameraOpticsMicroContrastAndChromaClean(
        mid_px, mid_fine, mid_medium, 0.0f, 0.0f, 0.22f, 0.0f);
    Check(Near(mid_gate1.r, mid_gate0.r, 1e-6f) && Near(mid_gate1.g, mid_gate0.g, 1e-6f)
              && Near(mid_gate1.b, mid_gate0.b, 1e-6f),
          "Phase 3: iso_gate==1 fully retains micro-contrast for mid-gray / highlight (Y >= 0.024)");

    std::printf("Failed checks: %d\n", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}