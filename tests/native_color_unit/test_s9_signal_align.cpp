/**
 * @file test_s9_signal_align.cpp
 * @brief V2.1 前端 10-bit x420 Video Range、Tier-S Apple Log、Tier-A HLG 对齐单测
 */
#include "s9_signal_align.h"

#include <cmath>
#include <cstdio>

namespace {

using lut_engine::color::ApplyS9DualIlluminantDarkWb;
using lut_engine::color::ApplyS9SoftBlackToe;
using lut_engine::color::ApplyTierALumaDesharp;
using lut_engine::color::ComputeS9SoftBlackToeFactor;
using lut_engine::color::DecodeFrontendSignalToLinearBt2020;
using lut_engine::color::DecodeTierAHlgToAlignedLinearBt2020;
using lut_engine::color::DecodeTierSAppleLogToLinearBt2020;
using lut_engine::color::S9AppleLogToLinear1D;
using lut_engine::color::S9CaptureTier;
using lut_engine::color::S9HlgInverseOetf1D;
using lut_engine::color::Vec3f;
using lut_engine::color::Ycbcr10BitVideoRangeToBt2020Rgb;

int g_failed_checks = 0;

constexpr float k_bt2020_luma_r = 0.2627f;
constexpr float k_bt2020_luma_g = 0.6780f;
constexpr float k_bt2020_luma_b = 0.0593f;

float Bt2020Luma(const Vec3f& c) noexcept {
    return k_bt2020_luma_r * c.r + k_bt2020_luma_g * c.g + k_bt2020_luma_b * c.b;
}

void Check(bool passed, const char* label) {
    std::printf("  [%s] %s\n", passed ? "PASS" : "FAIL", label);
    if (!passed) {
        g_failed_checks++;
    }
}

bool Near(float a, float b, float eps) noexcept {
    return std::fabs(a - b) <= eps;
}

} // namespace

