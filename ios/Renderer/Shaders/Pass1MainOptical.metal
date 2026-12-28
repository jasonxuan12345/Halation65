#include "CommonUniforms.h"
#include "LutBrightnessGrain.h"
#include "M0QuadReduction.h"
#include "OpticalFilters.h"
#include "LensOptics.h"
#include "SDRDisplayFinish.h"
#include "S9PanasonicBackend.h"

constant bool kS9VLogRealtimeLut [[function_constant(kFC_S9VLogRealtimeLut)]];

constant uint kBaseplateMode      [[function_constant(kFC_BaseplateMode)]];
constant uint kPipelineWorkMode   [[function_constant(kFC_PipelineWorkMode)]];
constant bool kChromaSampleTopLeft [[function_constant(kFC_ChromaSampleTopLeft)]];
constant bool kRecordingBT1886 [[function_constant(kFC_RecordingBT1886)]];
constant bool kSeriousThermal1Tap [[function_constant(kFC_SeriousThermal1Tap)]];
constant bool kOutputChromaLeft [[function_constant(kFC_OutputChromaLeft)]];
constant bool kOutput8Bit [[function_constant(kFC_Output8Bit)]];
constant bool kIsPhotoPreviewP3 [[function_constant(kFC_IsPhotoPreviewP3)]];

static inline bool isPhotoPreviewP3() {
    return is_function_constant_defined(kIsPhotoPreviewP3) && kIsPhotoPreviewP3;
}

static inline bool recordingOutput8Bit() {
    // Existing diagnostic kernels may omit the new constant. Their old matched
    // input/output convention remains valid; live PSOs always specify it.
    return is_function_constant_defined(kOutput8Bit) ? kOutput8Bit : kBaseplateMode == 1u;
}

static inline float3 recordingSignal(half3 rgb, bool transfer) {
    // The legacy function-constant name is retained for diagnostic PSOs.
    // false is the bit-exact M0 raw LUT packer. true is production SDR:
    // match Pass2's SDR shoulder, with no second output transfer.
    return transfer ? float3(finishSDRSignal(rgb)) : saturate(float3(rgb));
}
static inline float recordingY(float3 rgb) { return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f)); }
static inline float2 recordingUV(float3 rgb) {
    return float2(dot(rgb, float3(-0.114572f,-0.385428f,0.5f)),
                  dot(rgb, float3(0.5f,-0.454153f,-0.045847f)));
}
static inline uint2 m3LeftLocal(uint quad, uint lane) {
    uint qx = quad % 16u;
    return uint2(qx == 15u ? ((lane & 1u) == 0u ? 0u : 31u) : 1u + qx * 2u + (lane & 1u),
                 (quad / 16u) * 2u + (lane >> 1u));
}
static inline uint2 m3LeftGid(uint2 group, uint2 local, uint2 outSize) {
    int2 maxCoord = int2(int(outSize.x) - 1, int(outSize.y) - 1);
    return uint2(clamp(int2(group * uint2(30u,8u)) + int2(local) - int2(1,0), int2(0), maxCoord));
}
static inline float2 m3LeftAverage(threadgroup half2* values, uint2 local) {
    uint a = (local.y & ~1u) * 32u + local.x, b = a + 32u;
    return (float2(values[a-1u]) + float2(values[b-1u]) +
        2.0f * (float2(values[a]) + float2(values[b])) +
        float2(values[a+1u]) + float2(values[b+1u])) * 0.125f;
}

static inline half approxSceneLinear(half yFull) {
    float y = clamp(float(yFull), 0.0f, 1.0f);
    if (kBaseplateMode == 2u) {
        if (y < 0.2085553f) {
            float l = -0.05641088f + sqrt(max(y, 0.0f) * (1.0f / 47.28711236f));
            return half(max(l, 0.0f));
        }
        float l = fast::exp2((y - 0.69336945f) * (1.0f / 0.08550479f)) - 0.00964052f;
        return half(clamp(l, 0.0f, 64.0f));
    }
    if (kBaseplateMode == 0u) {
        if (y <= 0.5f) return half((y * y) * (3.7741f / 3.0f));
        return half(clamp((fast::exp((y - 0.55991073f) * (1.0f / 0.17883277f)) + 0.28466892f) * (3.7741f / 12.0f), 0.0f, 64.0f));
    }
    return half(clamp(fast::powr(max(y, 1e-6f), 2.2f) * 1.283f, 0.0f, 16.0f));
}

static inline half decodeLumaFull(float raw) {
    if (kBaseplateMode == 1u) {
        return saturate(half(raw * (255.0f / 219.0f) - (16.0f / 219.0f)));
    }
    return saturate(half(raw * (65535.0f / 56064.0f) - (4096.0f / 56064.0f)));
}

static inline half2 decodeChromaCentered(float2 raw) {
    if (kBaseplateMode == 1u) {
        return half2(raw * (255.0f / 224.0f) - (128.0f / 224.0f));
    }
    return half2(raw * (65535.0f / 57344.0f) - (32768.0f / 57344.0f));
}

static inline half3 approxSignalToLinear3(half3 code) {
    float3 c = clamp(float3(code), 0.0f, 1.0f);
    if (kBaseplateMode == 2u) {
        float3 lo = -0.05641088f + sqrt(max(c, 0.0f) * (1.0f / 47.28711236f));
        float3 hi = fast::exp2((c - 0.69336945f) * (1.0f / 0.08550479f)) - 0.00964052f;
        return half3(clamp(select(hi, lo, c < 0.2085553f), 0.0f, 64.0f));
    }
    if (kBaseplateMode == 0u) {
        float3 lo = (c * c) * (3.7741f / 3.0f);
        float3 hi = (fast::exp((c - 0.55991073f) * (1.0f / 0.17883277f)) + 0.28466892f) * (3.7741f / 12.0f);
        return half3(clamp(select(hi, lo, c <= 0.5f), 0.0f, 64.0f));
    }
    return half3(clamp(fast::powr(max(c, 1e-6f), 2.2f) * 1.283f, 0.0f, 16.0f));
}

