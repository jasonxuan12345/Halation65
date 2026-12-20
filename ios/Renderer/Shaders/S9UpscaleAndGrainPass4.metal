#include <metal_stdlib>
#include "LutBrightnessGrain.h"
using namespace metal;

inline float lanczos2_weight(float x) {
    if (abs(x) < 1e-5f) return 1.0f;
    if (abs(x) >= 2.0f) return 0.0f;
    float pi_x = M_PI_F * x;
    return (2.0f * sin(pi_x) * sin(pi_x * 0.5f)) / (pi_x * pi_x);
}

inline float3 apply_native_highres_film_grain(float3 color, uint2 gid, float grainStrength, uint frameSeed) {
    if (grainStrength <= 0.001f) return color;
    uint h = (gid.x * 1664525u + gid.y * 1013904223u + frameSeed * 374761393u);
    h = (h ^ (h >> 13u)) * 1274126177u;
    float randNorm = float(h & 0x00FFFFFFu) / float(0x00FFFFFFu) - 0.5f;

    float luma = dot(color, float3(0.2126f, 0.7152f, 0.0722f));
    float lumaWeight = clamp(4.0f * luma * (1.0f - luma) + 0.15f, 0.0f, 1.0f);
    return clamp(color + randNorm * grainStrength * lumaWeight, 0.0f, 1.0f);
}

kernel void pass_final_isotropic_upscale_and_grain(
    texture2d<half, access::sample> gradedCroppedTex [[texture(0)]],
    texture2d<float, access::write> dstFinalTex [[texture(1)]],
    texture2d_array<half, access::sample> texLutGrain [[texture(2)]],
    constant float &grainStrength [[buffer(0)]],
    constant uint &frameSeed [[buffer(1)]],
    constant float2 &grainPhaseOffset [[buffer(2)]],
    constant uint &useLutBrightnessGrain [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint dstW = dstFinalTex.get_width();
    uint dstH = dstFinalTex.get_height();
    if (gid.x >= dstW || gid.y >= dstH) return;

    uint srcW = gradedCroppedTex.get_width();
    uint srcH = gradedCroppedTex.get_height();
    constexpr sampler grainRepeatLinear(coord::normalized, address::repeat, filter::linear);
    float gateAspect = float(dstW) / float(dstH);
    float2 uvGate = (float2(gid) + 0.5f) / float2(dstW, dstH);

    if (srcW == dstW && srcH == dstH) {
        constexpr sampler sNearest(coord::pixel, address::clamp_to_edge, filter::nearest);
        float3 c = float3(gradedCroppedTex.sample(sNearest, float2(gid) + 0.5f).rgb);
        float3 outC = useLutBrightnessGrain != 0u
            ? h65_lut_brightness_grain_rgb(
                  c, uvGate, gateAspect, grainPhaseOffset, frameSeed, grainStrength, texLutGrain, grainRepeatLinear)
            : apply_native_highres_film_grain(c, gid, grainStrength, frameSeed);
        dstFinalTex.write(float4(outC, 1.0f), gid);
        return;
    }

    float2 uv = (float2(gid) + 0.5f) / float2(dstW, dstH);
    float2 srcPos = uv * float2(srcW, srcH) - 0.5f;
    float2 baseIdx = floor(srcPos);
    float2 frac = srcPos - baseIdx;

    constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::nearest);
    float3 sumColor = float3(0.0f);
    float sumW = 0.0f;
    float3 minC = float3(1e5f);
    float3 maxC = float3(-1e5f);

    for (int dy = -1; dy <= 2; ++dy) {
        float wy = lanczos2_weight(float(dy) - frac.y);
        for (int dx = -1; dx <= 2; ++dx) {
            float w = lanczos2_weight(float(dx) - frac.x) * wy;
            float3 c = float3(gradedCroppedTex.sample(s, baseIdx + float2(dx, dy) + 0.5f).rgb);
            if (dx >= 0 && dx <= 1 && dy >= 0 && dy <= 1) {
                minC = min(minC, c);
                maxC = max(maxC, c);
            }
            sumColor += c * w;
            sumW += w;
        }
    }

    float3 upscaled = clamp(sumColor / max(sumW, 1e-5f), minC, maxC);
    float3 finalOut = useLutBrightnessGrain != 0u
        ? h65_lut_brightness_grain_rgb(
              upscaled, uvGate, gateAspect, grainPhaseOffset, frameSeed, grainStrength,
              texLutGrain, grainRepeatLinear)
        : apply_native_highres_film_grain(upscaled, gid, grainStrength, frameSeed);
    dstFinalTex.write(float4(finalOut, 1.0f), gid);
}