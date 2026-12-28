#include <metal_stdlib>
#include "CommonUniforms.h"
#include "OpticalFilters.h"
#include "S9MicroContrastAndChromaClean.h"
#include "S9PanasonicBackend.h"
using namespace metal;

struct S9MergedPass3Params {
    float microContrastAmount;
    float halationStrength;
    float mistStrength;
    float halationDampRate;
    float shadowLiftParam;
    float vignetteStrength;
    float vignetteAspect;
    float retainedWarmMired;
    float isoGate;
};

kernel void s9MergedPass3ColorFinish(
    texture2d<half, access::read> croppedLinearTex [[texture(0)]],
    texture2d<half, access::read> fineLumaTex [[texture(1)]],
    texture2d<half, access::sample> mediumAndHalationTex [[texture(2)]],
    texture2d<half, access::sample> halationWideTex [[texture(3)]],
    texture3d<half, access::sample> nativeLumixCubeLUT [[texture(4)]],
    texture2d<half, access::write> gradedCroppedTex [[texture(5)]],
    texture2d<half, access::sample> texDiffHalo [[texture(6)]],
    texture2d<half, access::sample> texDiffVeil [[texture(7)]],
    constant S9MergedPass3Params& params [[buffer(0)]],
    constant OpticalFilterUniforms& opticalFilters [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    (void)params.mistStrength;
    const uint w = gradedCroppedTex.get_width();
    const uint h = gradedCroppedTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }

    constexpr sampler pyramidSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler lutSampler(coord::normalized, address::clamp_to_edge, filter::linear);

    const float2 uv = (float2(gid) + 0.5f) / float2(w, h);
    const half4 halationMid = mediumAndHalationTex.sample(pyramidSampler, uv);
    const float hMid = float(halationMid.g);
    const half2 halWide = halationWideTex.sample(pyramidSampler, uv).rg;
    const float hWide = float(halWide.r);

    const float3 centerLinear = float3(croppedLinearTex.read(gid).rgb);
    const float fineY = float(fineLumaTex.read(gid).r);
    const float mediumY = float(halationMid.r);

    const float2 filteredCoCg = filter_ycocg_chroma_bilateral(
        croppedLinearTex,
        gid,
        w,
        h,
        kS9ChromaBilateralSigmaSpatial,
        kS9ChromaBilateralSigmaLumaRel,
        kS9ChromaBilateralSigmaChromaRel);

    float3 cleanRGB = centerLinear;
    if (params.vignetteStrength > 0.0f) {
        float2 d = (uv - 0.5f) * float2(params.vignetteAspect, 1.0f) * 0.55f;
        float cos2 = 1.0f / (1.0f + dot(d, d));
        cleanRGB *= mix(1.0f, cos2 * cos2, clamp(params.vignetteStrength, 0.0f, 1.0f));
    }
    cleanRGB = apply_camera_optics_micro_contrast_and_chroma_clean(
        cleanRGB,
        fineY,
        mediumY,
        filteredCoCg,
        params.microContrastAmount,
        params.isoGate);

    cleanRGB = apply_s9_dual_illuminant_dark_wb(
        cleanRGB, mediumY, params.retainedWarmMired, params.isoGate);

    float gndGain = 1.0f;
    if (optical_filters_active(opticalFilters)) {
        const float3 rgbHalo = float3(texDiffHalo.sample(pyramidSampler, uv).rgb);
        const float3 rgbVeil = float3(texDiffVeil.sample(pyramidSampler, uv).rgb);
        cleanRGB = optical_apply_filters_linear(
            cleanRGB, kBt2020LumaMicro,
            mediumY, rgbHalo, rgbVeil,
            uv, opticalFilters, gndGain);
    }

    const float yClean = max(dot(cleanRGB, kBt2020LumaMicro), 1.0e-5f);
    const float hEnergy = 0.45f * hMid + 0.55f * hWide;
    const float wDamp = exp2(-max(params.halationDampRate, 0.0f) * min(yClean, 2.0f));
    const float3 halationScatter = hEnergy * wDamp * gndGain * float3(1.00f, 0.26f, 0.04f);
    cleanRGB = apply_linear_exposure_and_halation(
        cleanRGB, 1.0f, halationScatter, params.halationStrength);

    const float3 linearVGamut = linear_bt2020_to_panasonic_vgamut(cleanRGB);
    float3 vlogRGB = encode_linear_vgamut_to_vlog(linearVGamut);
    const float yVlog = max(vlogRGB.r, max(vlogRGB.g, vlogRGB.b));
    if (params.shadowLiftParam > 1e-6f && yVlog > 0.125f) {
        const float wToe = smoothstep(0.125f, 0.200f, yVlog)
            * (1.0f - smoothstep(0.32f, 0.48f, yVlog));
        const float deltaP = params.shadowLiftParam * wToe;
        const float3 chromaDiff = vlogRGB - float3(yVlog);
        const float chromaComp = 1.0f + deltaP * (1.6f * (1.0f - wToe));
        vlogRGB = clamp(float3(yVlog + deltaP) + chromaDiff * chromaComp, float3(0.125f), float3(1.0f));
    }
    const float3 graded = clamp(
        sample_native_lumix_vlog_lut(vlogRGB, nativeLumixCubeLUT, lutSampler), 0.0f, 1.0f);
    gradedCroppedTex.write(half4(half3(graded), 1.0h), gid);
}