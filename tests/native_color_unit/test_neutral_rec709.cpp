#include "lut_baker.h"
#include "color_science.h"
#include "tetrahedral_ref.h"

#include <algorithm>
#include <cmath>
#include <cstdio>

using namespace lut_engine::color;

namespace {
double InverseHlg(double x) {
    return x <= 0.5 ? x * x / 3.0 : (std::exp((x - 0.55991073) / 0.17883277) + 0.28466892) / 12.0;
}
double Decode(double x, IdtBaseplateMode mode) {
    if (mode == IdtBaseplateMode::kMaster10BitHlg) return InverseHlg(x) / InverseHlg(0.75);
    if (mode == IdtBaseplateMode::kMaster10BitAppleLog)
        return std::exp2((x - 0.69336945) / 0.08550479) - 0.00964052;
    return std::pow(x, 2.4);
}
float Encode709(double x) {
    return static_cast<float>(x < 0.018 ? 4.5 * (std::max)(0.0, x) : 1.099 * std::pow(x, 0.45) - 0.099);
}
Vec3f Reference(Vec3f input, IdtBaseplateMode mode) {
    const double r = Decode(input.r, mode), g = Decode(input.g, mode), b = Decode(input.b, mode);
    if (mode == IdtBaseplateMode::kArctic8Bit709) return {Encode709(r), Encode709(g), Encode709(b)};
    return {Encode709(1.6604910021 * r - 0.5876411388 * g - 0.0728498633 * b),
            Encode709(-0.1245504745 * r + 1.1328998971 * g - 0.0083494226 * b),
            Encode709(-0.0181507634 * r - 0.1005788980 * g + 1.1187296614 * b)};
}
bool Near(Vec3f actual, Vec3f expected, float tolerance) {
    const float error = (std::max)({std::fabs(actual.r - expected.r), std::fabs(actual.g - expected.g), std::fabs(actual.b - expected.b)});
    if (!std::isfinite(error) || error > tolerance) {
        std::printf("FAIL actual=(%.7f, %.7f, %.7f) expected=(%.7f, %.7f, %.7f) error=%.7f\n",
                    actual.r, actual.g, actual.b, expected.r, expected.g, expected.b, error);
        return false;
    }
    return true;
}
}

int main() {
    int failures = 0;
    for (auto mode : {IdtBaseplateMode::kMaster10BitHlg, IdtBaseplateMode::kMaster10BitAppleLog, IdtBaseplateMode::kArctic8Bit709}) {
        DualLutRecipeParams recipe;
        recipe.idt_mode = mode;
        recipe.odt_mode = OdtOutputMode::kSdrRec709Filmic;
        recipe.base_opacity = 0; recipe.look_opacity = 0;
        recipe.hk_density_strength = 0; recipe.highlight_desat_eta = 0;
        if (mode == IdtBaseplateMode::kArctic8Bit709) {
            recipe.calib.inv_s_contrast = 0;
            recipe.calib.path_b_mid_grey_signal = static_cast<float>(std::pow(0.18, 1.0 / 2.4));
            recipe.calib.soft_knee_tk = 0.96f;
            recipe.calib.soft_knee_max_lin = 1;
        }
        BakedLut33 baked{};
        if (LutBaker33::Bake(recipe, baked) != BakeStatus::kOk) return 1;
        // Grid nodes avoid conflating FP16 bake error with interpolation error.
        for (Vec3f input : {Vec3f(0.5f, 0.5f, 0.5f), Vec3f(0.5f, 0.46875f, 0.46875f),
                           Vec3f(0.46875f, 0.5f, 0.46875f), Vec3f(0.46875f, 0.46875f, 0.5f)}) {
            if (!Near(SampleBakedLut33Tetrahedral(baked, input), Reference(input, mode), 0.0006f)) ++failures;
        }
        if (mode == IdtBaseplateMode::kArctic8Bit709) {
            for (Vec3f input : {Vec3f(0.5f, 0, 0), Vec3f(0, 0.5f, 0), Vec3f(0, 0, 0.5f)}) {
                if (!Near(SampleBakedLut33Tetrahedral(baked, input), Reference(input, mode), 0.0006f)) ++failures;
            }
            const float mid = recipe.calib.path_b_mid_grey_signal;
            const Vec3f output = SampleBakedLut33Tetrahedral(baked, {mid, mid, mid});
            const float expected = Encode709(0.18);
            if (!Near(output, {expected, expected, expected}, 0.0006f)) ++failures;
            const double recovered = std::pow((output.r + 0.099) / 1.099, 1.0 / 0.45);
            if (std::fabs(recovered - 0.18) > 0.0006) ++failures;
            std::printf("BT1886 mid %.7f -> Rec709 %.7f -> linear %.7f (no 1.53x gain)\n", mid, output.r, recovered);
        }
        // The natural SDR look is opt-in; never change the neutral reference.
        DualLutRecipeParams natural = recipe;
        natural.sdr_reference_exposure_gain = 1.15f;
        BakedLut33 natural_baked{};
        if (LutBaker33::Bake(natural, natural_baked) != BakeStatus::kOk) return 1;
        float previous = -1.0f;
        for (int i = 0; i <= 32; ++i) {
            const float code = static_cast<float>(i) / 32.0f;
            const Vec3f input{code, code, code};
            const Vec3f actual = SampleBakedLut33Tetrahedral(natural_baked, input);
            if (!Near(actual, EvaluateFullColorPipelinePoint(input, natural), 0.0006f)) ++failures;
            if (!Near(actual, {actual.r, actual.r, actual.r}, 0.0006f)) ++failures;
            if (!(actual.r >= previous && actual.r >= 0.0f && actual.r < 1.0f)) ++failures;
            if (i == 0 && mode != IdtBaseplateMode::kMaster10BitAppleLog && actual.r != 0.0f) ++failures;
            previous = actual.r;
        }
        const Vec3f mid_input{0.5f, 0.5f, 0.5f};
        const Vec3f before = SampleBakedLut33Tetrahedral(baked, mid_input);
        const Vec3f after = SampleBakedLut33Tetrahedral(natural_baked, mid_input);
        if (!(after.r > before.r + 0.025f)) ++failures;
        std::printf("Natural SDR mode=%u mid %.7f -> %.7f; peak %.7f\n",
                    static_cast<unsigned>(mode), before.r, after.r, previous);
    }
    std::printf("Neutral Rec709 bake: %s\n", failures == 0 ? "PASS" : "FAIL");
    return failures == 0 ? 0 : 1;
}