static inline half3 approxLinearToSignal3(half3 lin) {
    float3 l = max(float3(lin), 0.0f);
    if (kBaseplateMode == 2u) {
        float3 lo = 47.28711236f * (l + 0.05641088f) * (l + 0.05641088f);
        float3 hi = 0.08550479f * fast::log2(max(l + 0.00964052f, 1e-6f)) + 0.69336945f;
        return saturate(half3(select(hi, lo, l < 0.01f)));
    }
    if (kBaseplateMode == 0u) {
        float3 scaled = l * (1.0f / 3.7741f);
        float3 lo = sqrt(max(scaled * 3.0f, 0.0f));
        float3 hi = 0.17883277f * fast::log(max(12.0f * scaled - 0.28466892f, 1e-6f)) + 0.55991073f;
        return saturate(half3(select(hi, lo, scaled <= (1.0f / 12.0f))));
    }
    return saturate(half3(fast::powr(max(l * (1.0f / 1.283f), 1e-6f), 1.0f / 2.2f)));
}

static inline half3 sampleTetrahedral33(texture3d<half, access::read> lut, half3 rgb) {
    half3 p = saturate(rgb) * 32.0h;
    uint3 lo = min(uint3(p), uint3(31u));
    half3 f = p - half3(lo);
    half a = f.r, b = f.g, c = f.b;
    uint3 da = uint3(1u, 0u, 0u), db = uint3(0u, 1u, 0u), dc = uint3(0u, 0u, 1u);

    bool swap = a < b;
    half t = a; uint3 d = da;
    a = select(a, b, swap); da = select(da, db, swap);
    b = select(b, t, swap); db = select(db, d, swap);

    swap = b < c; t = b; d = db;
    b = select(b, c, swap); db = select(db, dc, swap);
    c = select(c, t, swap); dc = select(dc, d, swap);

    swap = a < b; t = a; d = da;
    a = select(a, b, swap); da = select(da, db, swap);
    b = select(b, t, swap); db = select(db, d, swap);

    half3 v0 = lut.read(lo).rgb;
    half3 v1 = lut.read(lo + da).rgb;
    half3 v2 = lut.read(lo + da + db).rgb;
    half3 v3 = lut.read(lo + uint3(1u)).rgb;
    return v0 + a * (v1 - v0) + b * (v2 - v1) + c * (v3 - v2);
}

static inline half applyInverseLTM(half yFull, half3 pyrB, constant FrameUniforms& uniforms) {
    half muBase = pyrB.r;
    half sigmaMad = pyrB.g * 0.25h;
    half linApprox = clamp(approxSignalToLinear3(half3(yFull)).r, 0.0h, 16.0h);
    half yPerc = sqrt(linApprox * 0.0625h);
    half gateFloor = smoothstep(half(uniforms.noiseFloorY), half(uniforms.noiseFloorY) + 0.08h, muBase);
    half edgeRatio = abs(yPerc - muBase) / max(sigmaMad + 0.025h, 0.025h);
    half er2 = edgeRatio * edgeRatio;
    half flatTop = 1.0h / (1.0h + er2 * er2);
    // Both detail and base are in sqrt(scene-linear / 16), never mix signal Y.
    half detail = yPerc - muBase;
    half corrected = max(0.0h, yPerc - detail * half(clamp(uniforms.invLtmStrength, 0.0f, 1.0f) * 0.48f) * gateFloor * flatTop);
    // Apply only the modulation delta: a flat field keeps its original code,
    // including clipped highlights where the perceptual mapping saturates.
    half originalSignal = approxLinearToSignal3(half3(yPerc * yPerc * 16.0h)).r;
    half correctedSignal = approxLinearToSignal3(half3(corrected * corrected * 16.0h)).r;
    return saturate(yFull + (correctedSignal - originalSignal));
}

static inline float3 pass1SampleLinearRGB(
    texture2d<float, access::sample> texCamY,
    texture2d<float, access::sample> texCamUV,
    sampler s,
    float2 uv,
    constant FrameUniforms& uniforms,
    bool photoP3,
    bool s9VLog)
{
    const float2 uvC = uv + (kChromaSampleTopLeft ? uniforms.chromaPhaseOffset : float2(0.0f));
    half yFull = decodeLumaFull(texCamY.sample(s, uv).r);
    half2 chroma = decodeChromaCentered(texCamUV.sample(s, uvC).rg);
    half3 rgbCam;
    if (kBaseplateMode != 1u) {
        rgbCam = half3(
            yFull + 1.4746h * chroma.y,
            yFull - 0.164553h * chroma.x - 0.571353h * chroma.y,
            yFull + 1.8814h * chroma.x);
    } else {
        rgbCam = half3(
            yFull + 1.5748h * chroma.y,
            yFull - 0.187324h * chroma.x - 0.468124h * chroma.y,
            yFull + 1.8556h * chroma.x);
    }
    rgbCam = saturate(rgbCam);
    if (photoP3) {
        float3 srgbCode = float3(rgbCam);
        return select(
            pow((max(srgbCode, 0.0f) + 0.055f) * (1.0f / 1.055f), 2.4f),
            srgbCode * (1.0f / 12.92f),
            srgbCode <= 0.04045f);
    }
    if (s9VLog) {
        const int activeTier = (kBaseplateMode == 2u) ? TIER_S_APPLE_LOG_10BIT : TIER_A_HLG_10BIT;
        return (activeTier == TIER_S_APPLE_LOG_10BIT)
            ? decode_tier_s_apple_log(float3(rgbCam))
            : decode_tier_a_hlg_to_aligned_linear_bt2020(float3(rgbCam));
    }
    return float3(approxSignalToLinear3(rgbCam));
}

static inline float3 pass1SampleCA(
    float2 uvTap,
    texture2d<float, access::sample> texCamY,
    texture2d<float, access::sample> texCamUV,
    sampler s,
    float2 uvMin,
    float2 uvMax,
    float2 ca,
    constant FrameUniforms& uniforms,
    constant LensOpticsUniforms& lensOptics,
    bool photoP3,
    bool s9VLog)
{
    float2 clamped = clamp(uvTap, uvMin, uvMax);
    if (lensOptics.lateralCA <= 0.0f) {
        return pass1SampleLinearRGB(texCamY, texCamUV, s, clamped, uniforms, photoP3, s9VLog);
    }
    float2 uvR = clamp(clamped + ca, uvMin, uvMax);
    float2 uvB = clamp(clamped - ca, uvMin, uvMax);
    float3 rS = pass1SampleLinearRGB(texCamY, texCamUV, s, uvR, uniforms, photoP3, s9VLog);
    float3 gS = pass1SampleLinearRGB(texCamY, texCamUV, s, clamped, uniforms, photoP3, s9VLog);
    float3 bS = pass1SampleLinearRGB(texCamY, texCamUV, s, uvB, uniforms, photoP3, s9VLog);
    return float3(rS.r, gS.g, bS.b);
}

