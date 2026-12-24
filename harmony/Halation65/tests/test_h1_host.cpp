#include "color_h1_regression.h"

#include "color_science.h"
#include "cube_parser.h"
#include "lut_baker.h"
#include "tetrahedral_ref.h"

#include <cmath>
#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>

namespace {
using namespace lut_engine::color;

constexpr size_t kExpectedBakedBytes = 287496u;

#ifndef HALATION65_REPO_ROOT
#error "HALATION65_REPO_ROOT must be set by CMake"
#endif

constexpr const char* kIosBaseCube = HALATION65_REPO_ROOT "/ios/UI/Resources/LUTs/lumix-standard.cube";
constexpr const char* kIosLookCube = HALATION65_REPO_ROOT "/ios/UI/Resources/LUTs/fuji-classic-chrome.cube";

int gFailures = 0;

void Check(bool ok, const char* msg) {
    if (ok) {
        std::printf("  [PASS] %s\n", msg);
    } else {
        std::printf("  [FAIL] %s\n", msg);
        ++gFailures;
    }
}

std::string ReadFile(const char* path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) {
        return {};
    }
    std::ostringstream ss;
    ss << in.rdbuf();
    return ss.str();
}

bool LoadIosCubePair(ParsedCubeLut& baseLut, ParsedCubeLut& lookLut) {
    const std::string baseText = ReadFile(kIosBaseCube);
    const std::string lookText = ReadFile(kIosLookCube);
    if (baseText.empty() || lookText.empty()) {
        return false;
    }
    return ParseCubeFromBuffer(baseText, "lumix-standard.cube", baseLut) == CubeParseStatus::kOk &&
           ParseCubeFromBuffer(lookText, "fuji-classic-chrome.cube", lookLut) == CubeParseStatus::kOk;
}

BakeStatus BakeIosPair(float baseOpacity, float lookOpacity, const ParsedCubeLut& baseLut,
                       const ParsedCubeLut& lookLut, BakedLut33& out) {
    DualLutRecipeParams recipe{};
    recipe.idt_mode = IdtBaseplateMode::kMaster10BitHlg;
    recipe.odt_mode = OdtOutputMode::kHdrRec2020Hlg;
    recipe.base_opacity = baseOpacity;
    recipe.look_opacity = lookOpacity;
    recipe.base_lut = &baseLut;
    recipe.look_lut = &lookLut;
    return LutBaker33::Bake(recipe, out);
}

DualLutRecipeParams HlgRecipe(float baseOpacity, float lookOpacity, const ParsedCubeLut& baseLut,
                              const ParsedCubeLut& lookLut) {
    DualLutRecipeParams recipe{};
    recipe.idt_mode = IdtBaseplateMode::kMaster10BitHlg;
    recipe.odt_mode = OdtOutputMode::kHdrRec2020Hlg;
    recipe.base_opacity = baseOpacity;
    recipe.look_opacity = lookOpacity;
    recipe.base_lut = &baseLut;
    recipe.look_lut = &lookLut;
    return recipe;
}
}  // namespace

int main() {
    std::printf("=== Halation65 H1 host regression (shared RunH1NeutralHlgRegression) ===\n");
    const H1RegressionResult neutral = RunH1NeutralHlgRegression();
    Check(neutral.ok, "RunH1NeutralHlgRegression ok");
    if (!neutral.ok) {
        for (const std::string& f : neutral.failures) {
            std::printf("    %s\n", f.c_str());
        }
    }

    std::printf("\n=== iOS builtin cube pair (repo paths only) ===\n");
    std::printf("  base: %s\n", kIosBaseCube);
    std::printf("  look: %s\n", kIosLookCube);

    ParsedCubeLut iosBase{};
    ParsedCubeLut iosLook{};
    Check(LoadIosCubePair(iosBase, iosLook), "parse iOS lumix-standard + fuji-classic-chrome cubes");

    Check(IsRecipeCombinationSupported(HlgRecipe(0.0f, 0.0f, iosBase, iosLook)),
        "HLG neutral recipe (strength 0/0) supported");
    Check(!IsRecipeCombinationSupported(HlgRecipe(1.0f, 0.0f, iosBase, iosLook)),
        "HLG rejects active base strength 1.0 (DR-008)");
    Check(!IsRecipeCombinationSupported(HlgRecipe(0.0f, 1.0f, iosBase, iosLook)),
        "HLG rejects active look strength 1.0 (DR-008)");
    Check(!IsRecipeCombinationSupported(HlgRecipe(0.5f, 0.5f, iosBase, iosLook)),
        "HLG strength gate: base=0.5 look=0.5 differs from neutral");

    static BakedLut33 bakedNeutral{};
    const BakeStatus neutralSt = BakeIosPair(0.0f, 0.0f, iosBase, iosLook, bakedNeutral);
    Check(neutralSt == BakeStatus::kOk, "HLG neutral bake with parsed iOS cubes attached");
    Check(sizeof(bakedNeutral.rgba16f) == kExpectedBakedBytes,
        "BakedLut33 payload is 287496 bytes");

    static BakedLut33 bakedRejected{};
    const BakeStatus baseOnSt = BakeIosPair(1.0f, 0.0f, iosBase, iosLook, bakedRejected);
    Check(baseOnSt == BakeStatus::kErrUnsupportedCombination,
        "HLG bake rejects base strength 1.0 with Rec.709 cubes");
    const BakeStatus lookOnSt = BakeIosPair(0.0f, 0.5f, iosBase, iosLook, bakedRejected);
    Check(lookOnSt == BakeStatus::kErrUnsupportedCombination,
        "HLG bake rejects look strength 0.5 with Rec.709 cubes");

    std::printf("\n=== invalid cube input ===\n");
    ParsedCubeLut bad{};
    const CubeParseStatus badParse =
        ParseCubeFromBuffer("NOT_A_CUBE", "garbage.cube", bad);
    Check(badParse != CubeParseStatus::kOk, "reject invalid cube buffer");

    DualLutRecipeParams recipe{};
    recipe.idt_mode = IdtBaseplateMode::kMaster10BitHlg;
    recipe.odt_mode = OdtOutputMode::kHdrRec2020Hlg;
    recipe.base_lut = &bad;
    static BakedLut33 unused{};
    const BakeStatus badBake = LutBaker33::Bake(recipe, unused);
    Check(badBake != BakeStatus::kOk, "reject bake with invalid base LUT");

    std::printf("\n=== summary failures=%d ===\n", gFailures);
    return gFailures == 0 ? 0 : 1;
}