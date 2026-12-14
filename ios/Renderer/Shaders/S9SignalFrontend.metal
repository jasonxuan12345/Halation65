#include <metal_stdlib>
#include "S9SignalFrontend.h"
using namespace metal;

kernel void s9DecodeFrontendToLinearBt2020(
    texture2d<float, access::sample> lumaTex [[texture(0)]],
    texture2d<float, access::sample> chromaTex [[texture(1)]],
    texture2d<float, access::write> dstLinearTex [[texture(2)]],
    constant int& activeTier [[buffer(0)]],
    constant float& desharpStrength [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= dstLinearTex.get_width() || gid.y >= dstLinearTex.get_height()) {
        return;
    }
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) / float2(dstLinearTex.get_width(), dstLinearTex.get_height());

    const float yRaw = sample_tier_desharped_luma(lumaTex, uv, activeTier, desharpStrength, linearSampler);
    const float2 cbcrRaw = chromaTex.sample(linearSampler, uv).rg;
    const float3 encodedRgb = ycbcr_10bit_video_range_to_bt2020_rgb(yRaw, cbcrRaw.x, cbcrRaw.y);

    float3 linearBt2020;
    if (activeTier == TIER_S_APPLE_LOG_10BIT) {
        linearBt2020 = decode_tier_s_apple_log(encodedRgb);
    } else {
        linearBt2020 = decode_tier_a_hlg_to_aligned_linear_bt2020(encodedRgb);
    }
    dstLinearTex.write(float4(linearBt2020, 1.0f), gid);
}