#pragma once

#include "lut_baker.h"

#include <cstdint>
#include <string>
#include <vector>

struct H1RegressionResult {
    bool ok = false;
    uint32_t xorMix64 = 0;
    double bakeMs = 0.0;
    std::vector<std::string> failures;
};

struct H1BakeMidResult {
    lut_engine::color::BakeStatus status = lut_engine::color::BakeStatus::kErrInvalidLut;
    double bakeMs = 0.0;
    lut_engine::color::Vec3f mid{};
};

lut_engine::color::DualLutRecipeParams H1NeutralHlgRecipe();
lut_engine::color::DualLutRecipeParams H1Rec709DiagnosticRecipe(const lut_engine::color::ParsedCubeLut* base,
    const lut_engine::color::ParsedCubeLut* look, float baseOpacity, float lookOpacity);

H1BakeMidResult H1BakeMidSample(const lut_engine::color::DualLutRecipeParams& recipe);
H1RegressionResult RunH1NeutralHlgRegression();