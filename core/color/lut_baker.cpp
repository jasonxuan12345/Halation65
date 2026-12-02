#include "lut_baker.h"

#include "color_science.h"
#include "mobius_align.h"

#if defined(__F16C__) || (defined(_MSC_VER) && defined(__AVX2__))
#include <immintrin.h>
#endif

namespace lut_engine::color {
namespace {

constexpr uint32_t kDim = BakedLut33::kDim;
constexpr float kGridStep = 1.0f / static_cast<float>(kDim - 1);
constexpr float kLower709Join = 4.5f * k709LinearCut - 1e-5f;

bool IsValidLut(const ParsedCubeLut* lut) noexcept {
    if (lut == nullptr) {
        return true;
    }
    const size_t n = lut->dimension;
    return n >= 2 && n <= 1024 && lut->grid.size() == n * n * n;
}

struct BakeMatrices {
    Mat3f to_output;
    Mat3f to_camera;
    Mat3f to_working;
    Mat3f white_balance;
    IdtTargetGamut working_gamut = IdtTargetGamut::kLinearRec709;
};

BakeMatrices PrepareMatrices(ColorSpaceId input, ColorSpaceId working,
                             const DualLutRecipeParams& params) noexcept {
    const Mat3f wb = PrecomputeCat16WbMatrix(params.wb_ab_offset, params.wb_gm_offset, working);
    const Mat3f to_working = GetColorSpaceMatrix(input, working);
    const Mat3f input_wb = MatMul3(wb, to_working);
    const bool technical_base = params.base_lut != nullptr &&
        params.base_lut->detected_role == LutRoleType::kTechnicalBaseLog;
    const IdtTargetGamut gamut = working == ColorSpaceId::kLinearVGamut
        ? IdtTargetGamut::kLinearVGamut : IdtTargetGamut::kLinearRec709;
    BakeMatrices matrices{input_wb, Mat3f{}, to_working, wb, gamut};
    if (params.odt_mode == OdtOutputMode::kSdrRec709Filmic) {
        matrices.to_output = MatMul3(GetColorSpaceMatrix(working, ColorSpaceId::kLinearRec709), input_wb);
        if (technical_base) {
            const CameraGamutId camera = ResolveBaseLutInputGamut(
                *params.base_lut, params.base_input_gamut_override, nullptr);
            matrices.to_camera = GetWorkingToCameraGamutMatrix(working, camera);
        }
    }
    return matrices;
}

void StoreNode(uint16_t* out, const Vec3f& value) noexcept {
#if defined(__F16C__) || (defined(_MSC_VER) && defined(__AVX2__))
    const __m128 rgba = _mm_setr_ps(value.r, value.g, value.b, 1.0f);
    const __m128i half = _mm_cvtps_ph(rgba, _MM_FROUND_TO_NEAREST_INT);
    _mm_storel_epi64(reinterpret_cast<__m128i*>(out), half);
#else
    out[0] = Float32ToFloat16(value.r);
    out[1] = Float32ToFloat16(value.g);
    out[2] = Float32ToFloat16(value.b);
    out[3] = 0x3c00;
#endif
}

Vec3f MatrixColumn(const Mat3f& matrix, size_t i) noexcept {
    return {matrix.m[i], matrix.m[i + 3], matrix.m[i + 6]};
}

Vec3f EvaluateSdrNode(Vec3f lin709, const DualLutRecipeParams& params, const BakeMatrices& matrices,
                     const Vec3f& input_linear, float upper_join, bool uses_lut, bool camera,
                     const BakeSdrSampling& sampling) noexcept {
    Vec3f camera_linear{};
    if (uses_lut) {
        // At the Nikon cube-root toe even a one-bit matrix reassociation error
        // is visible. Match the reference order before encoding any LUT coordinate.
        const Vec3f working = matrices.white_balance.Apply(matrices.to_working.Apply(input_linear));
        if (camera) camera_linear = matrices.to_camera.Apply(working);
        lin709 = matrices.working_gamut == IdtTargetGamut::kLinearVGamut
            ? TransformGamutVGamutToRec709(working) : working;
    }
    const Vec3f fast = EvaluateBakedSdrPoint(lin709, camera_linear, params, sampling);
    const auto at_join = [upper_join](float c) noexcept { return c >= kLower709Join && c <= upper_join; };
    if (at_join(fast.r) || at_join(fast.g) || at_join(fast.b)) {
        // The published Rec.709 constants have a code discontinuity here. Small
        // LUT and matrix rounding differences can pick the other side of it.
        const Vec3f working = matrices.white_balance.Apply(matrices.to_working.Apply(input_linear));
        return EvaluateLmtAndOdtFromSceneLinear(working, matrices.working_gamut, params);
    }
    return fast;
}

} // namespace

BakeStatus LutBaker33::Bake(const DualLutRecipeParams& params, BakedLut33& out_main_lut,
                            BakedLut33* out_optional_assist_lut) noexcept {
    const bool pure_vlog = params.odt_mode == OdtOutputMode::kPureVLog10Bit;
    if (out_optional_assist_lut && (!pure_vlog || out_optional_assist_lut == &out_main_lut)) {
        return BakeStatus::kErrUnsupportedAssistLut;
    }
    if (!IsValidLut(params.base_lut) || !IsValidLut(params.look_lut)) {
        return BakeStatus::kErrInvalidLut;
    }
    if (!IsRecipeCombinationSupported(params)) {
        return BakeStatus::kErrUnsupportedCombination;
    }

    const bool path_a = params.idt_mode == IdtBaseplateMode::kMaster10BitHlg;
    const ColorSpaceId input_space = path_a ? ColorSpaceId::kLinearBt2020 : ColorSpaceId::kLinearRec709;
    const IdtTargetGamut gamut = pure_vlog ? IdtTargetGamut::kLinearVGamut : ResolveRecipeIdtTargetGamut(params);
    const ColorSpaceId working_space = gamut == IdtTargetGamut::kLinearVGamut
        ? ColorSpaceId::kLinearVGamut : ColorSpaceId::kLinearRec709;
    const BakeMatrices main = PrepareMatrices(input_space, working_space, params);
    const bool hdr = params.odt_mode == OdtOutputMode::kHdrRec2020Hlg;
    DualLutRecipeParams assist_params = params;
    assist_params.odt_mode = OdtOutputMode::kSdrRec709Filmic;
    const ColorSpaceId assist_space = ResolveRecipeIdtTargetGamut(assist_params) == IdtTargetGamut::kLinearVGamut
        ? ColorSpaceId::kLinearVGamut : ColorSpaceId::kLinearRec709;
    const BakeMatrices assist = out_optional_assist_lut
        ? PrepareMatrices(input_space, assist_space, assist_params) : BakeMatrices{};

    const PathBKneeContext knee = path_a ? PathBKneeContext{} : PreparePathBKneeContext(params.calib);
    float curve[kDim];
    for (uint32_t i = 0; i < kDim; ++i) {
        const float input = static_cast<float>(i) * kGridStep;
        curve[i] = path_a ? EvalIdtPathACurve1D(input, params.calib) : EvalIdtPathBFlatten1D(input, knee);
    }

    const bool sdr = params.odt_mode == OdtOutputMode::kSdrRec709Filmic;
    const float upper_join = Rec709Oetf(k709LinearCut) + 1e-5f;
    const bool camera = (sdr || out_optional_assist_lut) && params.base_lut &&
        params.base_lut->detected_role == LutRoleType::kTechnicalBaseLog;
    const bool look_active = params.look_lut && (!std::isfinite(params.look_opacity) || params.look_opacity > 0);
    const bool base_active = params.base_lut && (!std::isfinite(params.base_opacity) || params.base_opacity > 0);
    const bool uses_lut = base_active || look_active;
    BakeSdrSampling sampling;
    if (sdr || out_optional_assist_lut) {
        if (base_active) sampling.base = PrepareBakeLutSampling(*params.base_lut, look_active);
        if (look_active) sampling.look = PrepareBakeLutSampling(*params.look_lut);
    }
    uint16_t* main_out = out_main_lut.rgba16f;
    uint16_t* assist_out = out_optional_assist_lut ? out_optional_assist_lut->rgba16f : nullptr;
    for (uint32_t b = 0; b < kDim; ++b) {
        for (uint32_t g = 0; g < kDim; ++g) {
            const Vec3f main_row = MatrixColumn(main.to_output, 1) * curve[g] + MatrixColumn(main.to_output, 2) * curve[b];
            for (uint32_t r = 0; r < kDim; ++r) {
                const Vec3f input(curve[r], curve[g], curve[b]);
                const Vec3f linear = path_a ? input : ApplyIdtPathBHighlightKnee(input, knee);
                // Preserve the reference operation order at HDR gamut boundaries: a
                // near-zero residual is magnified by the HLG square-root segment.
                const Vec3f main_point = hdr ? main.white_balance.Apply(main.to_working.Apply(linear)) : path_a
                    ? MatrixColumn(main.to_output, 0) * curve[r] + main_row : main.to_output.Apply(linear);
                if (sdr) {
                    StoreNode(main_out, EvaluateSdrNode(main_point, params, main, linear, upper_join,
                        uses_lut, camera, sampling));
                } else {
                    StoreNode(main_out, EvaluateLmtAndOdtFromSceneLinear(main_point, gamut, params));
                }
                main_out += 4;
                if (assist_out) {
                    StoreNode(assist_out, EvaluateSdrNode(assist.to_output.Apply(linear),
                        assist_params, assist, linear, upper_join, uses_lut, camera, sampling));
                    assist_out += 4;
                }
            }
        }
    }
    return BakeStatus::kOk;
}

} // namespace lut_engine::color
