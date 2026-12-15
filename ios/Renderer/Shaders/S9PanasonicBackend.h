#ifndef H65_S9_PANASONIC_BACKEND_H
#define H65_S9_PANASONIC_BACKEND_H

#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
#endif

#include "S9SignalFrontend.h"

inline float3 apply_linear_exposure_and_halation(float3 sceneLinear2020, float linearExposureMakeUpGain,
                                                 float3 halationScatter, float halationStrength) {
    const float gain = 1.0f;
    const float3 scatter = max(halationScatter, 0.0f);
    const float halo = max(halationStrength, 0.0f);
    return sceneLinear2020 * gain + scatter * halo;
}

inline float3 apply_linear_exposure_and_halation(float3 sceneLinear2020, float linearExposureMakeUpGain) {
    return apply_linear_exposure_and_halation(
        sceneLinear2020, linearExposureMakeUpGain, float3(0.0f), 0.0f);
}

inline float3 apply_lightweight_aces_rgc(float3 rgb) {
    const float achromatic = max(max(rgb.r, rgb.g), rgb.b);
    if (achromatic <= 1e-6f) {
        return max(rgb, 0.0f);
    }

    const float th = 0.85f;
    const float lim = 0.999f;
    const float s = lim - th;

    const float3 d = (achromatic - rgb) / achromatic;
    const float3 excess = max(d - th, 0.0f);
    const float3 dCompressed = select(d, th + s * (excess / (excess + s)), d > th);

    const float3 compressedRGB = achromatic * (1.0f - dCompressed);
    return max(compressedRGB, 0.0f);
}

inline float3 linear_bt2020_to_panasonic_vgamut(float3 rgb2020) {
    const float3 vgamut = float3(
        0.905658f * rgb2020.r + 0.068077f * rgb2020.g + 0.026265f * rgb2020.b,
        -0.018093f * rgb2020.r + 1.041955f * rgb2020.g - 0.023862f * rgb2020.b,
        -0.005012f * rgb2020.r - 0.051962f * rgb2020.g + 1.056974f * rgb2020.b);
    return apply_lightweight_aces_rgc(vgamut);
}

inline float linear_to_panasonic_vlog_1d(float x) {
    const float cut1 = 0.01f;
    const float b = 0.00873f;
    const float c = 0.241514f;
    const float d = 0.598206f;
    const float x_pos = max(x, 0.0f);
    return (x_pos < cut1) ? (5.6f * x_pos + 0.125f) : (c * log10(x_pos + b) + d);
}

inline float3 encode_linear_vgamut_to_vlog(float3 linearVGamut) {
    return clamp(float3(
        linear_to_panasonic_vlog_1d(linearVGamut.r),
        linear_to_panasonic_vlog_1d(linearVGamut.g),
        linear_to_panasonic_vlog_1d(linearVGamut.b)), 0.0f, 1.0f);
}

inline float3 lumix_vlog_lut_texel_uv(float3 vlogRGB, float lutSize) {
    return (vlogRGB * (lutSize - 1.0f) + 0.5f) / lutSize;
}

inline float3 sample_native_lumix_vlog_lut(float3 vlogRGB,
                                             texture3d<half, access::sample> nativeLumixCubeLUT,
                                             sampler lutSampler) {
    const float lutSize = float(nativeLumixCubeLUT.get_width());
    const float3 lutUV = lumix_vlog_lut_texel_uv(vlogRGB, lutSize);
    return float3(nativeLumixCubeLUT.sample(lutSampler, lutUV).rgb);
}

inline float3 render_s9_vlog_lut_from_scene_linear_bt2020(
    float3 sceneLinear2020,
    texture3d<half, access::sample> nativeLumixCubeLUT,
    sampler lutSampler) {
    const float3 linearVGamut = linear_bt2020_to_panasonic_vgamut(sceneLinear2020);
    const float3 vlogRGB = encode_linear_vgamut_to_vlog(linearVGamut);
    const float3 finalColor = sample_native_lumix_vlog_lut(vlogRGB, nativeLumixCubeLUT, lutSampler);
    return clamp(finalColor, 0.0f, 1.0f);
}

// Native Lumix cube is bound as texture3d<half> with hardware trilinear sampling.
inline float3 render_s9_realtime_lut_pipeline(float3 inputSignal, int activeTier,
                                              float linearExposureMakeUpGain,
                                              texture3d<half, access::sample> nativeLumixCubeLUT,
                                              sampler lutSampler) {
    float3 sceneLinear2020 = (activeTier == TIER_S_APPLE_LOG_10BIT)
        ? decode_tier_s_apple_log(inputSignal)
        : decode_tier_a_hlg_to_aligned_linear_bt2020(inputSignal);

    sceneLinear2020 = apply_linear_exposure_and_halation(sceneLinear2020, linearExposureMakeUpGain);

    const float3 linearVGamut = linear_bt2020_to_panasonic_vgamut(sceneLinear2020);
    const float3 vlogRGB = encode_linear_vgamut_to_vlog(linearVGamut);
    const float3 finalColor = sample_native_lumix_vlog_lut(vlogRGB, nativeLumixCubeLUT, lutSampler);
    return clamp(finalColor, 0.0f, 1.0f);
}

inline float3 render_s9_realtime_lut_pipeline(float3 inputSignal, int activeTier,
                                              float linearExposureMakeUpGain,
                                              texture3d<half, access::sample> nativeLumixCubeLUT,
                                              float3 halationScatter, float halationStrength,
                                              sampler lutSampler) {
    float3 sceneLinear2020 = (activeTier == TIER_S_APPLE_LOG_10BIT)
        ? decode_tier_s_apple_log(inputSignal)
        : decode_tier_a_hlg_to_aligned_linear_bt2020(inputSignal);

    sceneLinear2020 =
        apply_linear_exposure_and_halation(
            sceneLinear2020, linearExposureMakeUpGain, halationScatter, halationStrength);

    const float3 linearVGamut = linear_bt2020_to_panasonic_vgamut(sceneLinear2020);
    const float3 vlogRGB = encode_linear_vgamut_to_vlog(linearVGamut);
    const float3 finalColor = sample_native_lumix_vlog_lut(vlogRGB, nativeLumixCubeLUT, lutSampler);
    return clamp(finalColor, 0.0f, 1.0f);
}

#endif