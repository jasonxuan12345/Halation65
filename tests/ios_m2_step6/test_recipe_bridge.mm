#import "../../ios/Bridge/LutEngineBridge.h"
#include <cmath>
#include <cstdio>
#include <cstdlib>

static int checks = 0;
static void check(bool condition, const char *label) {
    ++checks;
    if (!condition) { std::fprintf(stderr,"FAIL: %s\n",label); std::exit(1); }
}

int main() {
    @autoreleasepool {
        LutEngineBridge *bridge = [LutEngineBridge new];
        auto bake = [bridge](H65ColorRecipe recipe) {
            const NSInteger slot = [bridge reserveWriteSlot];
            check(slot >= 0,"reserve a free writer");
            check([bridge bakeSlot:slot recipe:recipe] == 0,"full recipe bake");
            const uint32_t value = [bridge checksumForSlot:slot];
            [bridge publishSlot:slot];
            return value;
        };
        auto recipe = [LutEngineBridge defaultRecipeForMode:2];
        const uint32_t plain = bake(recipe);
        NSInteger slot = [bridge reserveWriteSlot];
        check([bridge bakeSlot:slot mode:2 whiteBalance:0] == 0,"legacy WB endpoint");
        check([bridge checksumForSlot:slot] == plain,"legacy/default recipe equivalence");
        [bridge publishSlot:slot];
        NSData *base = [@"TITLE \"VLog V-Gamut to Rec709 synthetic\"\nLUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *look = [@"TITLE \"Rec709 creative synthetic\"\nLUT_3D_SIZE 2\n0.01 0.02 0.03\n0.98 0.02 0.03\n0.01 0.94 0.03\n0.98 0.94 0.03\n0.01 0.02 0.90\n0.98 0.02 0.90\n0.01 0.94 0.90\n0.98 0.94 0.90\n" dataUsingEncoding:NSUTF8StringEncoding];
        check([bridge loadBaseCube:base baseName:@"vlog.cube" lookCube:look lookName:@"look.cube"] == 0,"cold pair load with names");
        const uint32_t original = bake(recipe);
        recipe.lookOpacity = 0;
        check(bake(recipe) != original,"look opacity reaches core");
        recipe = [LutEngineBridge defaultRecipeForMode:2]; recipe.baseOpacity = 0;
        check(bake(recipe) != original,"base opacity reaches core");
        recipe = [LutEngineBridge defaultRecipeForMode:2]; recipe.whiteBalanceGM = 0.4f;
        check(bake(recipe) != original,"GM white-balance axis reaches core");
        recipe = [LutEngineBridge defaultRecipeForMode:2]; recipe.whiteBalanceAB = -0.4f;
        check(bake(recipe) != original,"AB white-balance axis reaches core");
        for (NSInteger mode = 0; mode < 3; ++mode) {
            recipe = [LutEngineBridge defaultRecipeForMode:mode];
            check(bake(recipe) != 0,"all three baseplates bake with real pair");
        }
        recipe = [LutEngineBridge defaultRecipeForMode:2];
        check([bridge loadBaseCube:[NSData data] lookCube:look] != 0,"empty base rejected");
        check([bridge loadBaseCube:base lookCube:[@"bad" dataUsingEncoding:NSUTF8StringEncoding]] != 0,"malformed look rejected");
        check(bake(recipe) == original,"failed pair load is atomic");
        slot = [bridge reserveWriteSlot]; recipe.whiteBalanceAB = NAN;
        check([bridge bakeSlot:slot recipe:recipe] == -1,"NaN cannot enter bake");
        [bridge cancelWrite];
        recipe = [LutEngineBridge defaultRecipeForMode:2]; recipe.gammaCalibration = INFINITY;
        slot = [bridge reserveWriteSlot];
        check([bridge bakeSlot:slot recipe:recipe] == -1,"nonfinite calibration rejected");
        [bridge cancelWrite];
        [bridge clearCubes];
        recipe = [LutEngineBridge defaultRecipeForMode:2];
        check(bake(recipe) == plain,"clear restores normal recipe");
        check([LutEngineBridge physicalFootprintBytes] > 0,"own-process physical footprint available");
    }
    std::printf("M2 Step6: %d native recipe bridge checks PASS\n",checks);
}
