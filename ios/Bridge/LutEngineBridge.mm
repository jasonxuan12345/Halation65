#import "LutEngineBridge.h"
#include "LutSlotState.h"
#include "lut_baker.h"
#include <memory>
#include <cstddef>

using namespace lut_engine::color;
static_assert(sizeof(BakedLut33::rgba16f) == 287496);
static_assert(alignof(BakedLut33) == 64);
static_assert(offsetof(BakedLut33, rgba16f) == 0);

@implementation LutEngineBridge {
    std::unique_ptr<BakedLut33[]> _slots;
    LutSlotState _state;
}
- (instancetype)init {
    self = [super init];
    if (self) _slots = std::make_unique<BakedLut33[]>(3);
    return self;
}
- (NSInteger)reserveWriteSlot { return _state.reserveWrite(); }
- (NSInteger)bakeSlot:(NSInteger)slot mode:(NSInteger)mode whiteBalance:(float)whiteBalance {
    NSParameterAssert(slot >= 0 && slot < 3);
    NSParameterAssert(mode >= 0 && mode <= 2);
    DualLutRecipeParams recipe;
    recipe.idt_mode = static_cast<IdtBaseplateMode>(mode);
    recipe.wb_ab_offset = whiteBalance;
    // The harness presents SDR through an explicit sRGB Metal layer.
    recipe.odt_mode = OdtOutputMode::kSdrSrgbFilmic;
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