static inline float3 pass1ApplyLensStage1(
    float3 rgbLin,
    texture2d<float, access::sample> texCamY,
    texture2d<float, access::sample> texCamUV,
    sampler s,
    float2 uv,
    float2 uvMin,
    float2 uvMax,
    float3 lumaWeights,
    constant FrameUniforms& uniforms,
    constant LensOpticsUniforms& lensOptics,
    bool photoP3,
    bool s9VLog)
{
    if (!lens_optics_active(lensOptics)) {
        return rgbLin;
    }
    const LensRadialFrame frame = lens_radial_frame(uv, lensOptics.aspect);
    if (frame.r <= 0.22f || (lensOptics.lateralCA <= 0.0f && lensOptics.swirlStrength <= 0.0f)) {
        return rgbLin;
    }
    const float2 ca = lens_ca_uv_offset(frame.e_r, frame.r, lensOptics);
    const float2 swirl = lens_swirl_uv_step(frame.e_t, frame.r, lensOptics);
    if (lensOptics.swirlStrength <= 0.0f) {
        return pass1SampleCA(uv, texCamY, texCamUV, s, uvMin, uvMax, ca, uniforms, lensOptics, photoP3, s9VLog);
    }
    float3 taps[5];
    for (int k = -2; k <= 2; ++k) {
        taps[k + 2] = pass1SampleCA(uv + swirl * float(k), texCamY, texCamUV, s, uvMin, uvMax, ca, uniforms, lensOptics, photoP3, s9VLog);
    }
    return lens_compose_swirl(taps, lumaWeights, lensOptics);
}

static inline float vignetteFactor(float2 uvGate, float gateAspect, constant FrameUniforms& uniforms) {
    float2 d = (uvGate - 0.5f) * float2(gateAspect, 1.0f) * 0.85f;
    float cos2 = 1.0f / (1.0f + dot(d, d));
    return mix(1.0f, cos2 * cos2, clamp(uniforms.vignetteStrength, 0.0f, 1.0f));
}

static inline half halationAmount(half hEnergy, half damp, constant FrameUniforms& uniforms) {
    return hEnergy * half(uniforms.halationStrength) * damp * 0.62h;
}

static inline void writeRecordingValues(
    float yNorm, float2 uvAvg, half3 rgbPreview, uint2 gid, bool writesPreview,
    texture2d<float, access::write> texOutY, texture2d<float, access::write> texOutUV,
    texture2d<half, access::write> texPreview1080, uint2 outSize, float codeDither)
{
    if (gid.x < outSize.x && gid.y < outSize.y) {
        if (!recordingOutput8Bit()) {
            uint y10 = uint(clamp(round(float(yNorm) * 876.0f + 64.0f + codeDither), 64.0f, 940.0f));
            texOutY.write(float4(float(y10 << 6) / 65535.0f, 0.0f, 0.0f, 1.0f), gid);
        } else {
            uint y8 = uint(clamp(round(yNorm * 219.0f + 16.0f + codeDither), 16.0f, 235.0f));
            texOutY.write(float4(float(y8) / 255.0f, 0.0f, 0.0f, 1.0f), gid);
        }

        const bool preview1080p = outSize.x == 1920u && outSize.y == 1080u;
        if (((gid.x | gid.y) & 1u) == 0u) {
            uint2 halfGid = gid >> 1;
            if (!recordingOutput8Bit()) {
                uint2 uv10 = uint2(clamp(round(float2(uvAvg) * 896.0f + 512.0f + codeDither), 64.0f, 960.0f));
                texOutUV.write(float4(float2(uv10 << 6) / 65535.0f, 0.0f, 1.0f), halfGid);
            } else {
                uint2 uv8 = uint2(clamp(round(uvAvg * 224.0f + 128.0f + codeDither), 16.0f, 240.0f));
                texOutUV.write(float4(float2(uv8) / 255.0f, 0.0f, 1.0f), halfGid);
            }
            if (writesPreview && !preview1080p) {
                texPreview1080.write(half4(rgbPreview, 1.0h), halfGid);
            }
        }
        if (writesPreview && preview1080p) {
            texPreview1080.write(half4(rgbPreview, 1.0h), gid);
        }
    }
}

static inline void writeRecordingPixel(
    half3 rgbMaster, half3 rgbPreview, uint2 gid, bool writesPreview, bool encodeBT1886,
    texture2d<float, access::write> texOutY, texture2d<float, access::write> texOutUV,
    texture2d<half, access::write> texPreview1080, uint2 outSize, float codeDither) {
    // Keep conversion, matrix, quad reduction and quantization in float through
    // r16Unorm packing. Both 8/10-bit real recording use the same SDR transfer.
    float3 signal = recordingSignal(rgbMaster, encodeBT1886);
    float2 uv = recordingUV(signal);
    uv += quad_shuffle_xor(uv, 1); uv += quad_shuffle_xor(uv, 2); uv *= 0.25f;
    const bool preview1080p = outSize.x == 1920u && outSize.y == 1080u;
    if (writesPreview && !preview1080p) {
        rgbPreview += quad_shuffle_xor(rgbPreview, 1);
        rgbPreview += quad_shuffle_xor(rgbPreview, 2); rgbPreview *= 0.25h;
    }
    writeRecordingValues(recordingY(signal), uv, rgbPreview, gid, writesPreview, texOutY, texOutUV, texPreview1080, outSize, codeDither);
}

