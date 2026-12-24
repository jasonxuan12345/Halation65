#pragma once

#include <cstdint>
#include <string>

struct GradientProbeNativeResult {
    bool ok = false;
    int uniqueSteps = 0;
    int minValue = 0;
    int maxValue = 0;
    std::string detail;
};

GradientProbeNativeResult RunGradientProbe(int width, int height);