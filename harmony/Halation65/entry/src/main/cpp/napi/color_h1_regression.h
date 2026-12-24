#pragma once

#include <cstdint>
#include <string>
#include <vector>

struct H1RegressionResult {
    bool ok = false;
    uint32_t xorMix64 = 0;
    double bakeMs = 0.0;
    std::vector<std::string> failures;
};

H1RegressionResult RunH1NeutralHlgRegression();