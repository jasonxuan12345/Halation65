#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Value-only M2 control contract. Cube ownership remains on the single producer.
typedef struct {
    uint32_t idtMode, odtMode, gamutOverride;
    float baseOpacity, lookOpacity, whiteBalanceAB, whiteBalanceGM;
    float ambientCctKelvin, skinProtect, density, highlightKnee, highlightDesaturation;
    float gammaCalibration, hlgDiffuseWhite, kappaOverride, inverseSContrast;
    float pathBMidGray, softKneeStart, softKneeMaxLinear;
    float sdrReferenceExposureGain;
} H65ColorRecipe;

typedef struct {
    float desharp, inverseLTM, halation, halationDamping, vignette;
    float grainSigma, previewGrainCompensation, chromaOffsetScale;
    uint32_t seriousThermal1Tap;
} H65OpticalControls;

typedef struct {
    float midtoneBiasEV;   // 当前 3D LUT 相比无 LUT 中性基准的中灰明度偏移 (EV)
    float headroomBiasEV;  // 当前 3D LUT 相比无 LUT 中性基准的高光推高偏移 (EV, >0 需减曝保护)
} H65BakedLutExposureMeta;

@interface LutEngineBridge : NSObject
+ (H65ColorRecipe)defaultRecipeForMode:(NSInteger)mode NS_SWIFT_NAME(defaultRecipe(mode:));
// Cold path. Parse both cubes before replacing either; single producer only.
- (NSInteger)loadBaseCube:(NSData *)base lookCube:(NSData *)look NS_SWIFT_NAME(loadCubes(base:look:));
- (NSInteger)loadBaseCube:(NSData *)base baseName:(NSString *)baseName
                lookCube:(NSData *)look lookName:(NSString *)lookName
    NS_SWIFT_NAME(loadCubes(base:baseName:look:lookName:));
- (void)clearCubes;
- (NSInteger)bakeSlot:(NSInteger)slot recipe:(H65ColorRecipe)recipe NS_SWIFT_NAME(bake(slot:recipe:));
+ (uint64_t)physicalFootprintBytes;
// One producer only: reserve -> bake -> upload bytes -> publish (or cancel).
// A negative reservation skips this update immediately; never wait for a GPU slot.
// Readers MUST release only after their command buffer completes, including errors.
// S=2, A=0, B=1: same stable values as IdtBaseplateMode.
- (NSInteger)reserveWriteSlot;
- (NSInteger)bakeSlot:(NSInteger)slot mode:(NSInteger)mode whiteBalance:(float)whiteBalance;
- (const void *)bytesForSlot:(NSInteger)slot;
- (uint32_t)checksumForSlot:(NSInteger)slot;
- (void)publishSlot:(NSInteger)slot;
- (void)cancelWrite;
- (NSInteger)acquireReadSlot;
- (void)releaseReadSlot:(NSInteger)slot;
- (H65BakedLutExposureMeta)exposureMetaForSlot:(NSInteger)slot recipe:(H65ColorRecipe)recipe
    NS_SWIFT_NAME(exposureMeta(slot:recipe:));
- (NSInteger)bakeVLogSlot:(NSInteger)slot recipe:(H65ColorRecipe)recipe NS_SWIFT_NAME(bakeVLog(slot:recipe:));
- (const void *)vlogBytesForSlot:(NSInteger)slot;
@end
NS_ASSUME_NONNULL_END
