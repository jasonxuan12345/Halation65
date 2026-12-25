#ifndef H65_S9_SIGNAL_FRONTEND_H
#define H65_S9_SIGNAL_FRONTEND_H

#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
#endif

constant int TIER_S_APPLE_LOG_10BIT = 0;
constant int TIER_A_HLG_10BIT = 1;

inline float3 ycbcr_10bit_video_range_to_bt2020_rgb(float yRaw, float cbRaw, float crRaw) {
    const float yMin = 64.0f / 1023.0f;
    const float yScale = 1023.0f / (940.0f - 64.0f);
    const float cMid = 512.0f / 1023.0f;
    const float cScale = 1023.0f / (960.0f - 64.0f);

    const float Y = clamp((yRaw - yMin) * yScale, 0.0f, 1.0f);
    const float Cb = (cbRaw - cMid) * cScale;
    const float Cr = (crRaw - cMid) * cScale;

    const float R = clamp(Y + 1.47460f * Cr, 0.0f, 1.0f);
    const float G = clamp(Y - 0.16455f * Cb - 0.57135f * Cr, 0.0f, 1.0f);
    const float B = clamp(Y + 1.88140f * Cb, 0.0f, 1.0f);
    return float3(R, G, B);
}

inline float apple_log_to_linear_1d(float R) {
    const float R0 = -0.05641088f;
    const float c = 47.28711236f;
    const float beta = 0.00964052f;
    const float gamma = 0.08550479f;
    const float delta = 0.69336945f;
    const float Pt = 0.20886129f;

    if (R >= Pt) {
        return exp2((R - delta) / gamma) - beta;
    }
    if (R >= 0.0f) {
        return sqrt(R / c) + R0;
    }
    return R0;
}

inline float3 decode_tier_s_apple_log(float3 logRGB) {
    return max(float3(
        apple_log_to_linear_1d(logRGB.r),
        apple_log_to_linear_1d(logRGB.g),
        apple_log_to_linear_1d(logRGB.b)), 0.0f);
}

inline float hlg_inverse_oetf_1d(float E_prime) {
    const float a = 0.17883277f;
    const float b = 0.28466892f;
    const float c = 0.55991073f;
    E_prime = max(E_prime, 0.0f);
    if (E_prime <= 0.5f) {
        return (E_prime * E_prime) / 3.0f;
    }
    return (exp((E_prime - c) / a) + b) / 12.0f;
}

inline float3 decode_tier_a_hlg_to_aligned_linear_bt2020(float3 hlgRGB) {
    const float3 E = float3(
        hlg_inverse_oetf_1d(hlgRGB.r),
        hlg_inverse_oetf_1d(hlgRGB.g),
        hlg_inverse_oetf_1d(hlgRGB.b));

    const float invGammaExp = -0.1666667f;
    const float midGrayGain = 1.427546f;

    const float Y_s = max(dot(E, float3(0.2627f, 0.6780f, 0.0593f)), 1e-6f);
    const float invOOTF = pow(max(Y_s, 0.0003f), invGammaExp);
    float3 sceneLinear = E * invOOTF * midGrayGain;

    const float Y_lin = max(dot(sceneLinear, float3(0.2627f, 0.6780f, 0.0593f)), 1e-5f);
    const float hiGate = smoothstep(1.0f, 4.5f, Y_lin);
    return max(mix(sceneLinear, float3(Y_lin), hiGate * 0.28f), 0.0f);
}

inline float s9_soft_black_toe_factor(float currentISO, int activeTier) {
    const float w_iso = smoothstep(200.0f, 800.0f, currentISO);
    const float f_max = (activeTier == TIER_A_HLG_10BIT) ? 0.00015f : 0.00005f;
    return f_max * w_iso;
}

inline float3 apply_s9_soft_black_toe(float3 sceneLinear, float softToeF) {
    if (softToeF <= 1e-7f) {
        return sceneLinear;
    }
    const float Y = max(dot(sceneLinear, float3(0.2627f, 0.6780f, 0.0593f)), 0.0f);
    const float g_toe = Y / (Y + softToeF + 1e-6f);
    return sceneLinear * g_toe;
}

inline float2 unpack_s9_night_optics(float m6Reserved0) {
    const uint packed = as_type<uint>(m6Reserved0);
    const float retainedWarmMired = (float(packed & 0xFFFFu) / 65535.0f) * 150.0f;
    const float softToeF = (float((packed >> 16) & 0xFFFFu) / 65535.0f) * 0.01f;
    return float2(retainedWarmMired, softToeF);
}

inline float3 apply_s9_dual_illuminant_dark_wb(float3 lin2020, float muY, float retainedWarmMired, float isoGate = 0.0f) {
    const float yPix = max(dot(lin2020, float3(0.2627f, 0.6780f, 0.0593f)), 0.0f);
    const float wDesat = 0.55f * clamp(isoGate, 0.0f, 1.0f) * (1.0f - smoothstep(0.0008f, 0.0060f, yPix));
    return mix(lin2020, float3(yPix), wDesat);
}

inline float apply_tier_desharp_luma(float yCenter, float yNeighborAvg, int activeTier,
                                       float desharpStrength) {
    if (activeTier == TIER_S_APPLE_LOG_10BIT) {
        return yCenter;
    }
    if (desharpStrength <= 0.0f) {
        return yCenter;
    }
    const float strength = clamp(desharpStrength, 0.0f, 1.0f);
    const float highFreq = yCenter - yNeighborAvg;
    return clamp(yCenter - highFreq * strength, 0.0f, 1.0f);
}

inline float sample_tier_desharped_luma(texture2d<float, access::sample> lumaTex, float2 uv,
                                        int activeTier, float desharpStrength, sampler s) {
    const float yCenter = lumaTex.sample(s, uv).r;
    if (activeTier == TIER_S_APPLE_LOG_10BIT || desharpStrength <= 0.0f) {
        return yCenter;
    }
    const float2 texSize = float2(lumaTex.get_width(), lumaTex.get_height());
    const float2 pixel = 1.0f / texSize;
    const float yLeft = lumaTex.sample(s, uv + float2(-pixel.x, 0.0f)).r;
    const float yRight = lumaTex.sample(s, uv + float2(pixel.x, 0.0f)).r;
    const float yUp = lumaTex.sample(s, uv + float2(0.0f, -pixel.y)).r;
    const float yDown = lumaTex.sample(s, uv + float2(0.0f, pixel.y)).r;
    const float yNeighborAvg = 0.25f * (yLeft + yRight + yUp + yDown);
    return apply_tier_desharp_luma(yCenter, yNeighborAvg, activeTier, desharpStrength);
}

#endif
