#include <metal_stdlib>
#include "S9CropAndHomography.h"
#include "S9StillBurstUniforms.h"
using namespace metal;

kernel void s9EvaluateHomographyWarp(
    constant S9BurstPass12Uniforms &uniforms [[buffer(0)]],
    device const float2 *inDstUVs [[buffer(1)]],
    device float2 *outWarpedUVs [[buffer(2)]],
    constant uint &count [[buffer(3)]],
    uint gid [[thread_position_in_grid]]
) {
    if (gid >= count) {
        return;
    }

    float2 dstUV = inDstUVs[gid];
    float2 croppedUV = map_dst_uv_to_cropped_source_uv(dstUV, uniforms.cropRectUV);

    float3x3 H_i_to_0 = uniforms.H1to0;
    if (gid % 3 == 1) {
        H_i_to_0 = uniforms.H2to0;
    } else if (gid % 3 == 2) {
        H_i_to_0 = uniforms.H3to0;
    }

    outWarpedUVs[gid] = warp_ref_uv_to_history_uv(croppedUV, H_i_to_0, uniforms.sourceSize);
}