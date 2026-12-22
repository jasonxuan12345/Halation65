#ifndef H65_S9_MICRO_CONTRAST_AND_CHROMA_CLEAN_H
#define H65_S9_MICRO_CONTRAST_AND_CHROMA_CLEAN_H

#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
#endif

constant float3 kBt2020LumaMicro = float3(0.2627f, 0.6780f, 0.0593f);

constant float kS9ChromaBilateralSigmaSpatial = 1.5f;
constant float kS9ChromaBilateralSigmaLumaRel = 0.20f;
constant float kS9ChromaBilateralSigmaChromaRel = 0.14f;

inline float3 rgb_to_ycocg(float3 rgb) {
    return float3(
        0.25f * rgb.r + 0.50f * rgb.g + 0.25f * rgb.b,
        rgb.r - rgb.b,
        rgb.g - 0.5f * (rgb.r + rgb.b));
}

inline float3 ycocg_to_linear_rgb(float y_orig, float co, float cg) {
    const float tmp = y_orig - 0.5f * cg;
    const float g = cg + tmp;
    const float b = tmp - 0.5f * co;
    const float r = b + co;
    return max(float3(r, g, b), 0.0f);
}

inline float2 filter_ycocg_chroma_bilateral(
    texture2d<half, access::read> linearTex,
    uint2 gid,
    uint width,
    uint height,
    float sigma_spatial,
    float sigma_luma_rel,
    float sigma_chroma_rel) {
    const float3 centerRgb = float3(linearTex.read(gid).rgb);
    const float y0 = dot(centerRgb, kBt2020LumaMicro);
    const float yDenom = max(y0, 0.02f);

    const float3 centerYCoCg = rgb_to_ycocg(centerRgb);
    const float co0 = centerYCoCg.y;
    const float cg0 = centerYCoCg.z;

    const float invSigmaSpatialSq = 1.0f / (sigma_spatial * sigma_spatial);
    const float invSigmaLumaSq = 1.0f / (sigma_luma_rel * sigma_luma_rel);
    const float invSigmaChromaSq = 1.0f / (sigma_chroma_rel * sigma_chroma_rel);

    float sumW = 0.0f;
    float2 sumCoCg = float2(0.0f);

    for (int dy = -2; dy <= 2; ++dy) {
        for (int dx = -2; dx <= 2; ++dx) {
            const int sx = clamp(int(gid.x) + dx, 0, int(width) - 1);
            const int sy = clamp(int(gid.y) + dy, 0, int(height) - 1);
            const float3 sampleRgb = float3(linearTex.read(uint2(uint(sx), uint(sy))).rgb);

            const float spatialW =
                exp(-0.5f * (float(dx * dx + dy * dy)) * invSigmaSpatialSq);

            const float yn = dot(sampleRgb, kBt2020LumaMicro);
            const float normLuma = (yn - y0) / yDenom;
            const float lumaW = exp(-0.5f * normLuma * normLuma * invSigmaLumaSq);

            const float3 yc = rgb_to_ycocg(sampleRgb);
            const float dCo = yc.y - co0;
            const float dCg = yc.z - cg0;
            const float normChroma = length(float2(dCo, dCg)) / yDenom;
            const float chromaW = exp(-0.5f * normChroma * normChroma * invSigmaChromaSq);

            const float w = spatialW * lumaW * chromaW;
            sumCoCg += float2(yc.y, yc.z) * w;
            sumW += w;
        }
    }

    return sumCoCg / sumW;
}

inline float3 apply_camera_optics_micro_contrast_and_chroma_clean(
    float3 centerLinear2020,
    float fineNeighborhoodY,
    float mediumNeighborhoodY,
    float2 filteredCoCg,
    float microContrastAmount = 0.22f,
    float isoGate = 0.0f) {
    const float Y = max(dot(centerLinear2020, kBt2020LumaMicro), 1e-5f);

    const float logY = log2(Y + 1e-4f);
    const float logFine = log2(max(fineNeighborhoodY, 1e-5f) + 1e-4f);
    const float logMedium = log2(max(mediumNeighborhoodY, 1e-5f) + 1e-4f);

    const float detailHigh = logY - logFine;
    const float detailMid = logFine - logMedium;

    const float w_mc = mix(1.0f, smoothstep(0.004f, 0.024f, Y), clamp(isoGate, 0.0f, 1.0f));
    const float boostedMid = microContrastAmount * w_mc * tanh(detailMid * 2.5f);
    const float newLogY = logMedium + detailMid + boostedMid + 0.80f * detailHigh;
    const float newY = max(exp2(newLogY) - 1e-4f, 0.0f);

    const float Y_orig = 0.25f * centerLinear2020.r + 0.50f * centerLinear2020.g
        + 0.25f * centerLinear2020.b;
    const float3 cleanRGB = ycocg_to_linear_rgb(Y_orig, filteredCoCg.x, filteredCoCg.y);

    const float cleanY = max(dot(cleanRGB, kBt2020LumaMicro), 1e-5f);
    return cleanRGB * (newY / cleanY);
}

#endif // H65_S9_MICRO_CONTRAST_AND_CHROMA_CLEAN_H