int main() {
    std::printf("[S9 Signal Align V2.1]\n");

    const float y_black = 64.0f / 1023.0f;
    const float y_white = 940.0f / 1023.0f;
    const float c_neutral = 512.0f / 1023.0f;

    const Vec3f black_rgb = Ycbcr10BitVideoRangeToBt2020Rgb(y_black, c_neutral, c_neutral);
    Check(Near(black_rgb.r, 0.0f, 1e-5f) && Near(black_rgb.g, 0.0f, 1e-5f) && Near(black_rgb.b, 0.0f, 1e-5f),
          "x420 Video Range black -> RGB 0");

    const Vec3f white_rgb = Ycbcr10BitVideoRangeToBt2020Rgb(y_white, c_neutral, c_neutral);
    Check(Near(white_rgb.r, 1.0f, 1e-4f) && Near(white_rgb.g, 1.0f, 1e-4f) && Near(white_rgb.b, 1.0f, 1e-4f),
          "x420 Video Range white -> RGB 1");

    const float pt = 0.20886129f;
    const float linear_at_pt = S9AppleLogToLinear1D(pt);
    Check(linear_at_pt > 0.0f, "Tier-S Apple Log knee Pt decodes positive");

    constexpr float k_apple_log_scene_mid_code = 0.488f;
    const float lin_ch = S9AppleLogToLinear1D(k_apple_log_scene_mid_code);
    Check(Near(lin_ch, 0.18f, 5e-3f), "Tier-S Apple Log shoulder mid-grey -> linear 0.18");

    const Vec3f tier_s_mid = DecodeTierSAppleLogToLinearBt2020(
        Vec3f{k_apple_log_scene_mid_code, k_apple_log_scene_mid_code, k_apple_log_scene_mid_code});
    Check(Near(Bt2020Luma(tier_s_mid), 0.18f, 5e-3f), "Tier-S neutral mid-grey luma 0.18");

    const float e_half = S9HlgInverseOetf1D(0.5f);
    Check(Near(e_half, 1.0f / 12.0f, 1e-6f), "Tier-A HLG inverse OETF at E'=0.5 -> 1/12");

    const Vec3f hlg_mid{0.5f, 0.5f, 0.5f};
    const Vec3f tier_a_mid = DecodeTierAHlgToAlignedLinearBt2020(hlg_mid);
    Check(Near(Bt2020Luma(tier_a_mid), 0.18f, 5e-3f), "Tier-A HLG 18% anchor luma 0.18 (gain 1.427546)");

    const Vec3f hlg_hot{0.98f, 0.98f, 0.98f};
    const Vec3f tier_a_hot = DecodeTierAHlgToAlignedLinearBt2020(hlg_hot);
    const float luma_hot = Bt2020Luma(tier_a_hot);
    Check(luma_hot > 1.0f, "Tier-A HLG hot neutral Y > 1.0");

    const Vec3f hlg_hot_sat{1.5f, 0.5f, 0.55f};
    const Vec3f hot_e{
        S9HlgInverseOetf1D(hlg_hot_sat.r),
        S9HlgInverseOetf1D(hlg_hot_sat.g),
        S9HlgInverseOetf1D(hlg_hot_sat.b)};
    const float y_s_hot = (std::max)(Bt2020Luma(hot_e), 1e-6f);
    const Vec3f scene_pre_hot = hot_e * (std::pow(y_s_hot, -0.1666667f) * 1.427546f);
    const float y_lin_pre_hot = Bt2020Luma(scene_pre_hot);
    const Vec3f tier_a_hot_sat = DecodeTierAHlgToAlignedLinearBt2020(hlg_hot_sat);
    Check(y_lin_pre_hot > 1.0f, "Tier-A HLG hot saturated pre-rolloff Y > 1.0");
    const auto chroma_mag = [](const Vec3f& c, float y) noexcept {
        const float dr = c.r - y;
        const float dg = c.g - y;
        const float db = c.b - y;
        return std::sqrt(dr * dr + dg * dg + db * db);
    };
    const float chroma_pre = chroma_mag(scene_pre_hot, y_lin_pre_hot);
    const float y_post = Bt2020Luma(tier_a_hot_sat);
    const float chroma_post = chroma_mag(tier_a_hot_sat, y_post);
    Check(chroma_post < chroma_pre * 0.95f, "Tier-A HLG Y>1 smooth highlight rolloff reduces chroma");

    const Vec3f saturated{0.5f, 0.55f, 0.45f};
    const Vec3f decoded_mid = DecodeTierAHlgToAlignedLinearBt2020(saturated);
    const float inv_ootf_s = std::pow((std::max)(Bt2020Luma(Vec3f{
        S9HlgInverseOetf1D(0.5f), S9HlgInverseOetf1D(0.55f), S9HlgInverseOetf1D(0.45f)}), 1e-6f),
        -0.1666667f);
    const Vec3f scene_mid = Vec3f{
        S9HlgInverseOetf1D(0.5f),
        S9HlgInverseOetf1D(0.55f),
        S9HlgInverseOetf1D(0.45f)} * (inv_ootf_s * 1.427546f);
    Check(Near(decoded_mid.r, scene_mid.r, 1e-5f) && Near(decoded_mid.g, scene_mid.g, 1e-5f)
              && Near(decoded_mid.b, scene_mid.b, 1e-5f),
          "Tier-A HLG Y<=1.0 full saturation (no global 0.92 desat)");

    const Vec3f hot_log{0.90f, 0.82f, 0.76f};
    const Vec3f tier_s_hot = DecodeTierSAppleLogToLinearBt2020(hot_log);
    const Vec3f tier_s_expected{
        S9AppleLogToLinear1D(hot_log.r),
        S9AppleLogToLinear1D(hot_log.g),
        S9AppleLogToLinear1D(hot_log.b)};
    const float y_tier_s_hot = Bt2020Luma(tier_s_hot);
    Check(y_tier_s_hot > 2.0f, "Tier-S Apple Log hot colorful Y > 2.0");
    Check(Near(tier_s_hot.r, tier_s_expected.r, 1e-6f) && Near(tier_s_hot.g, tier_s_expected.g, 1e-6f)
              && Near(tier_s_hot.b, tier_s_expected.b, 1e-6f),
          "Tier-S hot highlight 100% passthrough (no extra desat)");

    const float y_center = 0.55f;
    const float y_avg = 0.50f;
    const float y_tier_s = ApplyTierALumaDesharp(y_center, y_avg, S9CaptureTier::kTierS_AppleLog, 0.25f);
    Check(Near(y_tier_s, y_center, 1e-6f), "Desharp skipped for Tier-S");

    const float y_tier_a = ApplyTierALumaDesharp(y_center, y_avg, S9CaptureTier::kTierA_Hlg, 0.25f);
    const float expected_desharp = y_center - (y_center - y_avg) * 0.25f;
    Check(Near(y_tier_a, expected_desharp, 1e-6f), "Desharp applies only to Tier-A");

    const Vec3f frontend_hlg = DecodeFrontendSignalToLinearBt2020(
        y_white * 0.5f + y_black * 0.5f, c_neutral, c_neutral, y_white * 0.5f, S9CaptureTier::kTierA_Hlg, 0.25f);
    Check(Bt2020Luma(frontend_hlg) > 0.0f, "Full frontend HLG path produces positive luma");

    // Phase 1 verification: Y_s >= 0.015 matches legacy formula (< 1e-6 error)
    bool legacy_match = true;
    const float test_hlg_codes[] = {0.212132f, 0.30f, 0.45f, 0.50f, 0.65f, 0.80f};
    for (float code : test_hlg_codes) {
        const float e = S9HlgInverseOetf1D(code);
        const float old_inv = std::pow(e, -0.1666667f);
        const float old_lin = e * old_inv * 1.427546f;
        const Vec3f new_out = DecodeTierAHlgToAlignedLinearBt2020(Vec3f{code, code, code});
        if (!Near(new_out.r, old_lin, 1e-6f)) {
            legacy_match = false;
        }
    }
    Check(legacy_match, "Tier-A HLG Y_s >= 0.015 bit-exact match with legacy invOOTF (< 1e-6)");

    // Monotonicity check across [0, 1]
    bool strictly_monotonic = true;
    float prev_linear = -1.0f;
    constexpr int k_mono_steps = 1000;
    for (int i = 0; i <= k_mono_steps; ++i) {
        const float code = static_cast<float>(i) / static_cast<float>(k_mono_steps);
        const Vec3f out = DecodeTierAHlgToAlignedLinearBt2020(Vec3f{code, code, code});
        if (out.r <= prev_linear && i > 0) {
            strictly_monotonic = false;
        }
        prev_linear = out.r;
    }
    Check(strictly_monotonic, "Tier-A HLG [0, 1] decode strictly monotonic increasing");

    // Dark singularity reduction at hlgRGB = 0.02
    const Vec3f hlg_dark{0.02f, 0.02f, 0.02f};
    const Vec3f tier_a_dark = DecodeTierAHlgToAlignedLinearBt2020(hlg_dark);
    const float dark_e = S9HlgInverseOetf1D(0.02f);
    const float dark_gain = tier_a_dark.r / dark_e;
    Check(Near(dark_gain, 5.512f, 0.02f) && dark_gain < 6.0f,
          "Tier-A HLG hlg=0.02 dark gain uses full invOOTF (~5.51x, capped below 6x singularity)");

    // Soft black toe: ISO <= 200 is identity
    const float toe_iso100_a = ComputeS9SoftBlackToeFactor(100.0f, S9CaptureTier::kTierA_Hlg);
    const float toe_iso200_a = ComputeS9SoftBlackToeFactor(200.0f, S9CaptureTier::kTierA_Hlg);
    const float toe_iso100_s = ComputeS9SoftBlackToeFactor(100.0f, S9CaptureTier::kTierS_AppleLog);
    const float toe_iso200_s = ComputeS9SoftBlackToeFactor(200.0f, S9CaptureTier::kTierS_AppleLog);
    Check(Near(toe_iso100_a, 0.0f, 1e-7f) && Near(toe_iso200_a, 0.0f, 1e-7f) &&
          Near(toe_iso100_s, 0.0f, 1e-7f) && Near(toe_iso200_s, 0.0f, 1e-7f),
          "Soft black toe factor == 0.0 at ISO <= 200");
    const Vec3f test_pix{0.01f, 0.02f, 0.03f};
    const Vec3f toe_ident = ApplyS9SoftBlackToe(test_pix, 0.0f);
    Check(Near(toe_ident.r, test_pix.r, 1e-7f) && Near(toe_ident.g, test_pix.g, 1e-7f) &&
          Near(toe_ident.b, test_pix.b, 1e-7f),
          "Soft black toe factor == 0 preserves input identically");

    // Soft black toe: ISO = 800 compresses dark floor and strictly preserves hue
    const float toe_iso800_a = ComputeS9SoftBlackToeFactor(800.0f, S9CaptureTier::kTierA_Hlg);
    const float toe_iso800_s = ComputeS9SoftBlackToeFactor(800.0f, S9CaptureTier::kTierS_AppleLog);
    Check(Near(toe_iso800_a, 0.00015f, 1e-7f) && Near(toe_iso800_s, 0.00005f, 1e-7f),
          "Soft black toe factor at ISO 800 matches tier maximums (0.00015 HLG, 0.00005 Apple Log)");
    const Vec3f dark_floor{0.0001f, 0.0001f, 0.0001f};
    const Vec3f toed_dark = ApplyS9SoftBlackToe(dark_floor, toe_iso800_a);
    Check(toed_dark.r < dark_floor.r * 0.65f && toed_dark.r > 0.0f,
          "Soft black toe smoothly suppresses high ISO residual dark floor without clipping");
    const Vec3f indoor_dark{0.002f, 0.002f, 0.002f};
    const Vec3f toed_indoor = ApplyS9SoftBlackToe(indoor_dark, toe_iso800_a);
    Check(toed_indoor.r >= indoor_dark.r * 0.90f,
          "Soft black toe at indoor dark floor 0.002 retains >= 90% luma at ISO 800");
    const Vec3f dark_color{0.0030f, 0.0015f, 0.0005f};
    const Vec3f toed_color = ApplyS9SoftBlackToe(dark_color, toe_iso800_a);
    const float scale_r = toed_color.r / dark_color.r;
    const float scale_g = toed_color.g / dark_color.g;
    const float scale_b = toed_color.b / dark_color.b;
    Check(Near(scale_r, scale_g, 1e-6f) && Near(scale_r, scale_b, 1e-6f),
          "Soft black toe scales all channels equally (strict hue preservation)");

    // Phase 2 verification 1: retained_warm_mired == 0 && iso_gate == 0 is strict bit-exact identity
    const Vec3f ident_cases[] = {
        {0.001f, 0.002f, 0.003f},
        {0.020f, 0.015f, 0.010f},
        {0.180f, 0.180f, 0.180f}
    };
    bool dark_wb_ident = true;
    for (const auto& pix : ident_cases) {
        const Vec3f out = ApplyS9DualIlluminantDarkWb(pix, 0.05f, 0.0f, 0.0f);
        if (out.r != pix.r || out.g != pix.g || out.b != pix.b) {
            dark_wb_ident = false;
        }
    }
    Check(dark_wb_ident, "Dual-CAT16 dark WB: retained_warm_mired==0 && iso_gate==0 is strict identity");

    // Phase 2 verification 2: bright warm zone (y >= 0.022) 100% retains original warm color
    const Vec3f warm_bright{0.050f, 0.030f, 0.015f};
    const float y_warm_bright = Bt2020Luma(warm_bright);
    Check(y_warm_bright >= 0.022f, "Test setup: warm_bright has Y >= 0.022");
    const Vec3f out_warm_bright = ApplyS9DualIlluminantDarkWb(warm_bright, 0.040f, 45.0f, 0.8f);
    Check(out_warm_bright.r == warm_bright.r && out_warm_bright.g == warm_bright.g &&
          out_warm_bright.b == warm_bright.b,
          "Dual-CAT16 dark WB: bright warm zone (Y >= 0.022) 100% retains original warm color");

    // Phase 2 verification 3: dark sky (y <= 0.003) significantly pulled to neutral and conserves luminance
    const Vec3f dark_warm{0.0028f, 0.0018f, 0.0012f};
    const float y_dark_warm = Bt2020Luma(dark_warm);
    Check(y_dark_warm <= 0.003f, "Test setup: dark_warm has Y <= 0.003");
    const Vec3f out_neutral = ApplyS9DualIlluminantDarkWb(dark_warm, 0.0019f, 45.0f, 0.0f);
    const float chroma_in = (std::max)({dark_warm.r, dark_warm.g, dark_warm.b}) -
                            (std::min)({dark_warm.r, dark_warm.g, dark_warm.b});
    const float chroma_out = (std::max)({out_neutral.r, out_neutral.g, out_neutral.b}) -
                             (std::min)({out_neutral.r, out_neutral.g, out_neutral.b});
    Check(chroma_out < chroma_in * 0.75f && out_neutral.r < dark_warm.r && out_neutral.b > dark_warm.b,
          "Dual-CAT16 dark WB: dark sky (Y <= 0.003) significantly pulled to neutral (red reduced, blue recovered)");
    Check(Near(Bt2020Luma(out_neutral), y_dark_warm, 1e-5f),
          "Dual-CAT16 dark WB: dark sky neutral callback strictly conserves BT.2020 luminance");

    // Phase 2 verification 4: hard edge (y=0.002, mu=0.10) guided edge stop prevents spill
    const Vec3f dark_edge{0.0028f, 0.0018f, 0.0012f};
    const Vec3f out_edge_dark = ApplyS9DualIlluminantDarkWb(dark_edge, 0.10f, 45.0f, 0.0f);
    const Vec3f out_flat_dark = ApplyS9DualIlluminantDarkWb(dark_edge, 0.0020f, 45.0f, 0.0f);
    Check(Near(out_edge_dark.r, out_flat_dark.r, 1e-4f) &&
          Near(out_edge_dark.g, out_flat_dark.g, 1e-4f) &&
          Near(out_edge_dark.b, out_flat_dark.b, 1e-4f),
          "Dual-CAT16 dark WB: hard edge dark pixel (Y=0.002, mu=0.10) preserves edge, no building spill");

    const Vec3f bright_edge{0.050f, 0.030f, 0.015f};
    const Vec3f out_edge_bright = ApplyS9DualIlluminantDarkWb(bright_edge, 0.0020f, 45.0f, 0.0f);
    Check(out_edge_bright.r == bright_edge.r && out_edge_bright.g == bright_edge.g &&
          out_edge_bright.b == bright_edge.b,
          "Dual-CAT16 dark WB: hard edge bright pixel (Y=0.035, mu=0.002) preserves edge, no sky spill");

    // Phase 2 verification 5: sensor noise desaturation does not harm blue hour sky (y >= 0.006)
    const Vec3f blue_sky{0.0045f, 0.0065f, 0.0120f};
    const float y_blue_sky = Bt2020Luma(blue_sky);
    Check(y_blue_sky >= 0.0060f, "Test setup: blue_sky has Y >= 0.006");
    const Vec3f out_blue = ApplyS9DualIlluminantDarkWb(blue_sky, 0.0065f, 0.0f, 1.0f);
    Check(out_blue.r == blue_sky.r && out_blue.g == blue_sky.g && out_blue.b == blue_sky.b,
          "Dual-CAT16 dark WB: sensor noise desaturation does not harm Y >= 0.006 blue hour sky");

    const Vec3f noisy_floor{0.0007f, 0.0002f, 0.0003f};
    const Vec3f out_desat = ApplyS9DualIlluminantDarkWb(noisy_floor, 0.0004f, 0.0f, 1.0f);
    const float chroma_noisy = (std::max)({noisy_floor.r, noisy_floor.g, noisy_floor.b}) -
                               (std::min)({noisy_floor.r, noisy_floor.g, noisy_floor.b});
    const float chroma_desat = (std::max)({out_desat.r, out_desat.g, out_desat.b}) -
                               (std::min)({out_desat.r, out_desat.g, out_desat.b});
    Check(chroma_desat < chroma_noisy * 0.55f,
          "Dual-CAT16 dark WB: sensor noise desaturation smoothly suppresses Y < 0.0008 dark noise");

  std::printf("Failed checks: %d\n", g_failed_checks);
  return g_failed_checks == 0 ? 0 : 1;
}