kernel void pass1MainOptical(
    texture2d<float, access::sample> texCamY        [[texture(0)]],
    texture2d<float, access::sample> texCamUV       [[texture(1)]],
    texture3d<half, access::read>    texLut         [[texture(2)]],
    texture3d<half, access::sample>  texVLogLut     [[texture(9)]],
    texture2d<half, access::sample>  texPyr0B       [[texture(3)]],
    texture2d<half, access::sample>  texPyr0C       [[texture(4)]],
    texture2d<half, access::sample>  texBlueNoise   [[texture(5)]],
    texture2d<half, access::write>   texPreview1080 [[texture(6)]],
    texture2d<half, access::sample>  texFilmGrain   [[texture(10)]],
    texture2d_array<half, access::sample> texLutGrain [[texture(12)]],
    texture2d<float, access::write>  texOutY        [[texture(7)]],
    texture2d<float, access::write>  texOutUV       [[texture(8)]],
    texture2d<half, access::sample>  texChromaHistCurr [[texture(11)]],
    texture2d<half, access::sample>  texDiffHalo    [[texture(13)]],
    texture2d<half, access::sample>  texDiffVeil    [[texture(14)]],
    texture2d<half, access::sample>  texLensStreak  [[texture(15)]],
    constant FrameUniforms&          uniforms       [[buffer(0)]],
    constant OpticalFilterUniforms&  opticalFilters [[buffer(1)]],
    constant LensOpticsUniforms&     lensOptics     [[buffer(2)]],
    uint2                            grid           [[thread_position_in_grid]],
    uint2                            group          [[threadgroup_position_in_grid]],
    uint                             quad           [[quadgroup_index_in_threadgroup]],
    uint                             lane           [[thread_index_in_quadgroup]])
{
    // Give each actual hardware quad its own logical 2x2 pixels. Never assume
    // thread_position_in_grid neighbours share a quad (the M0 test disproved it).
    // Fifteen quads per pair of rows cover valid (1...30) columns; the last
    // quad owns both apron columns. Thus preview quads still cover true 2x2
    // pixels, despite the 30-pixel output stride.
    uint camW = texCamY.get_width();
    uint camH = texCamY.get_height();
    uint2 outSize;
    if (kPipelineWorkMode == 0u) {
        outSize = uint2(texPreview1080.get_width(), texPreview1080.get_height());
    } else {
        outSize = uint2(texOutY.get_width(), texOutY.get_height());
    }
    uint2 local = m3LeftLocal(quad, lane);
    uint2 gid = kPipelineWorkMode == 0u ? grid : (kOutputChromaLeft ?
        m3LeftGid(group, local, outSize) :
        group * 16u + uint2((quad % 8u) * 2u + (lane & 1u), (quad / 8u) * 2u + (lane >> 1u)));
    if (kPipelineWorkMode == 0u && (gid.x >= outSize.x || gid.y >= outSize.y)) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler noiseRepeat(coord::normalized, address::repeat, filter::nearest);
    constexpr sampler grainRepeatLinear(coord::normalized, address::repeat, filter::linear);

    const bool sourceMatchesOutput = (camW == outSize.x && camH == outSize.y);
    float2 uvY;
    float2 uvC;
    float2 uvNorm;
    if (kPipelineWorkMode == 0u || !sourceMatchesOutput) {
        // IDLE preview or oversampled recording (e.g. 4K capture -> 1080p encode):
        // normalized UV hits exact 2x2 box-filter centers for 4K -> 1080p.
        uvNorm = (float2(gid) + 0.5f) / float2(float(outSize.x), float(outSize.y));
        uvY = uvNorm;
        uvC = uvNorm + (kChromaSampleTopLeft ? uniforms.chromaPhaseOffset : float2(0.0f));
    } else {
        // 1:1 RECORDING: exact source pixel coordinates
        uvY = (float2(gid) + 0.5f) * uniforms.invSource4KSize;
        uvC = uvY + (kChromaSampleTopLeft ? uniforms.chromaPhaseOffset : float2(0.0f));
        uvNorm = uvY;
    }

    // Read 1:1 directly when capture matches output; sample box center when downsampling.
    half yFull = decodeLumaFull((kPipelineWorkMode == 0u || !sourceMatchesOutput)
        ? texCamY.sample(linearClamp, uvY).r : texCamY.read(gid).r);

    // 1. High-Frequency Radial 4-Tap Rotated-Grid Desharp (Tier-A HLG only; Apple Log bypass)
    const bool allowPass1Desharp = true;
    if (allowPass1Desharp && !kSeriousThermal1Tap && uniforms.desharpStrength > 0.0f) {
        float2 centered = uvNorm - 0.5f;
        float r = length(centered);
        float tapScale = (0.65f + 0.75f * r) * uniforms.focalLengthNormScale
            * min(1.0f, min(float(camW) / 3840.0f, float(camH) / 2160.0f));
        float2 d1 = float2(0.8944f, 0.4472f) * uniforms.invSource4KSize * tapScale;
        float2 d2 = float2(-0.4472f, 0.8944f) * uniforms.invSource4KSize * tapScale;
        half yBlur = (decodeLumaFull(texCamY.sample(linearClamp, uvY + d1).r) +
                      decodeLumaFull(texCamY.sample(linearClamp, uvY - d1).r) +
                      decodeLumaFull(texCamY.sample(linearClamp, uvY + d2).r) +
                      decodeLumaFull(texCamY.sample(linearClamp, uvY - d2).r)) * 0.25h;
        half hp = yFull - yBlur;
        yFull = saturate(yFull - hp * half(clamp(uniforms.desharpStrength, 0.0f, 1.0f) * 0.75f));
    }

    half3 pyrB = texPyr0B.sample(linearClamp, uvNorm).rgb;
    half2 pyrC = texPyr0C.sample(linearClamp, uvNorm).rg;
    half halC  = pyrC.r;
    const float pyrMMid = float(pyrB.r * pyrB.r * 16.0h);

    half2 chroma = decodeChromaCentered(texCamUV.sample(linearClamp, uvC).rg);
    if (uniforms.chromaTnrStrength > 0.0f) {
        half4 tnr = texChromaHistCurr.sample(linearClamp, uvC);
        const float darkLo = (kBaseplateMode == 2u) ? 0.14f : 0.12f;
        const float darkHi = (kBaseplateMode == 2u) ? 0.30f : 0.28f;
        float darkMask = 1.0f - smoothstep(darkLo, darkHi, float(yFull));
        float edgeMask = 1.0f - smoothstep(0.025f, 0.075f, float(tnr.a));

        half2 chromaTnr = decodeChromaCentered(float2(tnr.gb));
        float lumaDiff   = abs(float(yFull) - float(tnr.r));
        float chromaDiff = length(float2(chroma - chromaTnr));
        float bilateral  = (1.0f - smoothstep(0.02f, 0.06f, lumaDiff))
                         * (1.0f - smoothstep(0.03f, 0.08f, chromaDiff));

        chroma = mix(chroma, chromaTnr,
                     half(darkMask * edgeMask * bilateral * uniforms.chromaTnrStrength * 0.85f));
    }
    half3 rgbCam;
    if (uniforms.shadowLiftParam <= 1e-6f) {
        if (uniforms.invLtmStrength > 0.0f) yFull = applyInverseLTM(yFull, pyrB, uniforms);
        if (kBaseplateMode != 1u) {
            rgbCam = half3(
                yFull + 1.4746h * chroma.y,
                yFull - 0.164553h * chroma.x - 0.571353h * chroma.y,
                yFull + 1.8814h * chroma.x);
        } else {
            rgbCam = half3(
                yFull + 1.5748h * chroma.y,
                yFull - 0.187324h * chroma.x - 0.468124h * chroma.y,
                yFull + 1.8556h * chroma.x);
        }
        rgbCam = saturate(rgbCam);
    } else {
        half3 rgbEncoded;
        if (kBaseplateMode != 1u) {
            rgbEncoded = half3(
                yFull + 1.4746h * chroma.y,
                yFull - 0.164553h * chroma.x - 0.571353h * chroma.y,
                yFull + 1.8814h * chroma.x);
        } else {
            rgbEncoded = half3(
                yFull + 1.5748h * chroma.y,
                yFull - 0.187324h * chroma.x - 0.468124h * chroma.y,
                yFull + 1.8556h * chroma.x);
        }
        rgbEncoded = saturate(rgbEncoded);

        half yPerc = sqrt(clamp(approxSceneLinear(yFull), 0.0h, 16.0h) * 0.0625h);
        half3 lumaWeights = (kBaseplateMode == 1u) ? half3(0.2126h, 0.7152h, 0.0722h)
                                                    : half3(0.2627h, 0.6780h, 0.0593h);
        half yEnc = dot(rgbEncoded, lumaWeights);
        half subBlackWeight = smoothstep(half(uniforms.noiseFloorY) * 0.10h,
                                         half(uniforms.noiseFloorY) * 0.28h,
                                         yPerc);
        rgbEncoded = mix(half3(yEnc), rgbEncoded, subBlackWeight);

        half shadowMask = (1.0h - smoothstep(0.035h, 0.175h, yPerc)) * subBlackWeight;
        half liftParam  = half(uniforms.shadowLiftParam);

        if (kBaseplateMode == 2u) {
            if (yPerc > 1e-4h) {
                half wToe        = smoothstep(0.151h, 0.34h, yEnc);
                half deltaP      = liftParam * shadowMask * wToe;
                half3 chromaDiff = rgbEncoded - half3(yEnc);
                half chromaComp  = 1.0h + deltaP * (1.6h * (1.0h - wToe));
                rgbEncoded = clamp(half3(yEnc + deltaP) + chromaDiff * chromaComp, half3(0.0h), half3(1.0h));
            }
        } else {
            rgbEncoded = min(rgbEncoded + rgbEncoded * (liftParam * shadowMask), half3(1.0h));
        }

        yFull = dot(rgbEncoded, lumaWeights);
        if (uniforms.invLtmStrength > 0.0f) {
            half yAdj = applyInverseLTM(yFull, pyrB, uniforms);
            rgbEncoded += half3(yAdj - yFull);
            yFull = yAdj;
        }
        rgbCam = rgbEncoded;
    }

    const bool s9VLogRealtimeLut = is_function_constant_defined(kS9VLogRealtimeLut) && kS9VLogRealtimeLut;
    half3 rgbClean;

    float2 gateSize = max(uniforms.cropGateMaxUV - uniforms.cropGateMinUV, float2(1e-6f));
    float2 uvGate = (uvNorm - uniforms.cropGateMinUV) / gateSize;
    float gateAspect = uniforms.vignetteAspect * (gateSize.x / gateSize.y);

    // 4. S9 realtime: decode once to scene-linear BT.2020, optical edits, then V-Log LUT.
    if (s9VLogRealtimeLut && !isPhotoPreviewP3()) {
        const int activeTier = (kBaseplateMode == 2u) ? TIER_S_APPLE_LOG_10BIT : TIER_A_HLG_10BIT;
        float3 sceneLin = (activeTier == TIER_S_APPLE_LOG_10BIT)
            ? decode_tier_s_apple_log(float3(rgbCam))
            : decode_tier_a_hlg_to_aligned_linear_bt2020(float3(rgbCam));
        const float2 nightOptics = unpack_s9_night_optics(uniforms.m6Reserved0);
        sceneLin = apply_s9_soft_black_toe(sceneLin, nightOptics.y);
        const float fMax = (activeTier == TIER_A_HLG_10BIT) ? 0.00015f : 0.00005f;
        const float isoGate = clamp(nightOptics.y / fMax, 0.0f, 1.0f);
        const float linearMuY = float(pyrB.r * pyrB.r * 16.0h);
        sceneLin = apply_s9_dual_illuminant_dark_wb(sceneLin, linearMuY, nightOptics.x, isoGate);
        sceneLin = pass1ApplyLensStage1(
            sceneLin, texCamY, texCamUV, linearClamp, uvNorm,
            uniforms.cropGateMinUV, uniforms.cropGateMaxUV,
            float3(0.2627f, 0.6780f, 0.0593f), uniforms, lensOptics, false, true);
        if (uniforms.vignetteStrength > 0.0f) {
            sceneLin *= vignetteFactor(uvGate, gateAspect, uniforms);
        }
        float gndGainS9 = 1.0f;
        if (optical_filters_active(opticalFilters)) {
            const float3 rgbHalo = float3(texDiffHalo.sample(linearClamp, uvNorm).rgb);
            const float3 rgbVeil = float3(texDiffVeil.sample(linearClamp, uvNorm).rgb);
            sceneLin = optical_apply_filters_linear(
                sceneLin, float3(0.2627f, 0.6780f, 0.0593f),
                pyrMMid, rgbHalo, rgbVeil, uvNorm, opticalFilters, gndGainS9);
        }
        if (lens_optics_active(lensOptics)) {
            const float3 rgbHalo = float3(texDiffHalo.sample(linearClamp, uvNorm).rgb);
            const float3 rgbVeil = float3(texDiffVeil.sample(linearClamp, uvNorm).rgb);
            const float3 rgbStreak = float3(texLensStreak.sample(linearClamp, uvNorm).rgb);
            sceneLin = lens_apply_optics_linear(
                sceneLin, float3(0.2627f, 0.6780f, 0.0593f),
                pyrMMid, rgbHalo, rgbVeil, rgbStreak, uvNorm, lensOptics);
        }
        if (uniforms.halationStrength > 0.0f) {
            half hEnergy = max(pyrB.b * 0.35h + halC * 0.65h, 0.0h);
            half damp = fast::exp2(-half(uniforms.halationDampRate) * yFull * yFull);
            half hAmt = halationAmount(hEnergy, damp, uniforms) * half(gndGainS9);
            sceneLin += float3(float(hAmt), float(hAmt) * 0.28f, 0.0f);
        }
        rgbClean = half3(render_s9_vlog_lut_from_scene_linear_bt2020(
            sceneLin, texVLogLut, linearClamp));
    } else if (isPhotoPreviewP3()) {
    // PHOTO preview: sRGB Display P3, hue-preserving 0.18 inverse S, Apple Log LUT.
    // VIDEO keeps the pre-LUT cos^4 vignette locked to (uvNorm - 0.5).
        float3 srgbCode = float3(rgbCam);
        float3 rgbDispP3 = select(
            pow((max(srgbCode, 0.0f) + 0.055f) * (1.0f / 1.055f), 2.4f),
            srgbCode * (1.0f / 12.92f),
            srgbCode <= 0.04045f);
        if (uniforms.vignetteStrength > 0.0f) {
            rgbDispP3 *= vignetteFactor(uvGate, gateAspect, uniforms);
        }
        float yDisp = dot(rgbDispP3, float3(0.2290f, 0.6917f, 0.0793f));
        float ySafe = max(yDisp, 0.002f);
        float yFlat = 0.18f * pow(ySafe * (1.0f / 0.18f), 0.82f);
        float3 rgbFlatP3 = rgbDispP3 * (yFlat / ySafe);
        rgbFlatP3 = pass1ApplyLensStage1(
            rgbFlatP3, texCamY, texCamUV, linearClamp, uvNorm,
            uniforms.cropGateMinUV, uniforms.cropGateMaxUV,
            float3(0.2290f, 0.6917f, 0.0793f), uniforms, lensOptics, true, false);
        float gndGainP3 = 1.0f;
        if (optical_filters_active(opticalFilters)) {
            const float3 rgbHalo = float3(texDiffHalo.sample(linearClamp, uvNorm).rgb);
            const float3 rgbVeil = float3(texDiffVeil.sample(linearClamp, uvNorm).rgb);
            rgbFlatP3 = optical_apply_filters_linear(
                rgbFlatP3, float3(0.2290f, 0.6917f, 0.0793f),
                pyrMMid, rgbHalo, rgbVeil, uvNorm, opticalFilters, gndGainP3);
        }
        if (lens_optics_active(lensOptics)) {
            const float3 rgbHalo = float3(texDiffHalo.sample(linearClamp, uvNorm).rgb);
            const float3 rgbVeil = float3(texDiffVeil.sample(linearClamp, uvNorm).rgb);
            const float3 rgbStreak = float3(texLensStreak.sample(linearClamp, uvNorm).rgb);
            rgbFlatP3 = lens_apply_optics_linear(
                rgbFlatP3, float3(0.2290f, 0.6917f, 0.0793f),
                pyrMMid, rgbHalo, rgbVeil, rgbStreak, uvNorm, lensOptics);
        }
        if (uniforms.halationStrength > 0.0f) {
            half hEnergy = max(pyrB.b * 0.35h + halC * 0.65h, 0.0h);
            half damp = fast::exp2(-half(uniforms.halationDampRate) * yFull * yFull);
            half hAmt = halationAmount(hEnergy, damp, uniforms) * half(gndGainP3);
            rgbFlatP3 += float3(float(hAmt), float(hAmt) * 0.28f, 0.0f);
        }
        float3 rgbScene2020 = float3(
            dot(rgbFlatP3, float3( 0.753833f, 0.198597f, 0.047570f)),
            dot(rgbFlatP3, float3( 0.045744f, 0.941777f, 0.012479f)),
            dot(rgbFlatP3, float3(-0.001210f, 0.017602f, 0.983609f)));
        constexpr float R0 = -0.05641088f;
        constexpr float Rt = 0.01000000f;
        float3 r = clamp(rgbScene2020, R0, 12.0f);
        float3 toeVal = 47.28711236f * (r - R0) * (r - R0);
        float3 logVal = 0.08550479f * log2(max(r + 0.00964052f, 1e-6f)) + 0.69336945f;
        float3 outEnc = select(logVal, toeVal, r < Rt);
        outEnc = select(outEnc, float3(0.0f), r <= R0);
        rgbCam = half3(clamp(outEnc, 0.0f, 1.0f));
        rgbClean = sampleTetrahedral33(texLut, rgbCam);
    } else if (!isPhotoPreviewP3()
               && (uniforms.vignetteStrength > 0.0f || uniforms.halationStrength > 0.0f
                   || optical_filters_active(opticalFilters)
                   || lens_optics_active(lensOptics))) {
        half3 linCam = approxSignalToLinear3(rgbCam);
        if (uniforms.vignetteStrength > 0.0f) {
            linCam *= half(vignetteFactor(uvGate, gateAspect, uniforms));
        }
        float3 linCamF = float3(linCam);
        const float3 legacyLuma = (kBaseplateMode == 1u)
            ? float3(0.2126f, 0.7152f, 0.0722f)
            : float3(0.2627f, 0.6780f, 0.0593f);
        linCamF = pass1ApplyLensStage1(
            linCamF, texCamY, texCamUV, linearClamp, uvNorm,
            uniforms.cropGateMinUV, uniforms.cropGateMaxUV,
            legacyLuma, uniforms, lensOptics, false, false);
        float gndGainLegacy = 1.0f;
        if (optical_filters_active(opticalFilters)) {
            const float3 rgbHalo = float3(texDiffHalo.sample(linearClamp, uvNorm).rgb);
            const float3 rgbVeil = float3(texDiffVeil.sample(linearClamp, uvNorm).rgb);
            linCamF = optical_apply_filters_linear(
                linCamF, legacyLuma,
                pyrMMid, rgbHalo, rgbVeil, uvNorm, opticalFilters, gndGainLegacy);
        }
        if (lens_optics_active(lensOptics)) {
            const float3 rgbHalo = float3(texDiffHalo.sample(linearClamp, uvNorm).rgb);
            const float3 rgbVeil = float3(texDiffVeil.sample(linearClamp, uvNorm).rgb);
            const float3 rgbStreak = float3(texLensStreak.sample(linearClamp, uvNorm).rgb);
            linCamF = lens_apply_optics_linear(
                linCamF, legacyLuma,
                pyrMMid, rgbHalo, rgbVeil, rgbStreak, uvNorm, lensOptics);
        }
        if (uniforms.halationStrength > 0.0f) {
            half hEnergy = max(pyrB.b * 0.35h + halC * 0.65h, 0.0h);
            half damp = fast::exp2(-half(uniforms.halationDampRate) * yFull * yFull);
            half hAmt = halationAmount(hEnergy, damp, uniforms) * half(gndGainLegacy);
            linCamF += float3(float(hAmt), float(hAmt) * 0.28f, 0.0f);
        }
        rgbCam = approxLinearToSignal3(half3(linCamF));
        rgbClean = sampleTetrahedral33(texLut, rgbCam);
    } else {
        rgbClean = sampleTetrahedral33(texLut, rgbCam);
    }

    // 6. LUT brightness grain (16×512² atlas) decoupled from blue-noise quantizer TPDF
    float2 grainRes = float2(float(outSize.x), float(outSize.y));
    float2 noiseUV = uvGate * (grainRes / 64.0f) + uniforms.grainPhaseOffset;
    half grainDelta = 0.0h;
    if (uniforms.grainSigma > 0.0f) {
        float yClean = saturate(dot(float3(rgbClean), float3(0.2126f, 0.7152f, 0.0722f)));
        const bool lutGrainPath = is_function_constant_defined(kS9VLogRealtimeLut) && kS9VLogRealtimeLut && !isPhotoPreviewP3();
        if (lutGrainPath) {
            float delta = h65_lut_brightness_grain_delta(
                texLutGrain, grainRepeatLinear, uvGate, uniforms.vignetteAspect,
                float2(uniforms.grainPhaseOffset), uniforms.frameSequenceId, uniforms.grainSigma, yClean);
            grainDelta = half(delta);
        } else {
            float env = 4.0f * yClean * (1.0f - yClean);
            float2 grainUV = uvGate * (grainRes * (1.0f / 256.0f)) + float2(uniforms.grainPhaseOffset);
            float g = float(texFilmGrain.sample(grainRepeatLinear, grainUV).r) - 0.5f;
            grainDelta = half(g * uniforms.grainSigma * env);
        }
    }

    half3 rgbMaster = saturate(rgbClean + grainDelta);

    if (kPipelineWorkMode == 0u) {
        if (gid.x < outSize.x && gid.y < outSize.y) {
            texPreview1080.write(half4(rgbMaster, 1.0h), gid);
        }
        return;
    }

      half3 rgbPreview = saturate(rgbClean + grainDelta * half(uniforms.previewGrainCompGain));
    half bn1 = texBlueNoise.sample(noiseRepeat, noiseUV).r - 0.5h;
    half bn2 = texBlueNoise.sample(noiseRepeat, noiseUV + float2(0.37f, 0.73f)).r - 0.5h;
    float codeDither = (kPipelineWorkMode != 0u)
        ? 0.5f * float(bn1 + bn2) : 0.0f;
    threadgroup half2 tgCbCr[8][32];
    if (kOutputChromaLeft) {
        float3 signal = recordingSignal(rgbMaster, kRecordingBT1886);
        tgCbCr[local.y][local.x] = half2(recordingUV(signal));
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (kPipelineWorkMode == 1u && !(outSize.x == 1920u && outSize.y == 1080u)) {
            rgbPreview += quad_shuffle_xor(rgbPreview, 1);
            rgbPreview += quad_shuffle_xor(rgbPreview, 2); rgbPreview *= 0.25h;
        }
        // Apron never writes Y, UV or preview. Even global columns use two
        // rows of [1/4,1/2,1/4], centered at Left (0.0, 0.5).
        if (local.x >= 1u && local.x <= 30u) {
            float2 uv = m3LeftAverage(&tgCbCr[0][0], local);
            writeRecordingValues(recordingY(signal), uv, rgbPreview, gid, kPipelineWorkMode == 1u,
                texOutY, texOutUV, texPreview1080, outSize, codeDither);
        }
    } else {
        writeRecordingPixel(rgbMaster, rgbPreview, gid, kPipelineWorkMode == 1u, kRecordingBT1886, texOutY, texOutUV, texPreview1080, outSize, codeDither);
    }
}

