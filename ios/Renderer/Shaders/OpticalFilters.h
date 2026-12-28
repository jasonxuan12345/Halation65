#ifndef HALATION65_OPTICAL_FILTERS_H
#define HALATION65_OPTICAL_FILTERS_H

#include "CommonUniforms.h"

static inline bool optical_filters_active(constant OpticalFilterUniforms& u) {
    return (u.diffusionType != 0u && u.diffusionStrength > 1e-5f) || (u.gndStops > 1e-4f);
}

static inline float optical_gnd_gain(float2 uv, constant OpticalFilterUniforms& u) {
    if (u.gndStops <= 1e-4f) {
        return 1.0f;
    }
    const float t = clamp(fma(uv.x, u.gndAx, fma(uv.y, u.gndAy, u.gndB)) + 0.5f, 0.0f, 1.0f);
    const float w = t * t * t * (t * (t * 6.0f - 15.0f) + 10.0f);
    return exp2(-u.gndStops * w);
}

static inline float3 optical_apply_filters_linear(
    float3 rgbLin, float3 lumaWeights, float mMid, float3 rgbHalo, float3 rgbVeil,
    float2 uv, constant OpticalFilterUniforms& u, thread float& outGndGain)
{
    const float gndGain = optical_gnd_gain(uv, u);
    outGndGain = gndGain;
    float3 rgb = rgbLin * gndGain;

    if (u.diffusionType == 0u || u.diffusionStrength <= 1e-5f) {
        return rgb;
    }

    const float s = u.diffusionStrength;
    const float yLin = max(dot(rgb, lumaWeights), 1e-5f);
    const float R = (yLin - mMid) / (mMid + 0.04f);
    const float edgeGate = 1.0f - u.edgeProtect * smoothstep(0.28f, 0.95f, abs(R));
    const float noiseGate = smoothstep(0.015f, 0.06f, mMid);
    const float ySoft = mix(yLin, mMid, clamp(u.textureSoften * s * edgeGate * noiseGate, 0.0f, 0.65f));
    rgb *= (ySoft / yLin);

    const float yVeil = max(dot(rgbVeil, lumaWeights), 0.0f);
    const float yHalo = max(dot(rgbHalo, lumaWeights), 0.0f);
    if (u.midtoneScatter > 0.0f) {
        const float3 veilTint = mix(float3(yVeil), rgbVeil, u.chromaPreserve);
        const float veilMix = clamp(u.midtoneScatter * s, 0.0f, 0.35f);
        const float darkGate = mix(1.0f, smoothstep(0.008f, 0.055f, yVeil), u.shadowProtect);
        rgb = mix(rgb, veilTint, veilMix * darkGate);
    }

    float3 haloTint = mix(float3(yHalo), rgbHalo, u.chromaPreserve);
    if (u.warmTint > 1e-5f) {
        haloTint *= float3(1.0f + u.warmTint, 1.0f + 0.35f * u.warmTint, 1.0f - 0.55f * u.warmTint);
    }
    const float nearLight = smoothstep(0.01f, 0.12f, yHalo);
    const float darkFloor = mix(1.0f, max(smoothstep(0.008f, 0.055f, yLin), nearLight), u.shadowProtect);
    const float damp = 1.0f / (1.0f + u.highlightDampK * max(ySoft, 0.0f));
    rgb += haloTint * u.highlightGain * s * damp * darkFloor;

    if (!all(isfinite(rgb))) {
        rgb = rgbLin * gndGain;
    }
    return rgb;
}

#endif