/**
 * @file test_s9_panasonic_backend.cpp
 * @brief V2.1 松下 S9 后端：曝光/Halation、ACES RGC、V-Log 与 33^3 三线性 LUT 单测
 */
#include "s9_panasonic_backend.h"

#include <cmath>
#include <cstdio>
#include <vector>

namespace {

using lut_engine::color::ApplyLightweightAcesRgc;
using lut_engine::color::ApplyLinearExposureAndHalation;
using lut_engine::color::EncodeLinearVGamutToVLog;
using lut_engine::color::LinearBt2020ToPanasonicVGamut;
using lut_engine::color::RenderS9RealtimeLutPipeline;
using lut_engine::color::S9CaptureTier;
using lut_engine::color::S9LinearToPanasonicVLog1D;
using lut_engine::color::SampleCubeLut3DTrilinear;
using lut_engine::color::Vec3f;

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

std::vector<Vec3f> MakeIdentityLut33() {
    constexpr int k_dim = 33;
    std::vector<Vec3f> grid(static_cast<size_t>(k_dim) * k_dim * k_dim);
    const float max_idx = static_cast<float>(k_dim - 1);
    for (int ib = 0; ib < k_dim; ++ib) {
        for (int ig = 0; ig < k_dim; ++ig) {
            for (int ir = 0; ir < k_dim; ++ir) {
                const size_t idx = static_cast<size_t>((ib * k_dim + ig) * k_dim + ir);
                grid[idx] = Vec3f{
                    static_cast<float>(ir) / max_idx,
                    static_cast<float>(ig) / max_idx,
                    static_cast<float>(ib) / max_idx};
            }
        }
    }
    return grid;
}

bool AllNonNegativeFinite(const Vec3f& v) noexcept {
    return std::isfinite(v.r) && std::isfinite(v.g) && std::isfinite(v.b) && v.r >= 0.0f && v.g >= 0.0f
        && v.b >= 0.0f;
}

} // namespace

