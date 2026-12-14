#ifndef H65_S9_CROP_AND_HOMOGRAPHY_H
#define H65_S9_CROP_AND_HOMOGRAPHY_H

#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
#endif

inline float2 map_dst_uv_to_cropped_source_uv(float2 dstUV, float4 cropRectUV) {
    return cropRectUV.xy + dstUV * cropRectUV.zw;
}

inline float2 warp_uv_with_homography(float2 srcUV, float3x3 H_i_to_0, float2 texSize) {
    float3 projected = H_i_to_0 * float3(srcUV * texSize, 1.0f);
    return (projected.xy / projected.z) / texSize;
}

#endif