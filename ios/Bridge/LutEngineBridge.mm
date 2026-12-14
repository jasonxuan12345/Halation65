#import "LutEngineBridge.h"
#include "LutSlotState.h"
#include "lut_baker.h"
#include "cube_parser.h"
#include "cst_transform.h"
#include "color_science.h"
#include "tetrahedral_ref.h"
#include <algorithm>
#include <cmath>
#include <memory>
#include <cstddef>
#include <mach/mach.h>

using namespace lut_engine::color;

static DualLutRecipeParams RecipeFromH65ColorRecipe(
    const H65ColorRecipe& c, const ParsedCubeLut* base, const ParsedCubeLut* look) {
    DualLutRecipeParams recipe;
    recipe.idt_mode = static_cast<IdtBaseplateMode>(c.idtMode);
    recipe.odt_mode = static_cast<OdtOutputMode>(c.odtMode);
    recipe.base_input_gamut_override = static_cast<CameraGamutId>(c.gamutOverride);
    recipe.base_lut = base;
    recipe.look_lut = look;
    recipe.base_opacity = c.baseOpacity;
    recipe.look_opacity = c.lookOpacity;
    recipe.wb_ab_offset = c.whiteBalanceAB;
    recipe.wb_gm_offset = c.whiteBalanceGM;
    recipe.ambient_cct_kelvin = c.ambientCctKelvin;
    recipe.skin_protect_strength = c.skinProtect;
    recipe.hk_density_strength = c.density;
    recipe.highlight_knee_t = c.highlightKnee;
    recipe.highlight_desat_eta = c.highlightDesaturation;
    recipe.sdr_reference_exposure_gain = c.sdrReferenceExposureGain;
    recipe.calib = {c.gammaCalibration, c.hlgDiffuseWhite, c.kappaOverride, c.inverseSContrast,
        c.pathBMidGray, c.softKneeStart, c.softKneeMaxLinear};
    return recipe;
}

