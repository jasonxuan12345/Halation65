#include "h1_builtin_reference.h"

namespace h1_builtin {
using namespace lut_engine::color;

namespace {
void FillGrid(ParsedCubeLut& lut, bool technical) {
    constexpr uint32_t kN = 33u;
    lut.dimension = kN;
    lut.detected_role = technical ? LutRoleType::kTechnicalBaseLog : LutRoleType::kCreativeLook709;
    lut.detected_curve_id = KnownLogCurveId::kPanasonicVLog;
    lut.detected_input_gamut = CameraGamutId::kVGamut;
    lut.header_and_name_lower = technical ? "h1_builtin_lumix_ref" : "h1_builtin_fuji_ref";
    lut.grid.clear();
    lut.grid.reserve(static_cast<size_t>(kN) * kN * kN);
    const float denom = static_cast<float>(kN - 1u);
    for (uint32_t b = 0; b < kN; ++b) {
        for (uint32_t g = 0; g < kN; ++g) {
            for (uint32_t r = 0; r < kN; ++r) {
                const Vec3f c(static_cast<float>(r) / denom, static_cast<float>(g) / denom,
                    static_cast<float>(b) / denom);
                lut.grid.push_back(technical
                        ? Vec3f(0.94f * c.r, 0.90f * c.g + 0.04f * c.r, 0.88f * c.b + 0.035f)
                        : Vec3f(0.90f * c.r + 0.08f * c.g, 0.94f * c.g + 0.025f * c.b,
                              0.91f * c.b + 0.06f * c.r));
            }
        }
    }
    lut.UpdateDomainInvSpan();
    lut.UpdateBakeSampling();
}
}  // namespace

void FillReferenceBase(ParsedCubeLut& out) {
    FillGrid(out, true);
}

void FillReferenceLook(ParsedCubeLut& out) {
    FillGrid(out, false);
}
}  // namespace h1_builtin