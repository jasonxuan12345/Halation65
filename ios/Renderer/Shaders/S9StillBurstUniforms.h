#ifndef H65_S9_STILL_BURST_UNIFORMS_H
#define H65_S9_STILL_BURST_UNIFORMS_H

#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
typedef float2 h65_sb_float2;
typedef float4 h65_sb_float4;
typedef float3x3 h65_sb_float3x3;
#define H65_SB_ALIGN16 alignas(16)
#elif defined(__APPLE__)
#include <simd/simd.h>
#include <stdint.h>
typedef simd_float2 h65_sb_float2;
typedef simd_float4 h65_sb_float4;
typedef simd_float3x3 h65_sb_float3x3;
#define H65_SB_ALIGN16 __attribute__((aligned(16)))
#else
#include <stdint.h>
typedef struct alignas(8) {
    float x;
    float y;
} h65_sb_float2;
typedef struct alignas(16) {
    float x;
    float y;
    float z;
    float w;
} h65_sb_float4;
typedef struct alignas(16) {
    float columns[3][4];
} h65_sb_float3x3;
#define H65_SB_ALIGN16 alignas(16)
#endif

// 192-byte 16-byte aligned contract shared across Metal, ObjC++, and Swift.
typedef struct H65_SB_ALIGN16 S9BurstPass12Uniforms {
    h65_sb_float3x3 H1to0;                    // offset 0
    h65_sb_float3x3 H2to0;                    // offset 48
    h65_sb_float3x3 H3to0;                    // offset 96
    h65_sb_float4   cropRectUV;               // offset 144
    h65_sb_float2   sourceSize;               // offset 160
    uint32_t        validFrameCount;          // offset 168
    uint32_t        activeTier;               // offset 172
    float           currentISO;               // offset 176
    float           linearExposureMakeUpGain; // offset 180
    float           desharpStrength;          // offset 184
    uint32_t        _pad0;                    // offset 188
} S9BurstPass12Uniforms;

#if defined(__cplusplus) && !defined(__METAL_VERSION__)
#include <stddef.h>
static_assert(sizeof(S9BurstPass12Uniforms) == 192, "S9BurstPass12Uniforms size changed");
static_assert(alignof(S9BurstPass12Uniforms) == 16, "S9BurstPass12Uniforms alignment changed");
#define H65_SB_CHECK_OFFSET(field, offset) \
    static_assert(offsetof(S9BurstPass12Uniforms, field) == offset, \
        "S9BurstPass12Uniforms offset: " #field)
H65_SB_CHECK_OFFSET(H1to0, 0);
H65_SB_CHECK_OFFSET(H2to0, 48);
H65_SB_CHECK_OFFSET(H3to0, 96);
H65_SB_CHECK_OFFSET(cropRectUV, 144);
H65_SB_CHECK_OFFSET(sourceSize, 160);
H65_SB_CHECK_OFFSET(validFrameCount, 168);
H65_SB_CHECK_OFFSET(activeTier, 172);
H65_SB_CHECK_OFFSET(currentISO, 176);
H65_SB_CHECK_OFFSET(linearExposureMakeUpGain, 180);
H65_SB_CHECK_OFFSET(desharpStrength, 184);
H65_SB_CHECK_OFFSET(_pad0, 188);
#undef H65_SB_CHECK_OFFSET
#endif

#endif