static inline float solveExact8BitMidGrayInput(const ColorCalibrationConfig& calib) {
    float lo = 0.25f, hi = 0.65f;
    for (int i = 0; i < 12; ++i) {
        const float mid = 0.5f * (lo + hi);
        const Vec3f lin = ApplyIdtPathB_8BitFallback({mid, mid, mid}, calib, IdtTargetGamut::kLinearRec709);
        if (lin.g < 0.18f) {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    return 0.5f * (lo + hi);
}

static inline void getExactIdtInputAnchors(
    IdtBaseplateMode idtMode, const ColorCalibrationConfig& calib, float& outMidIn, float& outHiIn) {
    if (idtMode == IdtBaseplateMode::kMaster10BitAppleLog) {
        outMidIn = 0.488272f;
        outHiIn = 0.780300f;
    } else if (idtMode == IdtBaseplateMode::kMaster10BitHlg) {
        const float kappa = ResolvePathAKappa(calib);
        const float eMid = 0.18f / std::max(kappa, 1e-4f);
        outMidIn = (eMid <= 1.0f / 12.0f) ? std::sqrt(3.0f * eMid) : 0.37832f;
        const float eHi = 2.04f / std::max(kappa, 1e-4f);
        outHiIn = (eHi <= 1.0f / 12.0f)
            ? std::sqrt(3.0f * eHi)
            : (0.17883277f * std::log(12.0f * eHi - 0.28466892f) + 0.55991073f);
    } else {
        outMidIn = solveExact8BitMidGrayInput(calib);
        outHiIn = 0.850000f;
    }
}

static inline float decodeOdtToLinearScalar(float v, OdtOutputMode odtMode) {
    const float c = std::max(v, 0.0f);
    if (static_cast<uint8_t>(odtMode) == 3) {
        return (c <= 0.04045f) ? (c / 12.92f) : std::pow((c + 0.055f) / 1.055f, 2.4f);
    }
    return std::pow(c, 2.4f);
}

static inline float decodeOdtToLinearLuma(const Vec3f& enc, OdtOutputMode odtMode) {
    return 0.2126f * decodeOdtToLinearScalar(enc.r, odtMode)
         + 0.7152f * decodeOdtToLinearScalar(enc.g, odtMode)
         + 0.0722f * decodeOdtToLinearScalar(enc.b, odtMode);
}

static inline float maxChannelLin(const Vec3f& enc, OdtOutputMode odtMode) {
    const float peakEnc = std::max({enc.r, enc.g, enc.b});
    return std::max(decodeOdtToLinearScalar(peakEnc, odtMode), 1e-4f);
}

static H65BakedLutExposureMeta evaluateBakedLutExposureMeta(
    const BakedLut33& baked,
    const BakedLut33& neutralRefBaked,
    const DualLutRecipeParams& params) {
    float midIn = 0.488272f, hiIn = 0.780300f;
    getExactIdtInputAnchors(params.idt_mode, params.calib, midIn, hiIn);

    const auto midOut = SampleBakedLut33Tetrahedral(baked, {midIn, midIn, midIn});
    const auto refMidOut = SampleBakedLut33Tetrahedral(neutralRefBaked, {midIn, midIn, midIn});
    const float yLinMid = std::max(decodeOdtToLinearLuma(midOut, params.odt_mode), 1e-4f);
    const float yRefLinMid = std::max(decodeOdtToLinearLuma(refMidOut, params.odt_mode), 1e-4f);
    const float midtoneBiasEV = std::clamp(std::log2(yLinMid / yRefLinMid), -1.2f, 1.2f);

    const float lowCh = hiIn * 0.25f;
    const Vec3f probes[4] = {
        {hiIn, hiIn, hiIn},
        {hiIn, lowCh, lowCh},
        {lowCh, hiIn, lowCh},
        {lowCh, lowCh, hiIn},
    };
    float maxRatioLin = 1e-4f;
    for (int i = 0; i < 4; ++i) {
        const auto pBaked = SampleBakedLut33Tetrahedral(baked, probes[i]);
        const auto pRef = SampleBakedLut33Tetrahedral(neutralRefBaked, probes[i]);
        const float ratio = maxChannelLin(pBaked, params.odt_mode) / maxChannelLin(pRef, params.odt_mode);
        maxRatioLin = std::max(maxRatioLin, ratio);
    }
    const float headroomBiasEV = std::clamp(std::log2(maxRatioLin), -0.8f, 1.0f);
    return {midtoneBiasEV, headroomBiasEV};
}
static_assert(sizeof(BakedLut33::rgba16f) == 287496);
static_assert(alignof(BakedLut33) == 64);
static_assert(offsetof(BakedLut33, rgba16f) == 0);

namespace {
constexpr uint32_t kVLogBakeDim = 33u;

void StoreVLogBakeNode(uint16_t* out, const Vec3f& value) noexcept {
    out[0] = Float32ToFloat16(value.r);
    out[1] = Float32ToFloat16(value.g);
    out[2] = Float32ToFloat16(value.b);
    out[3] = 0x3c00u;
}
} // namespace

@implementation LutEngineBridge {
    std::unique_ptr<BakedLut33[]> _slots;
    std::unique_ptr<BakedLut33[]> _vlogSlots;
    LutSlotState _state;
    ParsedCubeLut _baseLut, _lookLut;
    bool _hasLuts;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _slots = std::make_unique<BakedLut33[]>(3);
        _vlogSlots = std::make_unique<BakedLut33[]>(3);
    }
    return self;
}
- (NSInteger)reserveWriteSlot { return _state.reserveWrite(); }
+ (H65ColorRecipe)defaultRecipeForMode:(NSInteger)mode {
    const DualLutRecipeParams p;
    return {static_cast<uint32_t>(mode), static_cast<uint32_t>(OdtOutputMode::kSdrSrgbFilmic), 0,
        p.base_opacity, p.look_opacity, p.wb_ab_offset, p.wb_gm_offset,
        p.ambient_cct_kelvin, p.skin_protect_strength, p.hk_density_strength,
        p.highlight_knee_t, p.highlight_desat_eta, p.calib.gamma_calib,
        p.calib.hlg_diffuse_white_signal, p.calib.kappa_override, p.calib.inv_s_contrast,
        p.calib.path_b_mid_grey_signal, p.calib.soft_knee_tk, p.calib.soft_knee_max_lin,
        p.sdr_reference_exposure_gain};
}
- (NSInteger)loadBaseCube:(NSData *)base lookCube:(NSData *)look {
    return [self loadBaseCube:base baseName:@"base.cube" lookCube:look lookName:@"look.cube"];
}
- (NSInteger)loadBaseCube:(NSData *)base baseName:(NSString *)baseName
                lookCube:(NSData *)look lookName:(NSString *)lookName {
    if (base.length == 0) return 100 + static_cast<NSInteger>(CubeParseStatus::kErrEmptyInput);
    if (look.length == 0) return 200 + static_cast<NSInteger>(CubeParseStatus::kErrEmptyInput);
    ParsedCubeLut first, second;
    const char *baseHint = baseName.UTF8String;
    const auto a = ParseCubeFromBuffer(std::string(static_cast<const char *>(base.bytes), base.length),
        baseHint ? baseHint : "", first);
    if (a != CubeParseStatus::kOk) return 100 + static_cast<NSInteger>(a);
    const char *lookHint = lookName.UTF8String;
    const auto b = ParseCubeFromBuffer(std::string(static_cast<const char *>(look.bytes), look.length),
        lookHint ? lookHint : "", second);
    if (b != CubeParseStatus::kOk) return 200 + static_cast<NSInteger>(b);
    _baseLut = std::move(first); _lookLut = std::move(second); _hasLuts = true;
    return 0;
}
- (void)clearCubes { _hasLuts = false; }
+ (uint64_t)physicalFootprintBytes {
    task_vm_info_data_t info{};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    const auto result = task_info(mach_task_self(), TASK_VM_INFO,
        reinterpret_cast<task_info_t>(&info), &count);
    return result == KERN_SUCCESS ? info.phys_footprint : 0;
}
- (NSInteger)bakeSlot:(NSInteger)slot mode:(NSInteger)mode whiteBalance:(float)whiteBalance {
    H65ColorRecipe controls = [LutEngineBridge defaultRecipeForMode:mode];
    controls.whiteBalanceAB = whiteBalance;
    return [self bakeSlot:slot recipe:controls];
}
- (NSInteger)bakeSlot:(NSInteger)slot recipe:(H65ColorRecipe)c {
    if (slot < 0 || slot >= 3 || c.idtMode > 2 || c.odtMode > 3 || c.gamutOverride > 9) return -1;
    const float values[] = {c.baseOpacity, c.lookOpacity, c.whiteBalanceAB, c.whiteBalanceGM,
        c.ambientCctKelvin, c.skinProtect, c.density, c.highlightKnee, c.highlightDesaturation,
        c.gammaCalibration, c.hlgDiffuseWhite, c.kappaOverride, c.inverseSContrast,
        c.pathBMidGray, c.softKneeStart, c.softKneeMaxLinear, c.sdrReferenceExposureGain};
    for (float value : values) if (!std::isfinite(value)) return -1;
    const DualLutRecipeParams recipe = RecipeFromH65ColorRecipe(
        c, _hasLuts ? &_baseLut : nullptr, _hasLuts ? &_lookLut : nullptr);
    return static_cast<NSInteger>(LutBaker33::Bake(recipe, _slots[slot]));
}
- (NSInteger)bakeVLogSlot:(NSInteger)slot recipe:(H65ColorRecipe)c {
    if (slot < 0 || slot >= 3 || c.idtMode > 2 || c.odtMode > 3 || c.gamutOverride > 9) return -1;
    const float values[] = {c.baseOpacity, c.lookOpacity, c.whiteBalanceAB, c.whiteBalanceGM,
        c.ambientCctKelvin, c.skinProtect, c.density, c.highlightKnee, c.highlightDesaturation,
        c.gammaCalibration, c.hlgDiffuseWhite, c.kappaOverride, c.inverseSContrast,
        c.pathBMidGray, c.softKneeStart, c.softKneeMaxLinear, c.sdrReferenceExposureGain};
    for (float value : values) if (!std::isfinite(value)) return -1;
    const DualLutRecipeParams recipe = RecipeFromH65ColorRecipe(
        c, _hasLuts ? &_baseLut : nullptr, _hasLuts ? &_lookLut : nullptr);
    const Mat3f wb = PrecomputeCat16WbMatrix(
        recipe.wb_ab_offset, recipe.wb_gm_offset, ColorSpaceId::kLinearVGamut);
    uint16_t* out = _vlogSlots[static_cast<size_t>(slot)].rgba16f;
  const float denom = static_cast<float>(kVLogBakeDim - 1u);
    for (uint32_t ib = 0u; ib < kVLogBakeDim; ++ib) {
        const float vb = static_cast<float>(ib) / denom;
        for (uint32_t ig = 0u; ig < kVLogBakeDim; ++ig) {
            const float vg = static_cast<float>(ig) / denom;
            for (uint32_t ir = 0u; ir < kVLogBakeDim; ++ir) {
                const float vr = static_cast<float>(ir) / denom;
                const Vec3f linear_vg(VLogToLinear(vr), VLogToLinear(vg), VLogToLinear(vb));
                const Vec3f c_wb = wb.Apply(linear_vg);
                const Vec3f graded = EvaluateLmtAndOdtFromSceneLinear(
                    c_wb, IdtTargetGamut::kLinearVGamut, recipe);
                StoreVLogBakeNode(out, graded);
                out += 4u;
            }
        }
    }
    return 0;
}
- (const void *)vlogBytesForSlot:(NSInteger)slot {
    NSParameterAssert(slot >= 0 && slot < 3);
    return _vlogSlots[slot].rgba16f;
}
- (H65BakedLutExposureMeta)exposureMetaForSlot:(NSInteger)slot recipe:(H65ColorRecipe)c {
    NSParameterAssert(slot >= 0 && slot < 3);
    const DualLutRecipeParams recipe = RecipeFromH65ColorRecipe(
        c, _hasLuts ? &_baseLut : nullptr, _hasLuts ? &_lookLut : nullptr);
    DualLutRecipeParams neutralRecipe = recipe;
    neutralRecipe.base_lut = nullptr;
    neutralRecipe.look_lut = nullptr;
    BakedLut33 neutralRefBaked{};
    LutBaker33::Bake(neutralRecipe, neutralRefBaked);
    return evaluateBakedLutExposureMeta(_slots[static_cast<size_t>(slot)], neutralRefBaked, recipe);
}
- (const void *)bytesForSlot:(NSInteger)slot {
    NSParameterAssert(slot >= 0 && slot < 3);
    return _slots[slot].rgba16f;
}
- (uint32_t)checksumForSlot:(NSInteger)slot {
    NSParameterAssert(slot >= 0 && slot < 3);
    uint32_t sum = 0;
    const auto *bytes = _slots[slot].rgba16f;
    for (uint32_t i = 0; i < BakedLut33::kTotalNodes; ++i) {
        const uint32_t rg = uint32_t(bytes[i * 4]) | (uint32_t(bytes[i * 4 + 1]) << 16);
        const uint32_t ba = uint32_t(bytes[i * 4 + 2]) | (uint32_t(bytes[i * 4 + 3]) << 16);
        uint32_t h = (rg ^ ((ba << 13) | (ba >> 19)) ^ (i * 0x9e3779b9u)) * 0x85ebca6bu;
        sum += h ^ (h >> 16);
    }
    return sum;
}
- (void)publishSlot:(NSInteger)slot { _state.publish(static_cast<int>(slot)); }
- (void)cancelWrite { _state.cancelWrite(); }
- (NSInteger)acquireReadSlot { return _state.acquireRead(); }
- (void)releaseReadSlot:(NSInteger)slot { _state.releaseRead(static_cast<int>(slot)); }
@end
