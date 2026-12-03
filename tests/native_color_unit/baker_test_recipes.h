#ifndef REALTIME_LUT_CAMERA_BAKER_TEST_RECIPES_H_
#define REALTIME_LUT_CAMERA_BAKER_TEST_RECIPES_H_

#include <array>

#include "lut_baker.h"

namespace baker_tests {
using namespace lut_engine::color;

inline ParsedCubeLut MakeLut(bool technical, uint32_t n = 33) {
    ParsedCubeLut lut;
    lut.dimension = n;
    lut.detected_role = technical ? LutRoleType::kTechnicalBaseLog : LutRoleType::kCreativeLook709;
    lut.detected_curve_id = KnownLogCurveId::kSonySLog3;
    lut.detected_input_gamut = CameraGamutId::kSGamut3Cine;
    lut.grid.reserve(static_cast<size_t>(n) * n * n);
    for (uint32_t b = 0; b < n; ++b) {
        for (uint32_t g = 0; g < n; ++g) {
            for (uint32_t r = 0; r < n; ++r) {
                const Vec3f c = Vec3f(static_cast<float>(r), static_cast<float>(g), static_cast<float>(b)) *
                    (1.0f / static_cast<float>(n - 1));
                lut.grid.push_back(technical
                    ? Vec3f(0.94f * c.r, 0.90f * c.g + 0.04f * c.r, 0.88f * c.b + 0.035f)
                    : Vec3f(0.90f * c.r + 0.08f * c.g, 0.94f * c.g + 0.025f * c.b, 0.91f * c.b + 0.06f * c.r));
            }
        }
    }
    lut.UpdateDomainInvSpan();
    lut.UpdateBakeSampling();
    return lut;
}

struct Scenario {
    const char* name;
    DualLutRecipeParams params;
    bool assist = false;
    bool performance_gate = false;
};

inline std::array<Scenario, 9> Scenarios(const ParsedCubeLut& base, const ParsedCubeLut& look) {
    DualLutRecipeParams plain;
    plain.wb_ab_offset = 0.25f;
    plain.wb_gm_offset = -0.15f;
    plain.ambient_cct_kelvin = 3200.0f;
    DualLutRecipeParams single = plain;
    single.base_lut = &base;
    DualLutRecipeParams dual = single;
    dual.look_lut = &look;
    dual.look_opacity = 0.83f;
    DualLutRecipeParams mixed = dual;
    mixed.base_opacity = 0.7f;
    DualLutRecipeParams srgb = mixed;
    srgb.odt_mode = OdtOutputMode::kSdrSrgbFilmic;
    DualLutRecipeParams path_b = mixed;
    path_b.idt_mode = IdtBaseplateMode::kArctic8Bit709;
    DualLutRecipeParams vlog = dual;
    vlog.odt_mode = OdtOutputMode::kPureVLog10Bit;
    DualLutRecipeParams vlog_b = plain;
    vlog_b.idt_mode = IdtBaseplateMode::kArctic8Bit709;
    vlog_b.odt_mode = OdtOutputMode::kPureVLog10Bit;
    DualLutRecipeParams hdr = plain;
    hdr.odt_mode = OdtOutputMode::kHdrRec2020Hlg;
    return {{{"no LUT", plain, false, false}, {"Log Base", single},
             {"dual LUT 100%", dual, false, true}, {"dual LUT 70%", mixed, false, true},
             {"sRGB dual LUT 70%", srgb}, {"Path B dual LUT", path_b}, {"Pure V-Log + SDR", vlog, true},
             {"Path B Pure V-Log + SDR", vlog_b, true}, {"HDR HLG", hdr}}};
}
} // namespace baker_tests

#endif
