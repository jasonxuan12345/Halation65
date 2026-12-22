#ifndef HALATION65_CORE_COLOR_S9_SIGNAL_ALIGN_H_
#define HALATION65_CORE_COLOR_S9_SIGNAL_ALIGN_H_

#include <cstdint>

#include "lut_types.h"

namespace lut_engine::color {

enum class S9CaptureTier : uint8_t { kTierS_AppleLog = 0, kTierA_Hlg = 1 };

Vec3f Ycbcr10BitVideoRangeToBt2020Rgb(float y_raw, float cb_raw, float cr_raw) noexcept;
float S9AppleLogToLinear1D(float code) noexcept;
Vec3f DecodeTierSAppleLogToLinearBt2020(const Vec3f& log_rgb) noexcept;
float S9HlgInverseOetf1D(float e_prime) noexcept;
Vec3f DecodeTierAHlgToAlignedLinearBt2020(const Vec3f& hlg_rgb) noexcept;
float ApplyTierALumaDesharp(float y_center, float y_neighbor_avg, S9CaptureTier tier,
                            float desharp_strength = 0.25f) noexcept;
Vec3f DecodeFrontendSignalToLinearBt2020(float y_raw, float cb_raw, float cr_raw, float y_neighbor_avg,
                                         S9CaptureTier tier, float desharp_strength = 0.25f) noexcept;
float ComputeS9SoftBlackToeFactor(float current_iso, S9CaptureTier tier) noexcept;
Vec3f ApplyS9SoftBlackToe(const Vec3f& scene_linear, float soft_toe_f) noexcept;
Vec3f ApplyS9DualIlluminantDarkWb(const Vec3f& lin2020, float mu_y, float retained_warm_mired,
                                  float iso_gate = 0.0f) noexcept;

} // namespace lut_engine::color

#endif // HALATION65_CORE_COLOR_S9_SIGNAL_ALIGN_H_