int main() {
    std::printf("[S9 Panasonic Backend V2.1]\n");

    const Vec3f scene{0.2f, 0.18f, 0.16f};
    const Vec3f scatter{0.05f, 0.02f, 0.01f};
    const Vec3f exposed = ApplyLinearExposureAndHalation(scene, 1.2f, scatter, 0.5f);
    Check(Near(exposed.r, scene.r * 1.2f + scatter.r * 0.5f, 1e-6f), "Exposure + halation gain/scatter");
    Check(Near(exposed.g, scene.g * 1.2f + scatter.g * 0.5f, 1e-6f), "Exposure + halation G");
    Check(Near(exposed.b, scene.b * 1.2f + scatter.b * 0.5f, 1e-6f), "Exposure + halation B");

    const Vec3f in_gamut{0.50f, 0.35f, 0.28f};
    const Vec3f rgc_in = ApplyLightweightAcesRgc(in_gamut);
    Check(Near(rgc_in.r, in_gamut.r, 1e-6f) && Near(rgc_in.g, in_gamut.g, 1e-6f)
              && Near(rgc_in.b, in_gamut.b, 1e-6f),
          "ACES RGC in-gamut (d<=0.803) identity");

    constexpr float k_rgc_th_g = 0.803f;
    const float ach_ok = 0.40f;
    const Vec3f within_rgc_th{ach_ok, ach_ok * (1.0f - 0.802f), ach_ok * 0.30f};
    const float d_g_ok = (ach_ok - within_rgc_th.g) / ach_ok;
    const Vec3f rgc_within = ApplyLightweightAcesRgc(within_rgc_th);
    Check(d_g_ok <= k_rgc_th_g, "Fixture d.g <= 0.803");
    Check(Near(rgc_within.r, within_rgc_th.r, 1e-6f) && Near(rgc_within.g, within_rgc_th.g, 1e-6f)
              && Near(rgc_within.b, within_rgc_th.b, 1e-6f),
          "ACES RGC d<=0.803 identity (zero effective error)");

    const Vec3f extreme_led_vgamut{0.05f, -0.50f, 1.5f};
    const Vec3f extreme_rgc = ApplyLightweightAcesRgc(extreme_led_vgamut);
    const float ach_ext = (std::max)((std::max)(extreme_led_vgamut.r, extreme_led_vgamut.g),
                                     extreme_led_vgamut.b);
    const float d_g_ext = (ach_ext - extreme_led_vgamut.g) / ach_ext;
    Check(d_g_ext > 1.3f, "Extreme LED fixture d.g > 1.3");
    Check(extreme_rgc.r > 0.0f && extreme_rgc.g > 0.0f && extreme_rgc.b > 0.0f,
          "Extreme LED RGC all channels > 0 (no hard zero clip)");

    const Vec3f matrix_probe{0.12f, 0.4f, 0.12f};
    const Vec3f matrix_out = LinearBt2020ToPanasonicVGamut(matrix_probe);
    Check(Near(matrix_out.r, 0.12346241f, 1e-7f) && Near(matrix_out.g, 0.36419815f, 1e-7f)
              && Near(matrix_out.b, 0.12817689f, 1e-7f),
          "kMat2020ToVGamut matches cst_transform (0.12,0.4,0.12) oracle");

    const Vec3f led2020{0.05f, -0.50f, 1.5f};
    const Vec3f vgamut_raw{
        0.9298549537f * led2020.r + 0.0123657553f * led2020.g + 0.0577792909f * led2020.b,
        0.0265632000f * led2020.r + 0.8721362441f * led2020.g + 0.1013005559f * led2020.b,
        0.0079599381f * led2020.r + 0.0292031662f * led2020.g + 0.9628368958f * led2020.b};
    const Vec3f vgamut = LinearBt2020ToPanasonicVGamut(led2020);
    Check(AllNonNegativeFinite(vgamut), "ACES RGC removes negative channels (no NaN)");
    Check(vgamut_raw.g < 0.0f || vgamut_raw.b < 0.0f, "Fixture has pre-RGC negative channel");
    Check(vgamut.r >= 0.0f && vgamut.g >= 0.0f && vgamut.b >= 0.0f, "Post-RGC non-negative");

    const float vlog_black = S9LinearToPanasonicVLog1D(0.0f);
    Check(Near(vlog_black, 0.1250f, 1e-4f), "V-Log linear 0 -> 0.1250");

    const float vlog_mid = S9LinearToPanasonicVLog1D(0.18f);
    Check(Near(vlog_mid, 0.4233f, 2e-3f), "V-Log linear 0.18 -> 0.4233");

    const std::vector<Vec3f> identity = MakeIdentityLut33();
    const Vec3f vlog_probe{0.42f, 0.38f, 0.35f};
    const Vec3f lut_direct = SampleCubeLut3DTrilinear(vlog_probe, identity.data(), 33);
    Check(Near(lut_direct.r, vlog_probe.r, 2e-4f) && Near(lut_direct.g, vlog_probe.g, 2e-4f)
              && Near(lut_direct.b, vlog_probe.b, 2e-4f),
          "Identity 33^3 trilinear LUT alignment");

    constexpr float k_apple_log_scene_mid_code = 0.488f;
    const Vec3f tier_s_input{
        k_apple_log_scene_mid_code, k_apple_log_scene_mid_code, k_apple_log_scene_mid_code};
    const Vec3f tier_s_out = RenderS9RealtimeLutPipeline(
        tier_s_input, S9CaptureTier::kTierS_AppleLog, 1.0f, identity.data(), 33);
    const Vec3f tier_s_vlog = EncodeLinearVGamutToVLog(LinearBt2020ToPanasonicVGamut(Vec3f{0.18f, 0.18f, 0.18f}));
    Check(Near(tier_s_out.r, tier_s_vlog.r, 2e-3f) && Near(tier_s_out.g, tier_s_vlog.g, 2e-3f)
              && Near(tier_s_out.b, tier_s_vlog.b, 2e-3f),
          "Tier-S E2E identity LUT vs V-Log anchor");

    const Vec3f tier_a_input{0.5f, 0.5f, 0.5f};
    const Vec3f tier_a_out = RenderS9RealtimeLutPipeline(
        tier_a_input, S9CaptureTier::kTierA_Hlg, 1.0f, identity.data(), 33);
    const Vec3f tier_a_scene = lut_engine::color::DecodeTierAHlgToAlignedLinearBt2020(tier_a_input);
    const Vec3f tier_a_vlog = EncodeLinearVGamutToVLog(LinearBt2020ToPanasonicVGamut(tier_a_scene));
    Check(Near(tier_a_out.r, tier_a_vlog.r, 2e-3f) && Near(tier_a_out.g, tier_a_vlog.g, 2e-3f)
              && Near(tier_a_out.b, tier_a_vlog.b, 2e-3f),
          "Tier-A E2E identity LUT vs decoded V-Log");

    std::printf("Failed checks: %d\n", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}