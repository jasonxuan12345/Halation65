/**
 * @file test_lumix_standard_highlight_monotonicity.cpp
 * @brief L3: lumix-standard.cube HLG highlight monotonicity via production color engine paths.
 */
#include "color_science.h"
#include "cube_parser.h"
#include "lut_types.h"
#include "s9_panasonic_backend.h"
#include "s9_signal_align.h"

#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

#ifndef LUMIX_STANDARD_CUBE_PATH
#define LUMIX_STANDARD_CUBE_PATH "ios/UI/Resources/LUTs/lumix-standard.cube"
#endif

namespace {

using lut_engine::color::DecodeTierAHlgToAlignedLinearBt2020;
using lut_engine::color::DualLutRecipeParams;
using lut_engine::color::EncodeLinearVGamutToVLog;
using lut_engine::color::Float16ToFloat32;
using lut_engine::color::Float32ToFloat16;
using lut_engine::color::LinearBt2020ToPanasonicVGamut;
using lut_engine::color::OdtOutputMode;
using lut_engine::color::ParsedCubeLut;
using lut_engine::color::ParseCubeFromFile;
using lut_engine::color::SampleCubeLut3DTrilinear;
using lut_engine::color::Vec3f;

constexpr float k_luma_r = 0.2126390059f;
constexpr float k_luma_g = 0.7151686788f;
constexpr float k_luma_b = 0.0721923154f;
constexpr float k_max_rev = 1.0f / 876.0f;
constexpr int k_dim = 33;

int g_failed_checks = 0;

void Check(bool passed, const char* label) {
    std::printf("  [%s] %s\n", passed ? "PASS" : "FAIL", label);
    if (!passed) {
        g_failed_checks++;
    }
}

float Luma709(const Vec3f& c) noexcept {
    return k_luma_r * c.r + k_luma_g * c.g + k_luma_b * c.b;
}

float ChromaMag(const Vec3f& c) noexcept {
    const float y = Luma709(c);
    const float dr = c.r - y;
    const float dg = c.g - y;
    const float db = c.b - y;
    return std::sqrt(dr * dr + dg * dg + db * db);
}

Vec3f FinishSdrSignal(Vec3f color) noexcept {
    color.r = (std::min)((std::max)(color.r, 0.0f), 32.0f);
    color.g = (std::min)((std::max)(color.g, 0.0f), 32.0f);
    color.b = (std::min)((std::max)(color.b, 0.0f), 32.0f);
    const float peak = (std::max)((std::max)(color.r, color.g), color.b);
    constexpr float k_knee = 0.85f;
    constexpr float k_span = 0.15f;
    const float compressed = (std::min)(peak, k_knee) + k_span * std::tanh((std::max)(peak - k_knee, 0.0f) / k_span);
    const float scale = compressed / (std::max)(peak, 1e-4f);
    return Vec3f{
        (std::min)((std::max)(color.r * scale, 0.0f), 1.0f),
        (std::min)((std::max)(color.g * scale, 0.0f), 1.0f),
        (std::min)((std::max)(color.b * scale, 0.0f), 1.0f)};
}

Vec3f QuantizeFp16(Vec3f v) noexcept {
    return Vec3f{
        Float16ToFloat32(Float32ToFloat16(v.r)),
        Float16ToFloat32(Float32ToFloat16(v.g)),
        Float16ToFloat32(Float32ToFloat16(v.b))};
}

std::vector<Vec3f> LoadFp16QuantizedLut(const ParsedCubeLut& lut) {
    std::vector<Vec3f> out;
    out.reserve(lut.grid.size());
    for (const Vec3f& node : lut.grid) {
        out.push_back(QuantizeFp16(node));
    }
    return out;
}

Vec3f PipelineHlgToSdr(const Vec3f& hlg, const Vec3f* lut_data) noexcept {
    const Vec3f scene = DecodeTierAHlgToAlignedLinearBt2020(hlg);
    const Vec3f vgamut = LinearBt2020ToPanasonicVGamut(scene);
    const Vec3f vlog = EncodeLinearVGamutToVLog(vgamut);
    const Vec3f lut_out = SampleCubeLut3DTrilinear(vlog, lut_data, k_dim);
    return FinishSdrSignal(lut_out);
}

float MaxLumaReversal(const std::vector<float>& lumas) noexcept {
    float rev = 0.0f;
    for (size_t i = 1; i < lumas.size(); ++i) {
        rev = (std::max)(rev, lumas[i - 1] - lumas[i]);
    }
    return rev;
}

DualLutRecipeParams MakePureBaseRecipe() noexcept {
    DualLutRecipeParams recipe{};
    recipe.base_opacity = 1.0f;
    recipe.look_opacity = 0.0f;
    recipe.odt_mode = OdtOutputMode::kSdrRec709Filmic;
    recipe.hk_density_strength = 0.0f;
    recipe.highlight_desat_eta = 0.0f;
    recipe.skin_protect_strength = 0.0f;
    return recipe;
}

} // namespace

