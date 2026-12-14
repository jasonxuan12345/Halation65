#ifndef HALATION65_CORE_COLOR_S9_PANASONIC_BACKEND_H_
#define HALATION65_CORE_COLOR_S9_PANASONIC_BACKEND_H_

#include "s9_signal_align.h"

namespace lut_engine::color {

Vec3f ApplyLinearExposureAndHalation(const Vec3f& scene_linear_2020, float linear_exposure_makeup_gain,
                                    const Vec3f& halation_scatter = Vec3f{0.0f, 0.0f, 0.0f},
                                    float halation_strength = 0.0f) noexcept;

Vec3f ApplyLightweightAcesRgc(const Vec3f& rgb) noexcept;

Vec3f LinearBt2020ToPanasonicVGamut(const Vec3f& rgb2020) noexcept;

float S9LinearToPanasonicVLog1D(float x) noexcept;

Vec3f EncodeLinearVGamutToVLog(const Vec3f& linear_vgamut) noexcept;

Vec3f SampleCubeLut3DTrilinear(const Vec3f& vlog_rgb, const Vec3f* lut_data, int dim) noexcept;

Vec3f RenderS9RealtimeLutPipeline(const Vec3f& input_signal, S9CaptureTier active_tier,
                                  float linear_exposure_makeup_gain, const Vec3f* lut_data, int lut_dim,
                                  const Vec3f& halation_scatter = Vec3f{0.0f, 0.0f, 0.0f},
                                  float halation_strength = 0.0f) noexcept;

} // namespace lut_engine::color

#endif // HALATION65_CORE_COLOR_S9_PANASONIC_BACKEND_H_