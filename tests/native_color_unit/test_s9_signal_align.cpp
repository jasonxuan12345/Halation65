/**
 * @file test_s9_signal_align.cpp
 * @brief V2.1 前端 10-bit x420 Video Range、Tier-S Apple Log、Tier-A HLG 对齐单测
 */
#include "s9_signal_align.h"

#include <cmath>
#include <cstdio>

namespace {

using lut_engine::color::ApplyTierALumaDesharp;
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
    const Vec3f hlg_hot_no_knee = Vec3f{
        S9HlgInverseOetf1D(0.98f),
        S9HlgInverseOetf1D(0.98f),
        S9HlgInverseOetf1D(0.98f)};
    const float y_s = Bt2020Luma(hlg_hot_no_knee);
    const float inv_ootf = std::pow((std::max)(y_s, 1e-6f), -0.1666667f);
    const Vec3f pre_knee = hlg_hot_no_knee * (inv_ootf * 1.427546f);
    const float y_lin_pre = Bt2020Luma(pre_knee);
    Check(y_lin_pre > 1.20f, "HLG hot pre-knee Y_lin > 1.20");
    Check(luma_hot > 1.20f && luma_hot > y_lin_pre * 0.99f, "HLG highlight knee soft-expands luma");

    const Vec3f saturated{0.5f, 0.55f, 0.45f};
    const Vec3f desat = DecodeTierAHlgToAlignedLinearBt2020(saturated);
    const float y_desat = Bt2020Luma(desat);
    const Vec3f saturated_lin = saturated; // placeholder for ratio check
    (void)saturated_lin;
    const float inv_ootf_s = std::pow((std::max)(Bt2020Luma(Vec3f{
        S9HlgInverseOetf1D(0.5f), S9HlgInverseOetf1D(0.55f), S9HlgInverseOetf1D(0.45f)}), 1e-6f),
        -0.1666667f);
    Vec3f scene_no_desat = Vec3f{
        S9HlgInverseOetf1D(0.5f),
        S9HlgInverseOetf1D(0.55f),
        S9HlgInverseOetf1D(0.45f)};
    scene_no_desat = scene_no_desat * (inv_ootf_s * 1.427546f);
    const float chroma_scale = 0.92f;
    const float y_nd = Bt2020Luma(scene_no_desat);
    const Vec3f expected_desat{
        y_nd + chroma_scale * (scene_no_desat.r - y_nd),
        y_nd + chroma_scale * (scene_no_desat.g - y_nd),
        y_nd + chroma_scale * (scene_no_desat.b - y_nd)};
    Check(Near(desat.r, expected_desat.r, 2e-3f) && Near(desat.g, expected_desat.g, 2e-3f), "Tier-A 0.92x chroma desat");
    Check(Near(y_desat, y_nd, 2e-3f), "Tier-A desat preserves luma");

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

  std::printf("Failed checks: %d\n", g_failed_checks);
  return g_failed_checks == 0 ? 0 : 1;
}