#ifndef HALATION65_LENS_OPTICS_H
#define HALATION65_LENS_OPTICS_H

#include "CommonUniforms.h"

struct LensRadialFrame {
    float2 d;
    float r;
    float2 e_r;
    float2 e_t;
};

static inline bool lens_optics_active(constant LensOpticsUniforms& u) {
    return u.lensType != 0u && u.strength > 1e-5f;
}

static inline LensRadialFrame lens_radial_frame(float2 uv, float aspect) {
    LensRadialFrame frame;
    frame.d = (uv - 0.5f) * float2(aspect, 1.0f);
    frame.r = length(frame.d);
    frame.e_r = frame.d / (frame.r + 1e-5f);
    frame.e_t = float2(-frame.e_r.y, frame.e_r.x);
    return frame;
}

static inline float2 lens_ca_uv_offset(float2 e_r, float r, constant LensOpticsUniforms& u) {
    const float mag = u.lateralCA * u.strength * r * r * r;
    return mag * float2(e_r.x / max(u.aspect, 1e-3f), e_r.y);
}

static inline float2 lens_swirl_uv_step(float2 e_t, float r, constant LensOpticsUniforms& u) {
    const float r_eff = smoothstep(0.22f, 0.95f, r);
    const float mag = u.swirlStrength * u.strength * r_eff * r_eff;
    return mag * float2(e_t.x / max(u.aspect, 1e-3f), e_t.y);
}

static inline float3 lens_compose_swirl(thread float3 taps[5], float3 lumaWeights, constant LensOpticsUniforms& u) {
    const float b[5] = {0.12f, 0.22f, 0.32f, 0.22f, 0.12f};
    float3 acc = float3(0.0f);
    float wSum = 0.0f;
    for (int i = 0; i < 5; ++i) {
        const float yk = max(dot(taps[i], lumaWeights), 0.0f);
        const float w = b[i] * (1.0f + u.swirlHighlightBoost * max(yk - 0.45f, 0.0f));
        acc += taps[i] * w;
        wSum += w;
    }
    return acc / max(wSum, 1e-5f);
}

static inline float3 lens_apply_optics_linear(
    float3 rgbLin, float3 lumaWeights, float mMid, float3 rgbHalo, float3 rgbVeil, float3 rgbStreak,
    float2 uv, constant LensOpticsUniforms& u)
{
    if (!lens_optics_active(u)) {
        return rgbLin;
    }

    const float s = u.strength;
    float3 rgb = rgbLin;
    const float yLin = max(dot(rgb, lumaWeights), 1e-5f);

    const float delta = yLin - mMid;
    const float limited = delta / (1.0f + 1.8f * abs(delta));
    const float noiseGate = smoothstep(0.015f, 0.06f, mMid);
    const float highlightRolloff = 1.0f - smoothstep(0.72f, 1.15f, yLin);
    const float yMicro = yLin + u.microContrastGain * s * limited * noiseGate * highlightRolloff;
    rgb *= max(yMicro, 0.0f) / yLin;

    const float yAfter = max(dot(rgb, lumaWeights), 1e-5f);
    const float yHalo = max(dot(rgbHalo, lumaWeights), 0.0f);
    const float steep = smoothstep(u.sphericalGlowKnee, u.sphericalGlowKnee + 0.65f, yHalo);
    const float darkProtect = smoothstep(0.008f, 0.055f, yAfter);
    const float damp = 1.0f / (1.0f + 1.4f * max(yAfter, 0.0f));
    rgb += rgbHalo * u.sphericalGlowGain * s * steep * darkProtect * damp;

    rgb += rgbVeil * u.veilGlareGain * s;

    const float3 tint = float3(u.opticalTintR, u.opticalTintG, u.opticalTintB);
    rgb += rgbStreak * tint * u.streakGain * s / (1.0f + 0.35f * yAfter);

    const LensRadialFrame frame = lens_radial_frame(uv, u.aspect);
    const float vig = 1.0f / pow(1.0f + u.vignetteK * s * frame.r * frame.r, u.vignettePower);
    rgb *= vig;

    if (!all(isfinite(rgb))) {
        rgb = rgbLin;
    }
    return rgb;
}

#endif