// Uses the production float packer. Neutral grey means video code 512, not
// RGB 0.5 (which maps to code 502). CPU readback verifies complete planes.
kernel void m3Step2PackingFixture(texture2d<float,access::write> y [[texture(0)]],
    texture2d<float,access::write> uv [[texture(1)]],
    texture2d<half,access::write> preview [[texture(2)]], uint2 gid [[thread_position_in_grid]]) {
    uint band = min(2u, gid.x / 1280u);
    float code = band == 0u ? 64.0f : (band == 1u ? 512.0f : 940.0f);
    writeRecordingValues((code-64.0f)/876.0f, float2(0.0f), half3(0.0h), gid, false, y, uv, preview, uint2(3840u, 2160u), 0.0f);
}

kernel void m3Step2LeftFixture(texture2d<float,access::write> y [[texture(0)]],
    texture2d<float,access::write> uv [[texture(1)]], texture2d<half,access::write> preview [[texture(2)]],
    device atomic_uint* writes [[buffer(0)]], uint2 group [[threadgroup_position_in_grid]],
    uint quad [[quadgroup_index_in_threadgroup]], uint lane [[thread_index_in_quadgroup]]) {
    uint2 local = m3LeftLocal(quad,lane), gid = m3LeftGid(group,local, uint2(3840u, 2160u));
    threadgroup half2 tgCbCr[8][32];
    tgCbCr[local.y][local.x] = half2(float(int(gid.x % 17u)-8)*0.03125f, float(int(gid.y % 7u)-3)*0.0625f);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (local.x >= 1u && local.x <= 30u) {
        writeRecordingValues(0.0f, m3LeftAverage(&tgCbCr[0][0],local), half3(0.0h), gid, false, y, uv, preview, uint2(3840u, 2160u), 0.0f);
        atomic_fetch_add_explicit(&writes[gid.y*3840u+gid.x],1u,memory_order_relaxed);
    }
}

