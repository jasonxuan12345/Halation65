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
    kFC_Output8Bit = 10, // bool: destination encoding depth, independent of camera IDT
    kFC_IsPhotoPreviewP3 = 11, // bool: PHOTO viewfinder bridges sRGB Display P3 into the Apple Log LUT
    kFC_S9VLogRealtimeLut = 12 // bool: scene-linear BT.2020 -> V-Gamut -> V-Log -> baked V-Log LUT (10-bit S/A)
};

enum H65DebugViewMode : uint32_t {
    kDebugView_Normal             = 0,
    kDebugView_Stripes10Bit       = 1,
    kDebugView_Pyr0A              = 2,
    kDebugView_Pyr0CHalation      = 3,
    kDebugView_NanOverlay         = 4,
    kDebugView_MockEncodeReadback = 5
};

// 16-byte aligned, exact 128-byte uniform contract shared across Metal, ObjC++, and Swift.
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
    float    shadowLiftParam;        // offset 108; [v3.1 Pro] 编码域暗部托底系数 (平光 0.0f)
    float    chromaTnrStrength;      // offset 112; [M6] ISO < 400 时 Host 置 0 旁路
    float    chromaTnrMotionThresh;  // offset 116
    uint32_t chromaTnrReset;         // offset 120
    float    m6Reserved0;            // offset 124
} FrameUniforms;

// 96-byte still-photo contract. v1.1 patch 6: no invLtmStrength, explicit _pad0.
typedef struct H65_ALIGN16 StillPhotoUniforms {
    uint32_t    srcWidth;            // offset 0
    uint32_t    srcHeight;           // offset 4
    uint32_t    outWidth;            // offset 8
    uint32_t    outHeight;           // offset 12
    h65_float2  cropOriginUV;        // offset 16
    h65_float2  cropSpanUV;          // offset 24
    float       opticalScale;        // offset 32
    float       ispInvSExponent;     // offset 36
    float       inGainMapMinLog2;    // offset 40
    float       inGainMapMaxLog2;    // offset 44
    float       inGainMapGamma;      // offset 48
    float       inOffsetSDR;         // offset 52
    float       inOffsetHDR;         // offset 56
    float       hasInputGainMap;     // offset 60
    float       deDeepFusionDering;  // offset 64
    float       halationStrength;    // offset 68
    float       vignetteStrength;    // offset 72
    float       grainSigma;          // offset 76
    float       filmMaxHeadroomLog2; // offset 80
    float       _pad0;               // offset 84
    h65_float2  grainPhaseOffset;    // offset 88
} StillPhotoUniforms;

// 64-byte optical-filter contract shared by video, 24MP still, and S9 burst kernels.
typedef struct H65_ALIGN16 OpticalFilterUniforms {
    uint32_t diffusionType;      // offset 0:  0=off, 1=blackMist, 2=whiteMist, 3=pearlescent
    float    diffusionStrength;  // offset 4:  perceptual strength [0, 1]
    float    highlightGain;      // offset 8
    float    midWeight;          // offset 12
    float    wideWeight;         // offset 16
    float    midtoneScatter;     // offset 20
    float    textureSoften;      // offset 24
    float    shadowProtect;      // offset 28
    float    edgeProtect;        // offset 32
    float    chromaPreserve;     // offset 36
    float    warmTint;           // offset 40
    float    highlightDampK;     // offset 44
    float    gndAx;              // offset 48: affine plane dot(uv, (gndAx,gndAy)) + gndB
    float    gndAy;              // offset 52
    float    gndB;               // offset 56
    float    gndStops;           // offset 60: 0, 1, 2, 3 EV
} OpticalFilterUniforms;

// 80-byte scene-linear lens-optics contract shared by video, 24MP still, and S9 burst kernels.
typedef struct H65_ALIGN16 LensOpticsUniforms {
    uint32_t lensType;              // offset 0:  0=off, 1=noct50, 2=classic35, 3=anamorphic40, 4=helios58
    float    strength;              // offset 4
    float    aspect;                // offset 8
    float    apertureFStop;         // offset 12
    float    sphericalGlowGain;     // offset 16
    float    sphericalGlowKnee;     // offset 20
    float    veilGlareGain;         // offset 24
    float    microContrastGain;     // offset 28
    float    vignetteK;             // offset 32
    float    vignettePower;         // offset 36
    float    lateralCA;             // offset 40
    float    swirlStrength;         // offset 44
    float    swirlHighlightBoost;   // offset 48
    float    streakGain;            // offset 52
    float    streakThreshold;       // offset 56
    float    streakAttenuation;     // offset 60
    float    opticalTintR;          // offset 64
    float    opticalTintG;          // offset 68
    float    opticalTintB;          // offset 72
    uint32_t flags;                 // offset 76: bit0 = streakAxisVertical
} LensOpticsUniforms;

