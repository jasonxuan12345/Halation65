#include <metal_stdlib>
#include "S9MicroContrastAndChromaClean.h"
using namespace metal;

kernel void s9MicroContrastAndChromaCleanPass(
    texture2d<half, access::read> croppedLinearTex [[texture(0)]],
    texture2d<half, access::read> fineLumaTex [[texture(1)]],
    texture2d<half, access::read> mediumAndHalationTex [[texture(2)]],
    texture2d<half, access::write> dstCleanMicroTex [[texture(3)]],
    constant float &microContrastAmount [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    const uint w = dstCleanMicroTex.get_width();
    const uint h = dstCleanMicroTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }

    const float3 centerLinear = float3(croppedLinearTex.read(gid).rgb);
    const float fineY = float(fineLumaTex.read(gid).r);
    const float mediumY = float(mediumAndHalationTex.read(gid).r);

    const float2 filteredCoCg = filter_ycocg_chroma_bilateral(
        croppedLinearTex,
        gid,
        w,
        h,
        kS9ChromaBilateralSigmaSpatial,
        kS9ChromaBilateralSigmaLumaRel,
        kS9ChromaBilateralSigmaChromaRel);

    const float3 outRgb = apply_camera_optics_micro_contrast_and_chroma_clean(
        centerLinear,
        fineY,
        mediumY,
        filteredCoCg,
        microContrastAmount);

    dstCleanMicroTex.write(half4(half3(outRgb), 1.0h), gid);
}