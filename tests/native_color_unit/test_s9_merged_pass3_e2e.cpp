/**
 * @file test_s9_merged_pass3_e2e.cpp
 * @brief Merged Pass 3 寄存器合流链路与 RenderS9RealtimeLutPipeline 色彩一致性
 */
#include "s9_micro_contrast.h"
#include "s9_panasonic_backend.h"
#include "s9_signal_align.h"

#include <cmath>
#include <cstdio>
#include <vector>

namespace {

using lut_engine::color::ApplyCameraOpticsMicroContrastAndChromaClean;
using lut_engine::color::ApplyLinearExposureAndHalation;
using lut_engine::color::EncodeLinearVGamutToVLog;
using lut_engine::color::LinearBt2020ToPanasonicVGamut;
using lut_engine::color::LinearRgbToYCoCg;
using lut_engine::color::RenderS9RealtimeLutPipeline;
using lut_engine::color::S9AppleLogToLinear1D;
using lut_engine::color::S9CaptureTier;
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

bool NearVec3(const Vec3f& a, const Vec3f& b, float eps) noexcept {
    return Near(a.r, b.r, eps) && Near(a.g, b.g, eps) && Near(a.b, b.b, eps);
}

float Bt2020Luma(const Vec3f& rgb) noexcept {
    return rgb.r * 0.2627f + rgb.g * 0.6780f + rgb.b * 0.0593f;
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

float AppleLogCodeForLinearTarget(float target_linear) noexcept {
    float lo = 0.0f;
    float hi = 1.0f;
    for (int i = 0; i < 48; ++i) {
        const float mid = 0.5f * (lo + hi);
        if (S9AppleLogToLinear1D(mid) < target_linear) {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    return 0.5f * (lo + hi);
}

Vec3f MergedPass3ColorFinish(
    const Vec3f& center_linear,
    float fine_y,
    float medium_y,
    float h_wide,
    float micro_amount,
    float halation_strength,
    float halation_damp_rate,
    const Vec3f* lut_data,
    int lut_dim) noexcept {
    const Vec3f yc = LinearRgbToYCoCg(center_linear);
    Vec3f clean = ApplyCameraOpticsMicroContrastAndChromaClean(
        center_linear, fine_y, medium_y, yc.g, yc.b, micro_amount);

    const float y_clean = (std::max)(Bt2020Luma(clean), 1.0e-5f);
    const float h_mid = medium_y;
    const float h_energy = 0.45f * h_mid + 0.55f * h_wide;
    const float w_damp =
        std::exp2(-(std::max)(halation_damp_rate, 0.0f) * (std::min)(y_clean, 2.0f));
    const Vec3f halation_scatter{
        h_energy * w_damp * 1.00f, h_energy * w_damp * 0.26f, h_energy * w_damp * 0.04f};

    clean = ApplyLinearExposureAndHalation(clean, 1.0f, halation_scatter, halation_strength);
    const Vec3f vgamut = LinearBt2020ToPanasonicVGamut(clean);
    const Vec3f vlog = EncodeLinearVGamutToVLog(vgamut);
    return SampleCubeLut3DTrilinear(vlog, lut_data, lut_dim);
}

bool AllNonNegativeFinite(const Vec3f& v) noexcept {
    return std::isfinite(v.r) && std::isfinite(v.g) && std::isfinite(v.b) && v.r >= 0.0f && v.g >= 0.0f
        && v.b >= 0.0f;
}

} // namespace

int main() {
    std::printf("[S9 Merged Pass 3 E2E]\n");

    const std::vector<Vec3f> identity = MakeIdentityLut33();
    constexpr int k_dim = 33;
    const float gray = 0.18f;
    const Vec3f gray_rgb{gray, gray, gray};
    const Vec3f merged_flat = MergedPass3ColorFinish(
        gray_rgb, gray, gray, 0.0f, 0.0f, 0.0f, 6.0f, identity.data(), k_dim);
    const float apple_code = AppleLogCodeForLinearTarget(gray);
    const Vec3f tier_s_input{apple_code, apple_code, apple_code};
    const Vec3f realtime_flat = RenderS9RealtimeLutPipeline(
        tier_s_input, S9CaptureTier::kTierS_AppleLog, 1.0f, identity.data(), k_dim);
    Check(NearVec3(merged_flat, realtime_flat, 1.0e-5f), "Flat 0.18 gray matches RenderS9RealtimeLutPipeline");

    const Vec3f vlog_anchor = EncodeLinearVGamutToVLog(
        LinearBt2020ToPanasonicVGamut(Vec3f{gray, gray, gray}));
    Check(Near(merged_flat.r, vlog_anchor.r, 1.0e-5f) && Near(merged_flat.g, vlog_anchor.g, 1.0e-5f)
              && Near(merged_flat.b, vlog_anchor.b, 1.0e-5f),
          "Flat 0.18 V-Log anchor 0.4233 via identity LUT");
    Check(Near(vlog_anchor.r, 0.4233f, 2.0e-3f), "V-Log mid gray code");

    const float y_center = 0.42f;
    const float y_fine = 0.30f;
    const float y_medium = 0.22f;
    const Vec3f pulse_rgb{y_center, y_center, y_center};
    const Vec3f with_micro = MergedPass3ColorFinish(
        pulse_rgb, y_fine, y_medium, y_medium, 0.22f, 0.0f, 6.0f, identity.data(), k_dim);
    const Vec3f without_micro = MergedPass3ColorFinish(
        pulse_rgb, y_fine, y_medium, y_medium, 0.0f, 0.0f, 6.0f, identity.data(), k_dim);
    Check(Bt2020Luma(with_micro) > Bt2020Luma(without_micro), "Micro-contrast boosts mid-frequency detail");

    const Vec3f hi_rgb{0.9f, 0.9f, 0.9f};
    const Vec3f with_halo = MergedPass3ColorFinish(
        hi_rgb, hi_rgb.r, hi_rgb.r, 0.35f, 0.0f, 0.6f, 6.0f, identity.data(), k_dim);
    const Vec3f no_halo = MergedPass3ColorFinish(
        hi_rgb, hi_rgb.r, hi_rgb.r, 0.0f, 0.0f, 0.0f, 6.0f, identity.data(), k_dim);
    Check(with_halo.r > no_halo.r && with_halo.r >= with_halo.g, "Halation warm spill on bright neighborhood");

    const Vec3f neon2020{0.0f, 0.0f, 1.5f};
    const Vec3f neon_out = MergedPass3ColorFinish(
        neon2020, neon2020.b, neon2020.b, 0.0f, 0.0f, 0.0f, 6.0f, identity.data(), k_dim);
    Check(AllNonNegativeFinite(neon_out), "ACES RGC path: no NaN/negative after merged pass");

    const Vec3f vgamut_probe = LinearBt2020ToPanasonicVGamut(neon2020);
    Check(vgamut_probe.g >= 0.0f && vgamut_probe.b >= 0.0f, "ACES RGC compresses out-of-gamut negatives");

    std::printf("Failed checks: %d\n", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}