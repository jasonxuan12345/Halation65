#include "color_h1_regression.h"

#include "lut_baker.h"
#include "tetrahedral_ref.h"

#include <chrono>
#include <cmath>
#include <cstdio>

namespace {
using namespace lut_engine::color;

constexpr uint32_t kExpectedXorMix64 = 16368525u;

struct RefProbe {
    float inR;
    float inG;
    float inB;
    float outR;
    float outG;
    float outB;
};

// PC native_color_unit / shared core 冻结的中性 HLG→HLG 烘焙探针（gen_h1_refs）
constexpr RefProbe kRefProbes[] = {
    {0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f},
    {0.5f, 0.5f, 0.5f, 0.5f, 0.5f, 0.5f},
    {1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f},
    {0.37832001f, 0.37832001f, 0.37832001f, 0.37832001f, 0.37832001f, 0.37832001f},
    {0.89310002f, 0.89310002f, 0.89310002f, 0.89310002f, 0.89310002f, 0.89310002f},
};

constexpr float kProbeEps = 2e-5f;

bool Near(float a, float b) {
    return std::fabs(a - b) <= kProbeEps;
}
}  // namespace

DualLutRecipeParams H1NeutralHlgRecipe() {
    DualLutRecipeParams recipe{};
    recipe.idt_mode = IdtBaseplateMode::kMaster10BitHlg;
    recipe.odt_mode = OdtOutputMode::kHdrRec2020Hlg;
    recipe.base_opacity = 0.0f;
    recipe.look_opacity = 0.0f;
    recipe.base_lut = nullptr;
    recipe.look_lut = nullptr;
    return recipe;
}

DualLutRecipeParams H1Rec709DiagnosticRecipe(const ParsedCubeLut* base, const ParsedCubeLut* look,
    float baseOpacity, float lookOpacity) {
    DualLutRecipeParams recipe{};
    recipe.idt_mode = IdtBaseplateMode::kMaster10BitHlg;
    recipe.odt_mode = OdtOutputMode::kSdrRec709Filmic;
    recipe.base_opacity = baseOpacity;
    recipe.look_opacity = lookOpacity;
    recipe.base_lut = base;
    recipe.look_lut = look;
    return recipe;
}

H1BakeMidResult H1BakeMidSample(const DualLutRecipeParams& recipe) {
    H1BakeMidResult out{};
    BakedLut33 baked{};
    const auto t0 = std::chrono::steady_clock::now();
    out.status = LutBaker33::Bake(recipe, baked);
    const auto t1 = std::chrono::steady_clock::now();
    out.bakeMs = std::chrono::duration<double, std::milli>(t1 - t0).count();
    if (out.status == BakeStatus::kOk) {
        out.mid = SampleBakedLut33Tetrahedral(baked, {0.5f, 0.5f, 0.5f});
    }
    return out;
}

H1RegressionResult RunH1NeutralHlgRegression() {
    H1RegressionResult out{};
    const DualLutRecipeParams recipe = H1NeutralHlgRecipe();

    BakedLut33 baked{};
    const auto t0 = std::chrono::steady_clock::now();
    const BakeStatus st = LutBaker33::Bake(recipe, baked);
    const auto t1 = std::chrono::steady_clock::now();
    out.bakeMs = std::chrono::duration<double, std::milli>(t1 - t0).count();

    if (st != BakeStatus::kOk) {
        char buf[64];
        std::snprintf(buf, sizeof(buf), "LutBaker33::Bake status=%u", static_cast<unsigned>(st));
        out.failures.emplace_back(buf);
        return out;
    }

    uint32_t xorMix = 0;
    for (uint32_t i = 0; i < 64; ++i) {
        xorMix ^= static_cast<uint32_t>(baked.rgba16f[i * 4]) << (i % 16);
    }
    out.xorMix64 = xorMix;
    if (xorMix != kExpectedXorMix64) {
        char buf[96];
        std::snprintf(buf, sizeof(buf), "xorMix64 期望 %u 实测 %u", kExpectedXorMix64, xorMix);
        out.failures.emplace_back(buf);
    }

    for (const RefProbe& ref : kRefProbes) {
        const Vec3f sampled = SampleBakedLut33Tetrahedral(baked, {ref.inR, ref.inG, ref.inB});
        if (!Near(sampled.r, ref.outR) || !Near(sampled.g, ref.outG) || !Near(sampled.b, ref.outB)) {
            char buf[160];
            std::snprintf(buf, sizeof(buf),
                "探针(%.4f,%.4f,%.4f) 期望(%.6f,%.6f,%.6f) 实测(%.6f,%.6f,%.6f)", ref.inR, ref.inG, ref.inB,
                ref.outR, ref.outG, ref.outB, sampled.r, sampled.g, sampled.b);
            out.failures.emplace_back(buf);
        }
    }

    out.ok = out.failures.empty();
    return out;
}