#ifndef H65_S9_BURST_MERGE_PASS12_H
#define H65_S9_BURST_MERGE_PASS12_H

#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
#endif

#include "S9CropAndHomography.h"
#include "S9SignalFrontend.h"
#include "S9StillBurstUniforms.h"

#ifdef __METAL_VERSION__

inline float2 upsample_chroma_guided_by_luma(
    texture2d<float, access::sample> lumaTex,
    texture2d<float, access::sample> chromaTex,
    float2 srcUV,
    float2 texelSizeChroma
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    const float centerY = lumaTex.sample(s, srcUV).r;

    float2 sumChroma = float2(0.0f);
    float sumWeight = 0.0f;
    const float sigmaY = 0.04f;

    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            const float2 offsetUV = srcUV + float2(dx, dy) * texelSizeChroma;
            const float2 sampleCbCr = chromaTex.sample(s, offsetUV).rg;
            const float neighborY = lumaTex.sample(s, offsetUV).r;

            const float spatialW = (dx == 0 && dy == 0) ? 1.0f : 0.6f;
            const float diffY = neighborY - centerY;
            const float rangeW = exp(-(diffY * diffY) / (2.0f * sigmaY * sigmaY));

            const float w = spatialW * rangeW;
            sumChroma += sampleCbCr * w;
            sumWeight += w;
        }
    }
    return sumChroma / max(sumWeight, 1e-5f);
}

inline float burst_frame_linear_luma_at(
    texture2d<float, access::sample> lumaTex,
    texture2d<float, access::sample> chromaTex,
    float2 uv,
    float2 texelSizeChroma,
    int activeTier,
    float desharpStrength,
    sampler s
) {
    const float yRaw = sample_tier_desharped_luma(lumaTex, uv, activeTier, desharpStrength, s);
    const float2 cbcrRaw = upsample_chroma_guided_by_luma(lumaTex, chromaTex, uv, texelSizeChroma);
    const float3 encodedRgb = ycbcr_10bit_video_range_to_bt2020_rgb(yRaw, cbcrRaw.x, cbcrRaw.y);
    float3 linearBt2020;
    if (activeTier == TIER_S_APPLE_LOG_10BIT) {
        linearBt2020 = decode_tier_s_apple_log(encodedRgb);
    } else {
        linearBt2020 = decode_tier_a_hlg_to_aligned_linear_bt2020(encodedRgb);
    }
    return max(dot(linearBt2020, float3(0.2627f, 0.6780f, 0.0593f)), 0.0f);
}

typedef struct {
    float3 C;
    float L;
} S9BurstFrameDecode;

inline S9BurstFrameDecode decode_burst_frame_sample_and_luma3x3(
    texture2d<float, access::sample> lumaTex,
    texture2d<float, access::sample> chromaTex,
    float2 srcUV,
    float2 texelSizeChroma,
    float2 texelSizeLuma,
    int activeTier,
    float desharpStrength,
    sampler s
) {
    const float yRaw = sample_tier_desharped_luma(lumaTex, srcUV, activeTier, desharpStrength, s);
    const float2 cbcrRaw = upsample_chroma_guided_by_luma(lumaTex, chromaTex, srcUV, texelSizeChroma);
    const float3 encodedRgb = ycbcr_10bit_video_range_to_bt2020_rgb(yRaw, cbcrRaw.x, cbcrRaw.y);
    float3 linearBt2020;
    if (activeTier == TIER_S_APPLE_LOG_10BIT) {
        linearBt2020 = decode_tier_s_apple_log(encodedRgb);
    } else {
        linearBt2020 = decode_tier_a_hlg_to_aligned_linear_bt2020(encodedRgb);
    }

    float lumaSum = 0.0f;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            const float2 nUV = srcUV + float2(dx, dy) * texelSizeLuma;
            lumaSum += burst_frame_linear_luma_at(
                lumaTex, chromaTex, nUV, texelSizeChroma, activeTier, desharpStrength, s);
        }
    }
    S9BurstFrameDecode out;
    out.C = linearBt2020;
    out.L = lumaSum / 9.0f;
    return out;
}

inline float sample_luma_encoded(
    texture2d<float, access::sample> lumaTex,
    float2 uv,
    sampler s
) {
    return lumaTex.sample(s, uv).r;
}

