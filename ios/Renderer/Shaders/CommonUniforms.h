#ifndef HALATION65_COMMON_UNIFORMS_H
#define HALATION65_COMMON_UNIFORMS_H

#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
typedef float2 h65_float2;
#define H65_ALIGN16 alignas(16)
#elif defined(__APPLE__)
#include <simd/simd.h>
#include <stdint.h>
typedef simd_float2 h65_float2;
#define H65_ALIGN16 __attribute__((aligned(16)))
#else
#include <stdint.h>
typedef struct alignas(8) {
    float x;
    float y;
} h65_float2;
#define H65_ALIGN16 alignas(16)
#endif

// MTLFunctionConstant indices shared by Metal shaders and Swift PSO builders.
enum H65FunctionConstantIndex : uint32_t {
    kFC_BaseplateMode       = 0, // 0: HLG 10-bit, 1: Rec709 8-bit, 2: AppleLog 10-bit
    kFC_PipelineWorkMode    = 1, // 0: IDLE_1080p, 1: REC_DualOut, 2: REC_NoPreviewWrite
    kFC_EnableHistogram     = 2, // bool: Pass 0A 15 Hz 256-bin histogram reduction
    kFC_ChromaSampleTopLeft = 3, // bool: true=BT.2020 TopLeft(0,0), false=Rec.709 Center(0.5,0.5)
    kFC_EnableAssistLut     = 4, // bool: Pass 2 V2.0 Pure Log assist LUT
    kFC_SeriousThermal1Tap  = 5, // bool: .serious thermal 1-tap desharp fallback
    kFC_RecordingBT1886     = 7, // legacy name: production SDR finish; false preserves M0 raw LUT packing
    kFC_EnableDebugView     = 6, // bool: Pass 2 diagnostic debug views
    kFC_DisplayExtendedRange = 8, // bool: decode display signal for linear EDR surface
    kFC_OutputChromaLeft = 9, // bool: 32x8 / 30x8 apron 6-tap Left output; false=Center box
    kFC_Output8Bit = 10 // bool: destination encoding depth, independent of camera IDT
};

enum H65DebugViewMode : uint32_t {
    kDebugView_Normal             = 0,
    kDebugView_Stripes10Bit       = 1,
    kDebugView_Pyr0A              = 2,
    kDebugView_Pyr0CHalation      = 3,
    kDebugView_NanOverlay         = 4,
    kDebugView_MockEncodeReadback = 5
};

// 16-byte aligned, exact 112-byte uniform contract shared across Metal, ObjC++, and Swift.
typedef struct H65_ALIGN16 FrameUniforms {
    h65_float2 invSource4KSize;      // offset 0
    h65_float2 invChromaSize;        // offset 8
    h65_float2 chromaPhaseOffset;    // offset 16
    h65_float2 grainPhaseOffset;     // offset 24
    float desharpStrength;           // offset 32
    float focalLengthNormScale;      // offset 36
    float invLtmStrength;            // offset 40
    float noiseFloorY;               // offset 44
    float halationStrength;          // offset 48
    float halationDampRate;          // offset 52
    float vignetteStrength;          // offset 56
    float vignetteAspect;            // offset 60
    float grainSigma;                // offset 64
    float previewGrainCompGain;      // offset 68
    float maxEdrHeadroom;            // offset 72
    float cinemaDimFactor;           // offset 76
    h65_float2 cropGateMinUV;        // offset 80
    h65_float2 cropGateMaxUV;        // offset 88
    uint32_t rotationQuadrants;      // offset 96
    uint32_t histRingSlotIndex;      // offset 100
    uint32_t frameSequenceId;        // offset 104
    uint32_t debugViewMode;          // offset 108; M0 uses M2's reserved word, ABI unchanged
} FrameUniforms;

// Compile this contract wherever the host header is included, not only in tests.
#if defined(__cplusplus) && !defined(__METAL_VERSION__)
#include <stddef.h>
static_assert(sizeof(FrameUniforms) == 112, "FrameUniforms size changed");
static_assert(alignof(FrameUniforms) == 16, "FrameUniforms alignment changed");
#define H65_CHECK_OFFSET(field, offset) \
    static_assert(offsetof(FrameUniforms, field) == offset, "FrameUniforms offset: " #field)
H65_CHECK_OFFSET(invSource4KSize, 0);
H65_CHECK_OFFSET(invChromaSize, 8);
H65_CHECK_OFFSET(chromaPhaseOffset, 16);
H65_CHECK_OFFSET(grainPhaseOffset, 24);
H65_CHECK_OFFSET(desharpStrength, 32);
H65_CHECK_OFFSET(focalLengthNormScale, 36);
H65_CHECK_OFFSET(invLtmStrength, 40);
H65_CHECK_OFFSET(noiseFloorY, 44);
H65_CHECK_OFFSET(halationStrength, 48);
H65_CHECK_OFFSET(halationDampRate, 52);
H65_CHECK_OFFSET(vignetteStrength, 56);
H65_CHECK_OFFSET(vignetteAspect, 60);
H65_CHECK_OFFSET(grainSigma, 64);
H65_CHECK_OFFSET(previewGrainCompGain, 68);
H65_CHECK_OFFSET(maxEdrHeadroom, 72);
H65_CHECK_OFFSET(cinemaDimFactor, 76);
H65_CHECK_OFFSET(cropGateMinUV, 80);
H65_CHECK_OFFSET(cropGateMaxUV, 88);
H65_CHECK_OFFSET(rotationQuadrants, 96);
H65_CHECK_OFFSET(histRingSlotIndex, 100);
H65_CHECK_OFFSET(frameSequenceId, 104);
H65_CHECK_OFFSET(debugViewMode, 108);
#undef H65_CHECK_OFFSET
#endif

typedef struct H65_ALIGN16 PyramidAuditResult {
    uint32_t nanCount;
    uint32_t infCount;
    uint32_t negCount;
    uint32_t maxHalationBits;
} PyramidAuditResult;

typedef struct H65_ALIGN16 MockEncodeAuditResult {
    uint32_t sampleCount;
    uint32_t rangeViolations;
    uint32_t lsbAlignmentViolations;
    uint32_t nonZeroLumaSamples;
} MockEncodeAuditResult;

#endif // HALATION65_COMMON_UNIFORMS_H
