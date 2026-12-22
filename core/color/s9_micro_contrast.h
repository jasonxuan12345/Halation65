#ifndef HALATION65_CORE_COLOR_S9_MICRO_CONTRAST_H_
#define HALATION65_CORE_COLOR_S9_MICRO_CONTRAST_H_

#include "lut_types.h"

namespace lut_engine::color {

Vec3f LinearRgbToYCoCg(const Vec3f& rgb) noexcept;

Vec3f YCoCgToLinearRgb(float y_orig, float co, float cg) noexcept;

Vec3f ApplyCameraOpticsMicroContrastAndChromaClean(
    const Vec3f& center_linear_2020,
    float fine_neighborhood_y,
    float medium_neighborhood_y,
    float filtered_co,
    float filtered_cg,
    float micro_contrast_amount = 0.22f,
    float iso_gate = 0.0f) noexcept;

void FilterYCoCgChromaBilateralPatch(
    const Vec3f* patch_5x5,
    float sigma_spatial,
    float sigma_luma_rel,
    float sigma_chroma_rel,
    float& out_co,
    float& out_cg) noexcept;

} // namespace lut_engine::color

#endif // HALATION65_CORE_COLOR_S9_MICRO_CONTRAST_H_