// Compile this contract wherever the host header is included, not only in tests.
#if defined(__cplusplus) && !defined(__METAL_VERSION__)
#include <stddef.h>
static_assert(sizeof(FrameUniforms) == 128, "FrameUniforms size changed");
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
H65_CHECK_OFFSET(shadowLiftParam, 108);
H65_CHECK_OFFSET(chromaTnrStrength, 112);
H65_CHECK_OFFSET(chromaTnrMotionThresh, 116);
H65_CHECK_OFFSET(chromaTnrReset, 120);
H65_CHECK_OFFSET(m6Reserved0, 124);
#undef H65_CHECK_OFFSET
static_assert(sizeof(StillPhotoUniforms) == 96, "StillPhotoUniforms size changed");
static_assert(alignof(StillPhotoUniforms) == 16, "StillPhotoUniforms alignment changed");
#define H65_CHECK_STILL(field, offset) \
    static_assert(offsetof(StillPhotoUniforms, field) == offset, "StillPhotoUniforms offset: " #field)
H65_CHECK_STILL(srcWidth, 0);
H65_CHECK_STILL(srcHeight, 4);
H65_CHECK_STILL(outWidth, 8);
H65_CHECK_STILL(outHeight, 12);
H65_CHECK_STILL(cropOriginUV, 16);
H65_CHECK_STILL(cropSpanUV, 24);
H65_CHECK_STILL(opticalScale, 32);
H65_CHECK_STILL(ispInvSExponent, 36);
H65_CHECK_STILL(inGainMapMinLog2, 40);
H65_CHECK_STILL(inGainMapMaxLog2, 44);
H65_CHECK_STILL(inGainMapGamma, 48);
H65_CHECK_STILL(inOffsetSDR, 52);
H65_CHECK_STILL(inOffsetHDR, 56);
H65_CHECK_STILL(hasInputGainMap, 60);
H65_CHECK_STILL(deDeepFusionDering, 64);
H65_CHECK_STILL(halationStrength, 68);
H65_CHECK_STILL(vignetteStrength, 72);
H65_CHECK_STILL(grainSigma, 76);
H65_CHECK_STILL(filmMaxHeadroomLog2, 80);
H65_CHECK_STILL(_pad0, 84);
H65_CHECK_STILL(grainPhaseOffset, 88);
#undef H65_CHECK_STILL
static_assert(sizeof(OpticalFilterUniforms) == 64, "OpticalFilterUniforms size changed");
static_assert(alignof(OpticalFilterUniforms) == 16, "OpticalFilterUniforms alignment changed");
#define H65_CHECK_OPTICAL(field, offset) \
    static_assert(offsetof(OpticalFilterUniforms, field) == offset, "OpticalFilterUniforms offset: " #field)
H65_CHECK_OPTICAL(diffusionType, 0);
H65_CHECK_OPTICAL(diffusionStrength, 4);
H65_CHECK_OPTICAL(highlightGain, 8);
H65_CHECK_OPTICAL(midWeight, 12);
H65_CHECK_OPTICAL(wideWeight, 16);
H65_CHECK_OPTICAL(midtoneScatter, 20);
H65_CHECK_OPTICAL(textureSoften, 24);
H65_CHECK_OPTICAL(shadowProtect, 28);
H65_CHECK_OPTICAL(edgeProtect, 32);
H65_CHECK_OPTICAL(chromaPreserve, 36);
H65_CHECK_OPTICAL(warmTint, 40);
H65_CHECK_OPTICAL(highlightDampK, 44);
H65_CHECK_OPTICAL(gndAx, 48);
H65_CHECK_OPTICAL(gndAy, 52);
H65_CHECK_OPTICAL(gndB, 56);
H65_CHECK_OPTICAL(gndStops, 60);
#undef H65_CHECK_OPTICAL
static_assert(sizeof(LensOpticsUniforms) == 80, "LensOpticsUniforms size changed");
static_assert(alignof(LensOpticsUniforms) == 16, "LensOpticsUniforms alignment changed");
#define H65_CHECK_LENS(field, offset) \
    static_assert(offsetof(LensOpticsUniforms, field) == offset, "LensOpticsUniforms offset: " #field)
H65_CHECK_LENS(lensType, 0);
H65_CHECK_LENS(strength, 4);
H65_CHECK_LENS(aspect, 8);
H65_CHECK_LENS(apertureFStop, 12);
H65_CHECK_LENS(sphericalGlowGain, 16);
H65_CHECK_LENS(sphericalGlowKnee, 20);
H65_CHECK_LENS(veilGlareGain, 24);
H65_CHECK_LENS(microContrastGain, 28);
H65_CHECK_LENS(vignetteK, 32);
H65_CHECK_LENS(vignettePower, 36);
H65_CHECK_LENS(lateralCA, 40);
H65_CHECK_LENS(swirlStrength, 44);
H65_CHECK_LENS(swirlHighlightBoost, 48);
H65_CHECK_LENS(streakGain, 52);
H65_CHECK_LENS(streakThreshold, 56);
H65_CHECK_LENS(streakAttenuation, 60);
H65_CHECK_LENS(opticalTintR, 64);
H65_CHECK_LENS(opticalTintG, 68);
H65_CHECK_LENS(opticalTintB, 72);
H65_CHECK_LENS(flags, 76);
#undef H65_CHECK_LENS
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
