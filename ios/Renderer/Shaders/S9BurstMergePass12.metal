#include <metal_stdlib>
#include "S9BurstMergePass12.h"
using namespace metal;

kernel void s9BurstLumaSharpnessProbe(
    texture2d<float, access::sample> lumaTex [[texture(0)]],
    device float* outScore [[buffer(0)]],
    constant uint& sampleGrid [[buffer(1)]],
    uint gid [[thread_position_in_grid]]
) {
    if (gid != 0u) {
        return;
    }
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    const uint grid = max(sampleGrid, 4u);
    const float2 inv = 1.0f / float2(lumaTex.get_width(), lumaTex.get_height());
    float lapSum = 0.0f;
    float lapSq = 0.0f;
    uint count = 0u;
    for (uint gy = 1u; gy < grid - 1u; ++gy) {
        for (uint gx = 1u; gx < grid - 1u; ++gx) {
            const float2 uv = (float2(gx, gy) + 0.5f) / float(grid);
            const float c = lumaTex.sample(s, uv).r;
            const float n = lumaTex.sample(s, uv + float2(0.0f, -inv.y)).r;
            const float sY = lumaTex.sample(s, uv + float2(0.0f, inv.y)).r;
            const float w = lumaTex.sample(s, uv + float2(-inv.x, 0.0f)).r;
            const float e = lumaTex.sample(s, uv + float2(inv.x, 0.0f)).r;
            const float lap = 4.0f * c - n - sY - w - e;
            lapSum += lap;
            lapSq += lap * lap;
            count += 1u;
        }
    }
    const float mean = lapSum / max(float(count), 1.0f);
    const float var = max(0.0f, lapSq / max(float(count), 1.0f) - mean * mean);
    outScore[0] = var;
}