inline float2 refine_src_uv_coarse_fine_block(
    texture2d<float, access::sample> refLuma,
    texture2d<float, access::sample> srcLuma,
    float2 refUV,
    float2 priorSrcUV,
    float2 texelSize,
    sampler s
) {
    const float refY = sample_luma_encoded(refLuma, refUV, s);
    float bestCost = 1e9f;
    float secondBestCost = 1e9f;
    float2 bestUV = priorSrcUV;

    float refGrad = 0.0f;
    for (int gy = -1; gy <= 1; ++gy) {
        for (int gx = -1; gx <= 1; ++gx) {
            if (gx == 0 && gy == 0) {
                continue;
            }
            const float yN = sample_luma_encoded(refLuma, refUV + float2(gx, gy) * texelSize, s);
            refGrad = max(refGrad, abs(yN - refY));
        }
    }
    const float flatRef = refGrad < 0.002f;

    const int coarseRadius = 2;
    const float coarseStep = 2.0f;
    for (int cy = -coarseRadius; cy <= coarseRadius; ++cy) {
        for (int cx = -coarseRadius; cx <= coarseRadius; ++cx) {
            const float2 uv = priorSrcUV + float2(cx, cy) * texelSize * coarseStep;
            const float y = sample_luma_encoded(srcLuma, uv, s);
            const float cost = (y - refY) * (y - refY);
            if (cost < bestCost) {
                secondBestCost = bestCost;
                bestCost = cost;
                bestUV = uv;
            } else if (cost < secondBestCost) {
                secondBestCost = cost;
            }
        }
    }

    const int fineRadius = 1;
    const float2 center = bestUV;
    for (int fy = -fineRadius; fy <= fineRadius; ++fy) {
        for (int fx = -fineRadius; fx <= fineRadius; ++fx) {
            const float2 uv = center + float2(fx, fy) * texelSize;
            const float y = sample_luma_encoded(srcLuma, uv, s);
            const float cost = (y - refY) * (y - refY);
            if (cost < bestCost) {
                secondBestCost = bestCost;
                bestCost = cost;
                bestUV = uv;
            } else if (cost < secondBestCost) {
                secondBestCost = cost;
            }
        }
    }

    const float ambiguity = secondBestCost / max(bestCost, 1e-8f);
    const bool confident = !flatRef && bestCost < 0.0004f && ambiguity > 1.12f;
    if (!confident) {
        return priorSrcUV;
    }
    return bestUV;
}

inline float burst_frame_fusion_confidence(
    S9BurstFrameDecode ref,
    S9BurstFrameDecode src,
    float2 srcUV,
    float currentISO,
    float motionUVLen,
    float2 texelSizeLuma
) {
    const float isoScale = clamp(currentISO / 400.0f, 0.5f, 8.0f);
    const float noiseVar = (0.0004f * max(ref.L, 0.01f) + 0.00005f) * isoScale;
    const float dL = src.L - ref.L;
    const float lumaW = exp(-(dL * dL) / (2.5f * noiseVar));

    const float2 dc = (src.C.xy - ref.C.xy);
    const float chromaDrift = dot(dc, dc);
    const float chromaW = exp(-chromaDrift / max(0.002f * isoScale, 1e-5f));

    const float border = 0.002f;
    const float inBounds =
        (srcUV.x > border && srcUV.x < (1.0f - border) && srcUV.y > border && srcUV.y < (1.0f - border))
            ? 1.0f
            : 0.0f;

    const float texelLen = max(length(texelSizeLuma), 1e-5f);
    const float motionW = exp(-motionUVLen * motionUVLen / (texelLen * texelLen * 36.0f));
    return lumaW * chromaW * inBounds * motionW;
}

inline float3 merge_burst_frames_motion_rejected(
    float3 C0, float3 C1, float3 C2, float3 C3,
    float L0, float L1, float L2, float L3,
    float currentISO,
    uint validFrameCount
) {
    if (validFrameCount <= 1u) {
        return C0;
    }

    const float isoScale = clamp(currentISO / 400.0f, 0.5f, 8.0f);
    const float noiseVar = (0.0004f * max(L0, 0.01f) + 0.00005f) * isoScale;

    float wSum = 1.0f;
    float3 acc = C0;

    if (validFrameCount >= 2u) {
        const float d1 = L1 - L0;
        const float w1 = exp(-(d1 * d1) / (2.5f * noiseVar));
        acc += w1 * C1;
        wSum += w1;
    }
    if (validFrameCount >= 3u) {
        const float d2 = L2 - L0;
        const float w2 = exp(-(d2 * d2) / (2.5f * noiseVar));
        acc += w2 * C2;
        wSum += w2;
    }
    if (validFrameCount >= 4u) {
        const float d3 = L3 - L0;
        const float w3 = exp(-(d3 * d3) / (2.5f * noiseVar));
        acc += w3 * C3;
        wSum += w3;
    }

    return acc / max(wSum, 1e-5f);
}

inline float3 merge_burst_frames_adaptive(
    S9BurstFrameDecode f0,
    S9BurstFrameDecode f1,
    S9BurstFrameDecode f2,
    S9BurstFrameDecode f3,
    float w1,
    float w2,
    float w3,
    uint validFrameCount
) {
    float wSum = 1.0f;
    float3 acc = f0.C;
    if (validFrameCount >= 2u && w1 > 0.01f) {
        acc += w1 * f1.C;
        wSum += w1;
    }
    if (validFrameCount >= 3u && w2 > 0.01f) {
        acc += w2 * f2.C;
        wSum += w2;
    }
    if (validFrameCount >= 4u && w3 > 0.01f) {
        acc += w3 * f3.C;
        wSum += w3;
    }
    return acc / max(wSum, 1e-5f);
}

#endif

#endif