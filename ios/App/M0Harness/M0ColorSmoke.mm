#include "M0ColorSmoke.h"
#include "lut_baker.h"

bool M0CheckColorCoreBake(void) {
    using namespace lut_engine::color;
    DualLutRecipeParams recipe;
    recipe.idt_mode = IdtBaseplateMode::kMaster10BitAppleLog;
    BakedLut33 lut;
    return LutBaker33::Bake(recipe, lut) == BakeStatus::kOk;
}
