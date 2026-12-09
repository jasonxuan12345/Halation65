#include <metal_stdlib>
#include "../../Renderer/Shaders/CommonUniforms.h"
using namespace metal;

// Full payload checksum (all 35,937 nodes), not a generation-tag-only test.
kernel void m0LutChecksum(texture3d<half, access::read> lut [[texture(0)]],
    device uint *partial [[buffer(0)]], uint lane [[thread_position_in_grid]]) {
    uint sum = 0;
    for (uint i = lane; i < 35937; i += 256) {
        ushort4 v = as_type<ushort4>(lut.read(uint3(i % 33, (i / 33) % 33, i / 1089)));
        uint rg = uint(v.x) | (uint(v.y) << 16);
        uint ba = uint(v.z) | (uint(v.w) << 16);
        uint h = (rg ^ ((ba << 13) | (ba >> 19)) ^ (i * 0x9e3779b9u)) * 0x85ebca6bu;
        sum += h ^ (h >> 16);
    }
    partial[lane] = sum;
}

// Echo named fields, rather than copying raw bytes, to detect CPU/MSL ABI drift.
kernel void m2UniformContract(constant FrameUniforms &u [[buffer(0)]],
                             device uint *out [[buffer(1)]]) {
    out[0] = as_type<uint>(u.invSource4KSize.x);
    out[1] = as_type<uint>(u.invSource4KSize.y);
    out[2] = as_type<uint>(u.invChromaSize.x);
    out[3] = as_type<uint>(u.invChromaSize.y);
    out[4] = as_type<uint>(u.chromaPhaseOffset.x);
    out[5] = as_type<uint>(u.chromaPhaseOffset.y);
    out[6] = as_type<uint>(u.grainPhaseOffset.x);
    out[7] = as_type<uint>(u.grainPhaseOffset.y);
    out[8] = as_type<uint>(u.desharpStrength);
    out[9] = as_type<uint>(u.focalLengthNormScale);
    out[10] = as_type<uint>(u.invLtmStrength);
    out[11] = as_type<uint>(u.noiseFloorY);
    out[12] = as_type<uint>(u.halationStrength);
    out[13] = as_type<uint>(u.halationDampRate);
    out[14] = as_type<uint>(u.vignetteStrength);
    out[15] = as_type<uint>(u.vignetteAspect);
    out[16] = as_type<uint>(u.grainSigma);
    out[17] = as_type<uint>(u.previewGrainCompGain);
    out[18] = as_type<uint>(u.maxEdrHeadroom);
    out[19] = as_type<uint>(u.cinemaDimFactor);
    out[20] = as_type<uint>(u.cropGateMinUV.x);
    out[21] = as_type<uint>(u.cropGateMinUV.y);
    out[22] = as_type<uint>(u.cropGateMaxUV.x);
    out[23] = as_type<uint>(u.cropGateMaxUV.y);
    out[24] = u.rotationQuadrants;
    out[25] = u.histRingSlotIndex;
    out[26] = u.frameSequenceId;
    out[27] = as_type<uint>(u.shadowLiftParam);
    out[28] = sizeof(FrameUniforms);
    out[29] = alignof(FrameUniforms);
    out[30] = kFC_BaseplateMode;
    out[31] = kFC_PipelineWorkMode;
    out[32] = kFC_EnableHistogram;
    out[33] = kFC_ChromaSampleTopLeft;
    out[34] = kFC_EnableAssistLut;
    out[35] = kFC_SeriousThermal1Tap;
    out[36] = kFC_EnableDebugView;
    out[37] = kFC_RecordingBT1886;
}

kernel void m2WritePlaneProbe(texture2d<float, access::write> y [[texture(0)]],
                              texture2d<float, access::write> uv [[texture(1)]]) {
    y.write(float4(0.5f), uint2(0));
    uv.write(float4(0.25f, 0.75f, 0.0f, 1.0f), uint2(0));
}

kernel void m2ReadPlaneProbe(texture2d<float, access::read> y [[texture(0)]],
                             texture2d<float, access::read> uv [[texture(1)]],
                             device float *out [[buffer(0)]]) {
    out[0] = y.read(uint2(0)).r;
    out[1] = uv.read(uint2(0)).r;
    out[2] = uv.read(uint2(0)).g;
}
