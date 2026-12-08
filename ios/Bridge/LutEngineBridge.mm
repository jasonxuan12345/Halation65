#import "LutEngineBridge.h"
#include "LutSlotState.h"
#include "lut_baker.h"
#include "cube_parser.h"
#include <memory>
#include <cstddef>
#include <mach/mach.h>

using namespace lut_engine::color;
static_assert(sizeof(BakedLut33::rgba16f) == 287496);
static_assert(alignof(BakedLut33) == 64);
static_assert(offsetof(BakedLut33, rgba16f) == 0);

@implementation LutEngineBridge {
    std::unique_ptr<BakedLut33[]> _slots;
    LutSlotState _state;
    ParsedCubeLut _baseLut, _lookLut;
    bool _hasLuts;
}
- (instancetype)init {
    self = [super init];
    if (self) _slots = std::make_unique<BakedLut33[]>(3);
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
    DualLutRecipeParams recipe;
    recipe.idt_mode = static_cast<IdtBaseplateMode>(c.idtMode);
    recipe.odt_mode = static_cast<OdtOutputMode>(c.odtMode);
    recipe.base_input_gamut_override = static_cast<CameraGamutId>(c.gamutOverride);
    recipe.base_lut = _hasLuts ? &_baseLut : nullptr;
    recipe.look_lut = _hasLuts ? &_lookLut : nullptr;
    recipe.base_opacity = c.baseOpacity; recipe.look_opacity = c.lookOpacity;
    recipe.wb_ab_offset = c.whiteBalanceAB; recipe.wb_gm_offset = c.whiteBalanceGM;
    recipe.ambient_cct_kelvin = c.ambientCctKelvin; recipe.skin_protect_strength = c.skinProtect;
    recipe.hk_density_strength = c.density; recipe.highlight_knee_t = c.highlightKnee;
    recipe.highlight_desat_eta = c.highlightDesaturation;
    recipe.sdr_reference_exposure_gain = c.sdrReferenceExposureGain;
    recipe.calib = {c.gammaCalibration, c.hlgDiffuseWhite, c.kappaOverride, c.inverseSContrast,
        c.pathBMidGray, c.softKneeStart, c.softKneeMaxLinear};
    return static_cast<NSInteger>(LutBaker33::Bake(recipe, _slots[slot]));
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
