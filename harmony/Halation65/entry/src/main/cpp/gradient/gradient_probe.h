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

struct GradientProbeFullResult {
    GradientProbeNativeResult egl8;
    GradientProbeNativeResult p010Pack1024;
};

GradientProbeNativeResult RunGradientProbe(int width, int height);
GradientProbeFullResult RunGradientProbeSuite(int width, int height);