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

inline float3x3 invert_float3x3(float3x3 m) {
    float3 a = m[0];
    float3 b = m[1];
    float3 c = m[2];
    float det = dot(a, cross(b, c));
    const float3x3 cof = float3x3(cross(b, c), cross(c, a), cross(a, b));
    return transpose(cof) * (1.0f / det);
}

// Reference (F0) UV -> history Fi sample UV; H_i_to_0 maps Fi -> F0.
inline float2 warp_ref_uv_to_history_uv(float2 refUV, float3x3 H_i_to_0, float2 texSize) {
    const float3x3 H_0_to_i = invert_float3x3(H_i_to_0);
    return warp_uv_with_homography(refUV, H_0_to_i, texSize);
}

#endif