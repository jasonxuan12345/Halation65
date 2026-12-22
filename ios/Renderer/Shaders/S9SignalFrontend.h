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
    const float w_ootf = smoothstep(0.0f, 0.015f, Y_s);
    const float alpha = invGammaExp * w_ootf;
    const float invOOTF = pow(Y_s, alpha);
    float3 sceneLinear = E * invOOTF * midGrayGain;

    const float Y_lin = max(dot(sceneLinear, float3(0.2627f, 0.6780f, 0.0593f)), 1e-5f);
    const float hiGate = smoothstep(1.0f, 4.5f, Y_lin);
    return max(mix(sceneLinear, float3(Y_lin), hiGate * 0.28f), 0.0f);
}

inline float s9_soft_black_toe_factor(float currentISO, int activeTier) {
    const float w_iso = smoothstep(200.0f, 800.0f, currentISO);
    const float f_max = (activeTier == TIER_A_HLG_10BIT) ? 0.0025f : 0.0008f;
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
    const float eStop = smoothstep(0.008f, 0.040f, abs(yPix - muY));
    const float iGuided = mix(max(muY, yPix), yPix, eStop);
    const float wDark = 1.0f - smoothstep(0.003f, 0.022f, iGuided);

    float3 cWb = lin2020;
    if (retainedWarmMired > 0.5f && wDark > 1e-4f) {
        const float tWarm = 1e6f / (153.75f + retainedWarmMired);
        const float t = max(tWarm, 1.0f);
        const float t2 = t * t;
        const float u0 = (0.860117757f + 1.54118254e-4f * t + 1.28641212e-7f * t2)
                       / (1.0f + 8.42420235e-4f * t + 7.08145163e-7f * t2);
        const float v0 = (0.317398726f + 4.22806245e-5f * t + 4.20481691e-8f * t2)
                       / (1.0f - 2.89741816e-5f * t + 1.61456053e-7f * t2);
        const float denom = 2.0f * u0 - 8.0f * v0 + 4.0f;
        const float xWarm = 3.0f * u0 / denom;
        const float yWarm = 2.0f * v0 / denom;
        const float xTgt = xWarm / yWarm;
        const float yTgt = 1.0f;
        const float zTgt = (1.0f - xWarm - yWarm) / yWarm;

        const float lWarm = 0.401288f * xTgt + 0.650173f * yTgt - 0.051461f * zTgt;
        const float mWarm = -0.250268f * xTgt + 1.204414f * yTgt + 0.045854f * zTgt;
        const float sWarm = -0.002079f * xTgt + 0.048952f * yTgt + 0.953127f * zTgt;

        constant float l65 = 0.97553556f;
        constant float m65 = 1.01648295f;
        constant float s65 = 1.08498635f;

        const float3 coneGain = float3(l65 / lWarm, m65 / mWarm, s65 / sWarm);

        const float3 lms = float3(
            dot(float3(0.42640421f, 0.49740442f, 0.05172693f), lin2020),
            dot(float3(0.15698960f, 0.78168463f, 0.07780872f), lin2020),
            dot(float3(0.01153546f, 0.05964554f, 1.01380534f), lin2020)
        );

        const float3 lmsAdapt = lms * coneGain;

        const float3 cAdapt = float3(
            dot(float3(3.06270283f, -1.94835656f, -0.00673215f), lmsAdapt),
            dot(float3(-0.61523191f, 1.67820770f, -0.09741036f), lmsAdapt),
            dot(float3(0.00134754f, -0.07656540f, 0.99219023f), lmsAdapt)
        );

        const float3 lmsWAdapt = float3(l65, m65, s65) * coneGain;
        const float3 wRgb = float3(
            dot(float3(3.06270283f, -1.94835656f, -0.00673215f), lmsWAdapt),
            dot(float3(-0.61523191f, 1.67820770f, -0.09741036f), lmsWAdapt),
            dot(float3(0.00134754f, -0.07656540f, 0.99219023f), lmsWAdapt)
        );
        const float yOut = dot(float3(0.2627f, 0.6780f, 0.0593f), wRgb);
        const float normScale = (yOut > 1e-6f) ? (1.0f / yOut) : 1.0f;

        const float3 cNeutral = cAdapt * normScale;
        cWb = mix(lin2020, cNeutral, wDark);
    }

    const float wDesat = 0.55f * clamp(isoGate, 0.0f, 1.0f) * (1.0f - smoothstep(0.0008f, 0.0060f, yPix));
    return mix(cWb, float3(yPix), wDesat);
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