// Feed fixed colours directly into the same reduction, packing and writes as REC DualOut.
kernel void m0WriteQuadTestPattern(
    texture2d<float, access::write> texOutY        [[texture(0)]],
    texture2d<float, access::write> texOutUV       [[texture(1)]],
    texture2d<half, access::write>  texPreview1080 [[texture(2)]],
    uint2                          group          [[threadgroup_position_in_grid]],
    uint                           quad           [[quadgroup_index_in_threadgroup]],
    uint                           lane           [[thread_index_in_quadgroup]])
{
    uint2 gid = group * 16u + uint2((quad % 8u) * 2u + (lane & 1u), (quad / 8u) * 2u + (lane >> 1u));
    half3 rgb = half3(half((gid.x >= 15 ? 8u : 2u) + (gid.x & 1u)),
                     half((gid.y >= 17 ? 9u : 3u) + (gid.y & 1u)),
                     half(3u + ((gid.x / 2u + gid.y / 2u) & 3u) +
                          (gid.x & 1u) + (gid.y & 1u))) / 16.0h;
    half grain = (gid.x & 1u) == 0u ? -0.015625h : 0.015625h;
    writeRecordingPixel(rgb + grain, rgb + grain * 1.5h, gid, true, false, texOutY, texOutUV, texPreview1080, uint2(3840u, 2160u), 0.0f);
}