int main() {
    std::printf("[L3 lumix-standard highlight monotonicity]\n");

    ParsedCubeLut cube{};
    const std::string cube_path = LUMIX_STANDARD_CUBE_PATH;
    Check(ParseCubeFromFile(cube_path, cube) == lut_engine::color::CubeParseStatus::kOk, "ParseCubeFromFile lumix-standard");
    Check(cube.dimension == static_cast<uint32_t>(k_dim), "33^3 lumix-standard dimension");
    const bool lumix_marker = cube.header_and_name_lower.find("lumixphotostyle") != std::string::npos
        || cube.header_and_name_lower.find("v-log") != std::string::npos;
    Check(lumix_marker, "V-Log Lumix marker");

    const std::vector<Vec3f> fp16_lut = LoadFp16QuantizedLut(cube);
    Check(fp16_lut.size() == static_cast<size_t>(k_dim) * k_dim * k_dim, "FP16 grid size");

    const DualLutRecipeParams recipe = MakePureBaseRecipe();
    const Vec3f anchor_scene{0.18f, 0.18f, 0.18f};
    const Vec3f anchor_odt = lut_engine::color::EvaluateLmtAndOdtFromSceneLinear(
        anchor_scene, lut_engine::color::IdtTargetGamut::kLinearVGamut, recipe);
    Check(std::isfinite(anchor_odt.r) && anchor_odt.r >= 0.0f, "EvaluateLmtAndOdtFromSceneLinear anchor finite");

    std::vector<float> gray_lumas;
    gray_lumas.reserve(877u);
    for (int code = 64; code <= 940; ++code) {
        const float y = static_cast<float>(code) / 1023.0f;
        const Vec3f hlg{y, y, y};
        gray_lumas.push_back(Luma709(PipelineHlgToSdr(hlg, fp16_lut.data())));
    }
    Check(MaxLumaReversal(gray_lumas) <= k_max_rev + 1e-6f, "877-step neutral HLG gray monotonicity");

    std::vector<float> dense_lumas;
    dense_lumas.reserve(4001u);
    for (int i = 0; i <= 4000; ++i) {
        const float t = static_cast<float>(i) / 4000.0f;
        const float y = (64.0f + (940.0f - 64.0f) * t) / 1023.0f;
        dense_lumas.push_back(Luma709(PipelineHlgToSdr(Vec3f{y, y, y}, fp16_lut.data())));
    }
    Check(MaxLumaReversal(dense_lumas) <= k_max_rev + 1e-6f, "dense neutral gray monotonicity");

    const float mid_y = Luma709(PipelineHlgToSdr(Vec3f{0.5f, 0.5f, 0.5f}, fp16_lut.data()));
    Check(mid_y >= 0.404f && mid_y <= 0.415f, "18% gray display Y in [0.404, 0.415]");

    std::vector<float> hi_lumas;
    for (int code = static_cast<int>(0.85f * 1023.0f); code <= 940; ++code) {
        const float y = static_cast<float>(code) / 1023.0f;
        hi_lumas.push_back(Luma709(PipelineHlgToSdr(Vec3f{y, y, y}, fp16_lut.data())));
    }
    int flat_run = 0;
    bool highlight_ok = true;
    for (size_t i = 1; i < hi_lumas.size(); ++i) {
        if (hi_lumas[i] <= hi_lumas[i - 1] + 1e-5f) {
            flat_run++;
        } else {
            flat_run = 0;
        }
        if (flat_run >= 8) {
            highlight_ok = false;
            break;
        }
    }
    Check(highlight_ok, "HLG 0.85..1.00 highlight headroom without wide plateau");

    const Vec3f ray_specs[] = {
        {0.90f, 0.92f, 1.00f},
        {1.00f, 0.96f, 0.88f},
        {0.78f, 0.88f, 1.00f},
    };
    for (const Vec3f& base : ray_specs) {
        std::vector<float> ray_lumas;
        std::vector<float> ray_chromas;
        ray_lumas.reserve(4001u);
        ray_chromas.reserve(4001u);
        for (int i = 0; i <= 4000; ++i) {
            const float t = static_cast<float>(i) / 4000.0f;
            const float gain = 0.55f + 0.45f * t;
            const Vec3f hlg{
                (std::min)((std::max)(base.r * gain, 0.0f), 1.0f),
                (std::min)((std::max)(base.g * gain, 0.0f), 1.0f),
                (std::min)((std::max)(base.b * gain, 0.0f), 1.0f)};
            const Vec3f out = PipelineHlgToSdr(hlg, fp16_lut.data());
            ray_lumas.push_back(Luma709(out));
            ray_chromas.push_back(ChromaMag(out));
        }
        Check(MaxLumaReversal(ray_lumas) <= k_max_rev + 2e-4f, "highlight ray monotonicity");
        float peak_chroma = 0.0f;
        const size_t start = static_cast<size_t>(0.6f * ray_chromas.size());
        for (size_t i = start; i < ray_chromas.size(); ++i) {
            peak_chroma = (std::max)(peak_chroma, ray_chromas[i]);
        }
        Check(peak_chroma > 0.002f, "highlight ray retains chroma");
    }

    std::printf("Failed checks: %d\n", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}