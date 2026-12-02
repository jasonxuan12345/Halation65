#ifndef REALTIME_LUT_CAMERA_COLOR_LUT_BAKER_H_
#define REALTIME_LUT_CAMERA_COLOR_LUT_BAKER_H_

#include "lut_types.h"

namespace lut_engine::color {

enum class BakeStatus : uint8_t {
    kOk,
    kErrUnsupportedCombination,
    kErrUnsupportedAssistLut,
    kErrInvalidLut,
};

class LutBaker33 {
public:
    // Pure V-Log may also produce an SDR monitoring LUT in a distinct output buffer.
    static BakeStatus Bake(const DualLutRecipeParams& params, BakedLut33& out_main_lut,
                           BakedLut33* out_optional_assist_lut = nullptr) noexcept;
};

} // namespace lut_engine::color

#endif // REALTIME_LUT_CAMERA_COLOR_LUT_BAKER_H_