kernel void s9MergedPass12BurstFusion(
    texture2d<float, access::sample> luma0 [[texture(0)]],
    texture2d<float, access::sample> luma1 [[texture(1)]],
    texture2d<float, access::sample> luma2 [[texture(2)]],
    texture2d<float, access::sample> luma3 [[texture(3)]],
    texture2d<float, access::sample> chroma0 [[texture(4)]],
    texture2d<float, access::sample> chroma1 [[texture(5)]],
    texture2d<float, access::sample> chroma2 [[texture(6)]],
    texture2d<float, access::sample> chroma3 [[texture(7)]],
    texture2d<float, access::write> dstLinearCroppedTex [[texture(8)]],
    constant S9BurstPass12Uniforms& uniforms [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 tid [[thread_position_in_threadgroup]],
    uint2 tgid [[threadgroup_position_in_grid]]
) {
    const uint dstW = dstLinearCroppedTex.get_width();
    const uint dstH = dstLinearCroppedTex.get_height();
    const bool pixelValid = (gid.x < dstW && gid.y < dstH);

    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 texelSizeLuma = 1.0f / uniforms.sourceSize;
    const float2 chromaSize = float2(
        float(chroma0.get_width()),
        float(chroma0.get_height()));
    const float2 texelSizeChroma = 1.0f / chromaSize;

    const int activeTier = int(uniforms.activeTier);
    const float desharpStrength = uniforms.desharpStrength;
    const uint validCount = uniforms.validFrameCount;

    threadgroup float2 tgDelta1;
    threadgroup float2 tgDelta2;
    threadgroup float2 tgDelta3;

    const uint blockSize = 16u;
    if (tid.x == 0u && tid.y == 0u) {
        const uint2 blockOrigin = tgid * blockSize;
        const uint2 blockCenterPix = min(
            blockOrigin + uint2(blockSize / 2u),
            uint2(max(dstW, 1u) - 1u, max(dstH, 1u) - 1u));
        const float2 blockCenter = (float2(blockCenterPix) + 0.5f) / float2(dstW, dstH);
        const float2 blockUV0 = map_dst_uv_to_cropped_source_uv(blockCenter, uniforms.cropRectUV);
        const float2 prior1 = warp_ref_uv_to_history_uv(blockUV0, uniforms.H1to0, uniforms.sourceSize);
        const float2 prior2 = warp_ref_uv_to_history_uv(blockUV0, uniforms.H2to0, uniforms.sourceSize);
        const float2 prior3 = warp_ref_uv_to_history_uv(blockUV0, uniforms.H3to0, uniforms.sourceSize);
        const float2 ref1 = refine_src_uv_coarse_fine_block(
            luma0, luma1, blockUV0, prior1, texelSizeLuma, linearSampler);
        const float2 ref2 = refine_src_uv_coarse_fine_block(
            luma0, luma2, blockUV0, prior2, texelSizeLuma, linearSampler);
        const float2 ref3 = refine_src_uv_coarse_fine_block(
            luma0, luma3, blockUV0, prior3, texelSizeLuma, linearSampler);
        tgDelta1 = ref1 - prior1;
        tgDelta2 = ref2 - prior2;
        tgDelta3 = ref3 - prior3;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (!pixelValid) {
        return;
    }

    const float2 perPixelDstUV = (float2(gid) + 0.5f) / float2(dstW, dstH);
    const float2 perPixelUv0 = map_dst_uv_to_cropped_source_uv(perPixelDstUV, uniforms.cropRectUV);

    float3 merged;
    if (validCount <= 1u) {
        const S9BurstFrameDecode f0 = decode_burst_frame_sample_and_luma3x3(
            luma0, chroma0, perPixelUv0, texelSizeChroma, texelSizeLuma, activeTier, desharpStrength, linearSampler);
        merged = f0.C;
    } else {
        const float2 prior1 = warp_ref_uv_to_history_uv(perPixelUv0, uniforms.H1to0, uniforms.sourceSize);
        const float2 prior2 = warp_ref_uv_to_history_uv(perPixelUv0, uniforms.H2to0, uniforms.sourceSize);
        const float2 prior3 = warp_ref_uv_to_history_uv(perPixelUv0, uniforms.H3to0, uniforms.sourceSize);
        const float2 uv1 = prior1 + tgDelta1;
        const float2 uv2 = prior2 + tgDelta2;
        const float2 uv3 = prior3 + tgDelta3;

        const S9BurstFrameDecode f0 = decode_burst_frame_sample_and_luma3x3(
            luma0, chroma0, perPixelUv0, texelSizeChroma, texelSizeLuma, activeTier, desharpStrength, linearSampler);
        const S9BurstFrameDecode f1 = decode_burst_frame_sample_and_luma3x3(
            luma1, chroma1, uv1, texelSizeChroma, texelSizeLuma, activeTier, desharpStrength, linearSampler);
        const S9BurstFrameDecode f2 = decode_burst_frame_sample_and_luma3x3(
            luma2, chroma2, uv2, texelSizeChroma, texelSizeLuma, activeTier, desharpStrength, linearSampler);
        const S9BurstFrameDecode f3 = decode_burst_frame_sample_and_luma3x3(
            luma3, chroma3, uv3, texelSizeChroma, texelSizeLuma, activeTier, desharpStrength, linearSampler);

        const float m1 = length(tgDelta1);
        const float m2 = length(tgDelta2);
        const float m3 = length(tgDelta3);
        const float w1 = validCount >= 2u
            ? burst_frame_fusion_confidence(f0, f1, uv1, uniforms.currentISO, m1, texelSizeLuma)
            : 0.0f;
        const float w2 = validCount >= 3u
            ? burst_frame_fusion_confidence(f0, f2, uv2, uniforms.currentISO, m2, texelSizeLuma)
            : 0.0f;
        const float w3 = validCount >= 4u
            ? burst_frame_fusion_confidence(f0, f3, uv3, uniforms.currentISO, m3, texelSizeLuma)
            : 0.0f;

        merged = merge_burst_frames_adaptive(f0, f1, f2, f3, w1, w2, w3, validCount);
    }

    const float softToeF = s9_soft_black_toe_factor(uniforms.currentISO, uniforms.activeTier);
    merged = apply_s9_soft_black_toe(merged, softToeF);

    // 刻意忽略 uniforms.linearExposureMakeUpGain 并锁死 1.0f，ETTR 暗部回补改由 Pass3 的 V-Log shadowLiftParam 承担
    merged *= 1.0f;

    dstLinearCroppedTex.write(float4(merged, 1.0f), gid);
}
