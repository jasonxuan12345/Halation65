#include "color_h1_regression.h"
#include "h1_builtin_reference.h"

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

DualLutRecipeParams HlgRecipeWithIos(float baseOpacity, float lookOpacity, const ParsedCubeLut& baseLut,
                                   const ParsedCubeLut& lookLut) {
    DualLutRecipeParams recipe = H1NeutralHlgRecipe();
    recipe.base_opacity = baseOpacity;
    recipe.look_opacity = lookOpacity;
    recipe.base_lut = &baseLut;
    recipe.look_lut = &lookLut;
    return recipe;
}

bool MidDiffers(const Vec3f& a, const Vec3f& b) {
    constexpr float kEps = 1e-5f;
    return std::fabs(a.r - b.r) > kEps || std::fabs(a.g - b.g) > kEps || std::fabs(a.b - b.b) > kEps;
}

void VerifyRec709Strengths(const ParsedCubeLut& baseLut, const ParsedCubeLut& lookLut, const char* label) {
    char msg[160];
    const H1BakeMidResult baseFull =
        H1BakeMidSample(H1Rec709DiagnosticRecipe(&baseLut, &lookLut, 1.0f, 0.0f));
    std::snprintf(msg, sizeof(msg), "%s Rec709 bake base=1 look=0", label);
    Check(baseFull.status == BakeStatus::kOk, msg);

    const H1BakeMidResult baseHalf =
        H1BakeMidSample(H1Rec709DiagnosticRecipe(&baseLut, &lookLut, 0.5f, 0.0f));
    std::snprintf(msg, sizeof(msg), "%s Rec709 bake base=0.5 look=0", label);
    Check(baseHalf.status == BakeStatus::kOk, msg);
    std::snprintf(msg, sizeof(msg), "%s base strength 1.0 vs 0.5 changes mid sample", label);
    Check(MidDiffers(baseFull.mid, baseHalf.mid), msg);

    const H1BakeMidResult lookFull =
        H1BakeMidSample(H1Rec709DiagnosticRecipe(&baseLut, &lookLut, 0.0f, 1.0f));
    std::snprintf(msg, sizeof(msg), "%s Rec709 bake base=0 look=1", label);
    Check(lookFull.status == BakeStatus::kOk, msg);

    const H1BakeMidResult lookHalf =
        H1BakeMidSample(H1Rec709DiagnosticRecipe(&baseLut, &lookLut, 0.0f, 0.5f));
    std::snprintf(msg, sizeof(msg), "%s Rec709 bake base=0 look=0.5", label);
    Check(lookHalf.status == BakeStatus::kOk, msg);
    std::snprintf(msg, sizeof(msg), "%s look strength 1.0 vs 0.5 changes mid sample", label);
    Check(MidDiffers(lookFull.mid, lookHalf.mid), msg);

    const H1BakeMidResult dualOn =
        H1BakeMidSample(H1Rec709DiagnosticRecipe(&baseLut, &lookLut, 1.0f, 1.0f));
    std::snprintf(msg, sizeof(msg), "%s Rec709 dual LUT both nonzero", label);
    Check(dualOn.status == BakeStatus::kOk, msg);
    std::snprintf(msg, sizeof(msg), "%s dual nonzero differs from single-LUT bakes", label);
    Check(MidDiffers(dualOn.mid, baseFull.mid) && MidDiffers(dualOn.mid, lookFull.mid), msg);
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

    std::printf("\n=== iOS fixture cubes (DR-008 HLG gate) ===\n");
    std::printf("  base: %s\n", kIosBaseCube);
    std::printf("  look: %s\n", kIosLookCube);

    ParsedCubeLut iosBase{};
    ParsedCubeLut iosLook{};
    Check(LoadIosCubePair(iosBase, iosLook), "parse iOS lumix-standard + fuji-classic-chrome cubes");

    Check(IsRecipeCombinationSupported(HlgRecipeWithIos(0.0f, 0.0f, iosBase, iosLook)),
        "HLG neutral recipe (strength 0/0) supported");
    Check(!IsRecipeCombinationSupported(HlgRecipeWithIos(1.0f, 0.0f, iosBase, iosLook)),
        "HLG rejects active base strength 1.0 (DR-008)");
    Check(!IsRecipeCombinationSupported(HlgRecipeWithIos(0.0f, 1.0f, iosBase, iosLook)),
        "HLG rejects active look strength 1.0 (DR-008)");
    Check(!IsRecipeCombinationSupported(HlgRecipeWithIos(0.5f, 0.5f, iosBase, iosLook)),
        "HLG strength gate: base=0.5 look=0.5 differs from neutral");

    static BakedLut33 bakedNeutral{};
    const BakeStatus neutralSt =
        LutBaker33::Bake(HlgRecipeWithIos(0.0f, 0.0f, iosBase, iosLook), bakedNeutral);
    Check(neutralSt == BakeStatus::kOk, "HLG neutral bake with parsed iOS cubes attached (opacity 0)");
    Check(sizeof(bakedNeutral.rgba16f) == kExpectedBakedBytes,
        "BakedLut33 payload is 287496 bytes");

    static BakedLut33 bakedRejected{};
    const BakeStatus baseOnSt = LutBaker33::Bake(HlgRecipeWithIos(1.0f, 0.0f, iosBase, iosLook), bakedRejected);
    Check(baseOnSt == BakeStatus::kErrUnsupportedCombination,
        "HLG bake rejects base strength 1.0 with Rec.709 cubes");
    const BakeStatus lookOnSt = LutBaker33::Bake(HlgRecipeWithIos(0.0f, 0.5f, iosBase, iosLook), bakedRejected);
    Check(lookOnSt == BakeStatus::kErrUnsupportedCombination,
        "HLG bake rejects look strength 0.5 with Rec.709 cubes");

    std::printf("\n=== Rec709-domain RGBA16F dual LUT diagnostic (iOS fixtures) ===\n");
    VerifyRec709Strengths(iosBase, iosLook, "iOS");

    std::printf("\n=== Rec709 diagnostic builtin reference (no .cube files) ===\n");
    ParsedCubeLut builtinBase{};
    ParsedCubeLut builtinLook{};
    h1_builtin::FillReferenceBase(builtinBase);
    h1_builtin::FillReferenceLook(builtinLook);
    VerifyRec709Strengths(builtinBase, builtinLook, "builtin");

    std::printf("\n=== invalid cube input ===\n");
    ParsedCubeLut bad{};
    const CubeParseStatus badParse =
        ParseCubeFromBuffer("NOT_A_CUBE", "garbage.cube", bad);
    Check(badParse != CubeParseStatus::kOk, "reject invalid cube buffer");

    DualLutRecipeParams recipe = H1NeutralHlgRecipe();
    recipe.base_lut = &bad;
    static BakedLut33 unused{};
    const BakeStatus badBake = LutBaker33::Bake(recipe, unused);
    Check(badBake != BakeStatus::kOk, "reject bake with invalid base LUT");

    std::printf("\n=== summary failures=%d ===\n", gFailures);
    return gFailures == 0 ? 0 : 1;
}