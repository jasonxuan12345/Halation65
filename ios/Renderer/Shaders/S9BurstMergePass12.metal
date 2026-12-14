#include <metal_stdlib>
#include "S9BurstMergePass12.h"
using namespace metal;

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
    uint2 gid [[thread_position_in_grid]]
) {
    const uint dstW = dstLinearCroppedTex.get_width();
    const uint dstH = dstLinearCroppedTex.get_height();
    if (gid.x >= dstW || gid.y >= dstH) {
        return;
    }

    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 dstUV = (float2(gid) + 0.5f) / float2(dstW, dstH);
    const float2 uv0 = map_dst_uv_to_cropped_source_uv(dstUV, uniforms.cropRectUV);
    const float2 texelSizeLuma = 1.0f / uniforms.sourceSize;
    const float2 chromaSize = float2(
        float(chroma0.get_width()),
        float(chroma0.get_height()));
    const float2 texelSizeChroma = 1.0f / chromaSize;

    const int activeTier = int(uniforms.activeTier);
    const float desharpStrength = uniforms.desharpStrength;

    float3 merged;
    if (uniforms.currentISO <= 200.0f || uniforms.validFrameCount <= 1u) {
        const S9BurstFrameDecode f0 = decode_burst_frame_sample_and_luma3x3(
            luma0, chroma0, uv0, texelSizeChroma, texelSizeLuma, activeTier, desharpStrength, linearSampler);
        merged = f0.C;
    } else {
        const float2 uv1 = warp_uv_with_homography(uv0, uniforms.H1to0, uniforms.sourceSize);
        const float2 uv2 = warp_uv_with_homography(uv0, uniforms.H2to0, uniforms.sourceSize);
        const float2 uv3 = warp_uv_with_homography(uv0, uniforms.H3to0, uniforms.sourceSize);

        const S9BurstFrameDecode f0 = decode_burst_frame_sample_and_luma3x3(
            luma0, chroma0, uv0, texelSizeChroma, texelSizeLuma, activeTier, desharpStrength, linearSampler);
        const S9BurstFrameDecode f1 = decode_burst_frame_sample_and_luma3x3(
            luma1, chroma1, uv1, texelSizeChroma, texelSizeLuma, activeTier, desharpStrength, linearSampler);
        const S9BurstFrameDecode f2 = decode_burst_frame_sample_and_luma3x3(
            luma2, chroma2, uv2, texelSizeChroma, texelSizeLuma, activeTier, desharpStrength, linearSampler);
        const S9BurstFrameDecode f3 = decode_burst_frame_sample_and_luma3x3(
            luma3, chroma3, uv3, texelSizeChroma, texelSizeLuma, activeTier, desharpStrength, linearSampler);

        merged = merge_burst_frames_motion_rejected(
            f0.C, f1.C, f2.C, f3.C,
            f0.L, f1.L, f2.L, f3.L,
            uniforms.currentISO,
            uniforms.validFrameCount);
    }

    merged *= uniforms.linearExposureMakeUpGain;
    dstLinearCroppedTex.write(float4(merged, 1.0f), gid);
}