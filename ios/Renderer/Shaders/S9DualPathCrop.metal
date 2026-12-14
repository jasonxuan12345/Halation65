#include <metal_stdlib>
#include "S9CropAndHomography.h"
using namespace metal;

kernel void s9PathAPreviewCropSample(
    texture2d<float, access::sample> src4KTex [[texture(0)]],
    texture2d<float, access::write> dstPreviewTex [[texture(1)]],
    constant float4 &cropRectUV [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= dstPreviewTex.get_width() || gid.y >= dstPreviewTex.get_height()) {
        return;
    }
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 dstUV = (float2(gid) + 0.5f) / float2(dstPreviewTex.get_width(), dstPreviewTex.get_height());
    float2 srcUV = map_dst_uv_to_cropped_source_uv(dstUV, cropRectUV);
    float4 color = src4KTex.sample(linearSampler, srcUV);
    dstPreviewTex.write(color, gid);
}