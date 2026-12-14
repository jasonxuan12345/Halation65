#include <metal_stdlib>
#include "S9MicroContrastAndChromaClean.h"
#include "S9PanasonicBackend.h"
using namespace metal;

struct S9MergedPass3Params {
    float microContrastAmount;
    float halationStrength;
    float halationDampRate;
    float _pad0;
};

kernel void s9MergedPass3ColorFinish(
    texture2d<half, access::read> croppedLinearTex [[texture(0)]],
    texture2d<half, access::read> fineLumaTex [[texture(1)]],
    texture2d<half, access::sample> mediumAndHalationTex [[texture(2)]],
    texture2d<half, access::sample> halationWideTex [[texture(3)]],
    texture3d<half, access::sample> nativeLumixCubeLUT [[texture(4)]],
    texture2d<half, access::write> gradedCroppedTex [[texture(5)]],
    constant S9MergedPass3Params& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    const uint w = gradedCroppedTex.get_width();
    const uint h = gradedCroppedTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }

    constexpr sampler pyramidSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler lutSampler(coord::normalized, address::clamp_to_edge, filter::linear);

    const float2 uv = (float2(gid) + 0.5f) / float2(w, h);
    const float hMid = float(mediumAndHalationTex.sample(pyramidSampler, uv).r);
    const float hWide = float(halationWideTex.sample(pyramidSampler, uv).r);

    const float3 centerLinear = float3(croppedLinearTex.read(gid).rgb);
    const float fineY = float(fineLumaTex.read(gid).r);
    const float mediumY = hMid;

    const float2 filteredCoCg = filter_ycocg_chroma_bilateral(
        croppedLinearTex,
        gid,
        w,
        h,
        kS9ChromaBilateralSigmaSpatial,
        kS9ChromaBilateralSigmaLumaRel,
        kS9ChromaBilateralSigmaChromaRel);

    float3 cleanRGB = apply_camera_optics_micro_contrast_and_chroma_clean(
        centerLinear,
        fineY,
        mediumY,
        filteredCoCg,
        params.microContrastAmount);

    const float yClean = max(dot(cleanRGB, kBt2020LumaMicro), 1.0e-5f);
    const float hEnergy = 0.45f * hMid + 0.55f * hWide;
    const float wDamp = exp2(-max(params.halationDampRate, 0.0f) * min(yClean, 2.0f));
    const float3 halationScatter = hEnergy * wDamp * float3(1.00f, 0.26f, 0.04f);
    cleanRGB = apply_linear_exposure_and_halation(
        cleanRGB, 1.0f, halationScatter, params.halationStrength);

    const float3 linearVGamut = linear_bt2020_to_panasonic_vgamut(cleanRGB);
    const float3 vlogRGB = encode_linear_vgamut_to_vlog(linearVGamut);
    const float3 graded = clamp(float3(nativeLumixCubeLUT.sample(lutSampler, vlogRGB).rgb), 0.0f, 1.0f);
    gradedCroppedTex.write(half4(half3(graded), 1.0h), gid);
}