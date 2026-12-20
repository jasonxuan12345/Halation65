#ifndef HALATION65_LUT_BRIGHTNESS_GRAIN_H
#define HALATION65_LUT_BRIGHTNESS_GRAIN_H

#include <metal_stdlib>
using namespace metal;

inline float h65_lut_grain_luma_weight(float luma) {
    float t = saturate(luma);
    return 4.0f * t * (1.0f - t);
}

inline uint h65_lut_grain_layer(uint frameSeed) {
    return (frameSeed * 9u) & 15u;
}

inline float2 h65_lut_grain_uv(float2 uvGate, float gateAspect, float2 phaseOffset) {
    float2 virt = float2(3840.0f, 3840.0f / gateAspect);
    return uvGate * virt * (1.0f / 512.0f) + phaseOffset;
}

inline float h65_lut_brightness_grain_delta(
    texture2d_array<half, access::sample> texLutGrain,
    sampler grainSampler,
    float2 uvGate,
    float gateAspect,
    float2 phaseOffset,
    uint frameSeed,
    float grainStrength,
    float luma)
{
    if (grainStrength <= 0.0f) return 0.0f;
    uint layer = h65_lut_grain_layer(frameSeed);
    float2 grainUV = h65_lut_grain_uv(uvGate, gateAspect, phaseOffset);
    float g = texLutGrain.sample(grainSampler, grainUV, layer).r - 0.5f;
    return g * grainStrength * h65_lut_grain_luma_weight(luma);
}

inline float3 h65_lut_brightness_grain_rgb(
    float3 color,
    float2 uvGate,
    float gateAspect,
    float2 phaseOffset,
    uint frameSeed,
    float grainStrength,
    texture2d_array<half, access::sample> texLutGrain,
    sampler grainSampler)
{
    if (grainStrength <= 0.0f) return color;
    float luma = dot(color, float3(0.2126f, 0.7152f, 0.0722f));
    float delta = h65_lut_brightness_grain_delta(
        texLutGrain, grainSampler, uvGate, gateAspect, phaseOffset, frameSeed, grainStrength, luma);
    return clamp(color + delta, 0.0f, 1.0f);
}

#endif