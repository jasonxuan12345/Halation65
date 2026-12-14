#include <metal_stdlib>
#include "S9PanasonicBackend.h"
using namespace metal;

kernel void s9RenderBackendLutPipeline(
    texture2d<float, access::read> inputSignalTex [[texture(0)]],
    texture3d<half, access::sample> nativeLumixCubeLUT [[texture(1)]],
    texture2d<float, access::write> dstColorTex [[texture(2)]],
    constant int& activeTier [[buffer(0)]],
    constant float& linearExposureMakeUpGain [[buffer(1)]],
    constant float3& halationScatter [[buffer(2)]],
    constant float& halationStrength [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= dstColorTex.get_width() || gid.y >= dstColorTex.get_height()) {
        return;
    }

    constexpr sampler lutSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    const float3 inputSignal = inputSignalTex.read(gid).rgb;

    const float3 finalColor = render_s9_realtime_lut_pipeline(
        inputSignal, activeTier, linearExposureMakeUpGain, nativeLumixCubeLUT,
        halationScatter, halationStrength, lutSampler);

    dstColorTex.write(float4(finalColor, 1.0f), gid);
}