kernel void m0ReadQuadTestPattern(
    texture2d<float, access::read> texOutUV       [[texture(0)]],
    texture2d<float, access::read> texPreview1080 [[texture(1)]],
    device uint4*                 samples       [[buffer(0)]],
    constant uint&                maxRawUV      [[buffer(1)]],
    uint2                         gid           [[thread_position_in_grid]])
{
    uint index = gid.y * kM0QuadTileWidth + gid.x;
    samples[index * 2u] = uint4(uint2(round(texOutUV.read(gid).rg * float(maxRawUV))), 0u, 0u);
    samples[index * 2u + 1u] = uint4(round(texPreview1080.read(gid) * float4(1023.0f, 1023.0f, 1023.0f, 3.0f)));
}

// Samples a 16x16 grid (256 samples) across written 4K Y/UV mock encode planes to verify
// video-range bounds and strict 10-bit x420 low-6-bit zero alignment.
kernel void m0VerifyMockEncode(
    texture2d<float, access::read> texOutY   [[texture(0)]],
    texture2d<float, access::read> texOutUV  [[texture(1)]],
    device atomic_uint*            outAudit  [[buffer(0)]],
    uint                           lane      [[thread_position_in_grid]])
{
    if (lane >= 256u) return;
    uint gx = lane & 15u;
    uint gy = lane >> 4;
    uint2 py = uint2(gx * 240u + 120u, gy * 135u + 67u);
    uint2 puv = py >> 1;

    float yRaw = texOutY.read(py).r;
    float2 uvRaw = texOutUV.read(puv).rg;
    atomic_fetch_add_explicit(&outAudit[0], 1u, memory_order_relaxed);

    if (kBaseplateMode != 1u) {
        uint y16 = uint(round(yRaw * 65535.0f));
        uint2 uv16 = uint2(round(uvRaw * 65535.0f));
        if ((y16 & 0x3Fu) != 0u || (uv16.x & 0x3Fu) != 0u || (uv16.y & 0x3Fu) != 0u) {
            atomic_fetch_add_explicit(&outAudit[2], 1u, memory_order_relaxed);
        }
        uint y10 = y16 >> 6;
        uint2 uv10 = uv16 >> 6;
        if (y10 < 64u || y10 > 940u || uv10.x < 64u || uv10.x > 960u || uv10.y < 64u || uv10.y > 960u) {
            atomic_fetch_add_explicit(&outAudit[1], 1u, memory_order_relaxed);
        }
        if (y10 > 64u) {
            atomic_fetch_add_explicit(&outAudit[3], 1u, memory_order_relaxed);
        }
    } else {
        uint y8 = uint(round(yRaw * 255.0f));
        uint2 uv8 = uint2(round(uvRaw * 255.0f));
        if (y8 < 16u || y8 > 235u || uv8.x < 16u || uv8.x > 240u || uv8.y < 16u || uv8.y > 240u) {
            atomic_fetch_add_explicit(&outAudit[1], 1u, memory_order_relaxed);
        }
        if (y8 > 16u) {
            atomic_fetch_add_explicit(&outAudit[3], 1u, memory_order_relaxed);
        }
    }
}

// Diagnostic only: exercise the exact production LUT and inverse-LTM helpers.
kernel void m2Step4OpticalContract(
    texture3d<half, access::read> lut [[texture(0)]],
    device const float4* inputs [[buffer(0)]], device float4* outputs [[buffer(1)]],
    constant FrameUniforms& uniforms [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    if (i >= 256u) return;
    half3 rgb = half3(inputs[i].rgb);
    half y = half(inputs[i].a);
    half p = sqrt(clamp(approxSignalToLinear3(half3(y)).r, 0.0h, 16.0h) * 0.0625h);
    outputs[i] = float4(float3(sampleTetrahedral33(lut, rgb)), float(applyInverseLTM(y, half3(p, 0.0h, 0.0h), uniforms)));
}

kernel void m2Step4ReadPreview(texture2d<half, access::read> preview [[texture(0)]],
    device float4* samples [[buffer(0)]], uint i [[thread_position_in_grid]]) {
    if (i >= 256u) return;
    uint2 p = uint2((i & 15u) * 127u, (i >> 4u) * 71u);
    samples[i] = float4(preview.read(min(p, uint2(1919u, 1079u))));
}
