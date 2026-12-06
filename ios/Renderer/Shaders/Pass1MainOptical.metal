#include "CommonUniforms.h"
#include "M0QuadReduction.h"

constant uint kBaseplateMode      [[function_constant(kFC_BaseplateMode)]];
constant uint kPipelineWorkMode   [[function_constant(kFC_PipelineWorkMode)]];
constant bool kChromaSampleTopLeft [[function_constant(kFC_ChromaSampleTopLeft)]];
constant bool kRecordingBT1886 [[function_constant(kFC_RecordingBT1886)]];
constant bool kSeriousThermal1Tap [[function_constant(kFC_SeriousThermal1Tap)]];

// Optional specialization for the on-device differential benchmark only.
constant uint kProfileVariant [[function_constant(9)]];
static inline uint profileVariant() {
    return is_function_constant_defined(kProfileVariant) ? kProfileVariant : 0u;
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

static inline half3 sampleTetrahedral33TwoSample(texture3d<half, access::sample> lut, half3 rgb) {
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

    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float middle = float(b);
    float t01 = saturate((float(a) - middle) / max(1.0f - middle, 1e-6f));
    float t23 = saturate(float(c) / max(middle, 1e-6f));
    float3 origin = float3(lo) + 0.5f;
    half3 p01 = lut.sample(linearClamp, (origin + float3(da) * t01) / 33.0f).rgb;
    half3 p23 = lut.sample(linearClamp, (origin + float3(da + db) + float3(dc) * t23) / 33.0f).rgb;
    return mix(p01, p23, b);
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
    half corrected = max(0.0h, yPerc - detail * half(clamp(uniforms.invLtmStrength, 0.0f, 1.0f) * 0.25f) * gateFloor * flatTop);
    // Apply only the modulation delta: a flat field keeps its original code,
    // including clipped highlights where the perceptual mapping saturates.
    half originalSignal = approxLinearToSignal3(half3(yPerc * yPerc * 16.0h)).r;
    half correctedSignal = approxLinearToSignal3(half3(corrected * corrected * 16.0h)).r;
    return saturate(yFull + (correctedSignal - originalSignal));
}

// Same S-tier transfer and half-precision boundaries, evaluated as scalars.
static inline half profileAppleLogEncode(half linear) {
    float l = max(float(linear), 0.0f);
    float code = l < 0.01f
        ? 47.28711236f * (l + 0.05641088f) * (l + 0.05641088f)
        : 0.08550479f * fast::log2(max(l + 0.00964052f, 1e-6f)) + 0.69336945f;
    return saturate(half(code));
}

static inline half profileScalarInverseLTM(half yFull, half3 pyrB, constant FrameUniforms& u) {
    float c = clamp(float(yFull), 0.0f, 1.0f);
    float decoded = c < 0.2085553f
        ? -0.05641088f + sqrt(max(c, 0.0f) * (1.0f / 47.28711236f))
        : fast::exp2((c - 0.69336945f) * (1.0f / 0.08550479f)) - 0.00964052f;
    half lin = clamp(half(clamp(decoded, 0.0f, 64.0f)), 0.0h, 16.0h);
    half yPerc = sqrt(lin * 0.0625h);
    half gate = smoothstep(half(u.noiseFloorY), half(u.noiseFloorY) + 0.08h, pyrB.r);
    half detail = yPerc - pyrB.r;
    half edge = abs(detail) / max(pyrB.g * 0.25h + 0.025h, 0.025h);
    half edge2 = edge * edge;
    half flatTop = 1.0h / (1.0h + edge2 * edge2);
    half corrected = max(0.0h, yPerc - detail * half(clamp(u.invLtmStrength, 0.0f, 1.0f) * 0.25f) * gate * flatTop);
    half original = profileAppleLogEncode(yPerc * yPerc * 16.0h);
    return saturate(yFull + (profileAppleLogEncode(corrected * corrected * 16.0h) - original));
}

static inline void writeRecordingPixel(
    half3 rgbMaster, half3 rgbPreview, uint2 gid, bool writesPreview, bool encodeBT1886,
    texture2d<float, access::write> texOutY, texture2d<float, access::write> texOutUV,
    texture2d<half, access::write> texPreview1080)
{
    // Existing LUT/preview uses sRGB. Real Main10/ProRes recording uses the
    // common SDR BT.1886 reference (gamma 2.4), tagged 1-1-1; preview stays sRGB.
    if (encodeBT1886) {
        float3 signal = saturate(float3(rgbMaster));
        if ((profileVariant() == 5u || profileVariant() == 19u || profileVariant() == 20u)) {
            rgbMaster = half3(select((signal + 0.055f) / 1.055f,
                pow(signal / 12.92f, float3(1.0f / 2.4f)), signal <= 0.04045f));
        } else {
            float3 linear = select(pow((signal + 0.055f) / 1.055f, float3(2.4f)),
                                   signal / 12.92f, signal <= 0.04045f);
            rgbMaster = half3(pow(linear, float3(1.0f / 2.4f)));
        }
    }
    half yNorm = rgbMaster.r * 0.2126h + rgbMaster.g * 0.7152h + rgbMaster.b * 0.0722h;
    half2 uvAvg = half2(
        rgbMaster.r * -0.114572h + rgbMaster.g * -0.385428h + rgbMaster.b * 0.5h,
        rgbMaster.r *  0.5h      + rgbMaster.g * -0.454153h + rgbMaster.b * -0.045847h);
    uvAvg += quad_shuffle_xor(uvAvg, 1);
    uvAvg += quad_shuffle_xor(uvAvg, 2);
    uvAvg *= 0.25h;
    if (writesPreview) {
        rgbPreview += quad_shuffle_xor(rgbPreview, 1);
        rgbPreview += quad_shuffle_xor(rgbPreview, 2);
        rgbPreview *= 0.25h;
    }

    if (gid.x < 3840u && gid.y < 2160u) {
        if (kBaseplateMode != 1u) {
            uint y10 = uint(clamp(round(float(yNorm) * 876.0f + 64.0f), 64.0f, 940.0f));
            texOutY.write(float4(float(y10 << 6) / 65535.0f, 0.0f, 0.0f, 1.0f), gid);
        } else {
            uint y8 = uint(clamp(round(float(yNorm) * 219.0f + 16.0f), 16.0f, 235.0f));
            texOutY.write(float4(float(y8) / 255.0f, 0.0f, 0.0f, 1.0f), gid);
        }

        if (((gid.x | gid.y) & 1u) == 0u) {
            uint2 halfGid = gid >> 1;
            if (kBaseplateMode != 1u) {
                uint2 uv10 = uint2(clamp(round(float2(uvAvg) * 896.0f + 512.0f), 64.0f, 960.0f));
                texOutUV.write(float4(float2(uv10 << 6) / 65535.0f, 0.0f, 1.0f), halfGid);
            } else {
                uint2 uv8 = uint2(clamp(round(float2(uvAvg) * 224.0f + 128.0f), 16.0f, 240.0f));
                texOutUV.write(float4(float2(uv8) / 255.0f, 0.0f, 1.0f), halfGid);
            }
            if (writesPreview) {
                texPreview1080.write(half4(rgbPreview, 1.0h), halfGid);
            }
        }
    }
}

kernel void pass1MainOptical(
    texture2d<float, access::sample> texCamY        [[texture(0)]],
    texture2d<float, access::sample> texCamUV       [[texture(1)]],
    texture3d<half, access::read>    texLut         [[texture(2)]],
    texture2d<half, access::sample>  texPyr0B       [[texture(3)]],
    texture2d<half, access::sample>  texPyr0C       [[texture(4)]],
    texture2d<half, access::sample>  texBlueNoise   [[texture(5)]],
    texture2d<half, access::write>   texPreview1080 [[texture(6)]],
    texture2d<float, access::write>  texOutY        [[texture(7)]],
    texture2d<float, access::write>  texOutUV       [[texture(8)]],
    texture3d<half, access::sample> profileLut [[texture(9)]],
    texture2d<half, access::sample> profilePackedPyramid [[texture(10)]],
    texture2d<half, access::sample> profileDecodeCurve [[texture(11)]],
    texture2d<half, access::sample> profileEncodeCurve [[texture(12)]],
    texture2d<half, access::sample> profileHalfY [[texture(13)]],
    threadgroup half* profileTile [[threadgroup(0)]],
    constant FrameUniforms&          uniforms       [[buffer(0)]],
    uint2                            grid           [[thread_position_in_grid]],
    uint2                            group          [[threadgroup_position_in_grid]],
    uint                             localIndex [[thread_index_in_threadgroup]],
    uint                             quad           [[quadgroup_index_in_threadgroup]],
    uint                             lane           [[thread_index_in_quadgroup]])
{
    // Give each actual hardware quad its own logical 2x2 pixels. Never assume
    // thread_position_in_grid neighbours share a quad (the M0 test disproved it).
    uint width = profileVariant() == 2u ? 32u : (profileVariant() == 3u ? 64u : 16u);
    uint2 gid = kPipelineWorkMode == 0u ? grid : group * uint2(width, 256u / width) +
        uint2((quad % (width / 2u)) * 2u + (lane & 1u), (quad / (width / 2u)) * 2u + (lane >> 1u));
    if (kPipelineWorkMode == 0u && (gid.x >= 1920u || gid.y >= 1080u)) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler noiseRepeat(coord::normalized, address::repeat, filter::nearest);

    float2 uvY;
    float2 uvC;
    float2 uvNorm;
    if (kPipelineWorkMode == 0u) {
        // IDLE 1080p: Y uses 2x2 hardware box center, UV stays 1:1 with chroma phase offset
        uvY = (float2(gid) * 2.0f + 1.0f) * uniforms.invSource4KSize;
        uvC = (float2(gid) + 0.5f) * uniforms.invChromaSize +
              (kChromaSampleTopLeft ? uniforms.chromaPhaseOffset : float2(0.0f));
        uvNorm = (float2(gid) + 0.5f) * uniforms.invChromaSize;
    } else {
        // RECORDING 4K: 1:1 4K Y, phase-calibrated UV
        uvY = (float2(gid) + 0.5f) * uniforms.invSource4KSize;
        uvC = uvY + (kChromaSampleTopLeft ? uniforms.chromaPhaseOffset : float2(0.0f));
        uvNorm = uvY;
    }

    half yFull = decodeLumaFull((profileVariant() == 6u || profileVariant() == 19u || profileVariant() == 20u) ? texCamY.read(gid).r : (profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY)) : texCamY.sample(linearClamp, uvY)).r);

    if (profileVariant() == 12u) {
        threadgroup half* tile = profileTile;
        for (uint i = localIndex; i < 324u; i += 256u) {
            int2 pos = int2(group * 16u) + int2(i % 18u, i / 18u) - 1;
            tile[i] = decodeLumaFull(texCamY.read(uint2(clamp(pos, int2(0), int2(3839, 2159)))).r);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        uint2 local = gid - group * 16u + 1u;
        uint i = local.y * 18u + local.x;
        half blur = (tile[i-1u] + tile[i+1u] + tile[i-18u] + tile[i+18u]) * 0.25h;
        yFull = saturate(yFull - (yFull - blur) * half(clamp(uniforms.desharpStrength, 0.0f, 1.0f) * 0.45f));
    } else {
    // 1. High-Frequency Radial 4-Tap Rotated-Grid Desharp
    if (!kSeriousThermal1Tap && uniforms.desharpStrength > 0.0f) {
        float2 centered = uvNorm - 0.5f;
        float r = length(centered);
        float tapScale = (0.65f + 0.75f * r) * uniforms.focalLengthNormScale;
        float2 d1 = float2(0.8944f, 0.4472f) * uniforms.invSource4KSize * tapScale;
        float2 d2 = float2(-0.4472f, 0.8944f) * uniforms.invSource4KSize * tapScale;
        half yBlur;
        if (profileVariant() == 13u) {
            float raw = ((profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY + d1)) : texCamY.sample(linearClamp, uvY + d1)).r + (profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY - d1)) : texCamY.sample(linearClamp, uvY - d1)).r +
                         (profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY + d2)) : texCamY.sample(linearClamp, uvY + d2)).r + (profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY - d2)) : texCamY.sample(linearClamp, uvY - d2)).r) * 0.25f;
            yBlur = decodeLumaFull(raw);
        } else if (profileVariant() == 14u) {
            yBlur = (decodeLumaFull((profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY + d1)) : texCamY.sample(linearClamp, uvY + d1)).r) +
                     decodeLumaFull((profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY - d1)) : texCamY.sample(linearClamp, uvY - d1)).r)) * 0.5h;
        } else {
        yBlur = (decodeLumaFull((profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY + d1)) : texCamY.sample(linearClamp, uvY + d1)).r) +
                      decodeLumaFull((profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY - d1)) : texCamY.sample(linearClamp, uvY - d1)).r) +
                      decodeLumaFull((profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY + d2)) : texCamY.sample(linearClamp, uvY + d2)).r) +
                      decodeLumaFull((profileVariant() == 22u ? float4(profileHalfY.sample(linearClamp, uvY - d2)) : texCamY.sample(linearClamp, uvY - d2)).r)) * 0.25h;
        }
        half hp = yFull - yBlur;
        yFull = saturate(yFull - hp * half(clamp(uniforms.desharpStrength, 0.0f, 1.0f) * 0.45f));
    }

    }

    // 2. Mid-Frequency Perceptual 2nd-Order Butterworth Flat-Top Inverse LTM
    half4 packedPyramid = profileVariant() == 18u ? profilePackedPyramid.sample(linearClamp, uvNorm) : half4(0.0h);
    half3 pyrB = profileVariant() == 18u ? packedPyramid.rgb : texPyr0B.sample(linearClamp, uvNorm).rgb;
    half halC = profileVariant() == 18u ? packedPyramid.a : texPyr0C.sample(linearClamp, uvNorm).r;
    if (profileVariant() != 21u && uniforms.invLtmStrength > 0.0f) {
        yFull = profileVariant() == 7u && kBaseplateMode == 2u
            ? profileScalarInverseLTM(yFull, pyrB, uniforms) : applyInverseLTM(yFull, pyrB, uniforms);
    }

    // 3. YCbCr -> Camera RGB
    half2 chroma = decodeChromaCentered(texCamUV.sample(linearClamp, uvC).rg);
    half3 rgbCam;
    if (kBaseplateMode != 1u) {
        // BT.2020 YCbCr -> RGB
        rgbCam = half3(
            yFull + 1.4746h * chroma.y,
            yFull - 0.164553h * chroma.x - 0.571353h * chroma.y,
            yFull + 1.8814h * chroma.x);
    } else {
        // BT.709 YCbCr -> RGB
        rgbCam = half3(
            yFull + 1.5748h * chroma.y,
            yFull - 0.187324h * chroma.x - 0.468124h * chroma.y,
            yFull + 1.8556h * chroma.x);
    }
    rgbCam = saturate(rgbCam);

    // 4. Low-Frequency Pre-LUT cos^4(theta) Vignette (locked to 0.5, 0.5) & Dual-Kernel Halation
    if (profileVariant() != 15u && (uniforms.vignetteStrength > 0.0f || uniforms.halationStrength > 0.0f)) {
        half3 linCam;
        if (profileVariant() == 16u || profileVariant() == 17u || profileVariant() == 20u) {
            for (uint channel = 0; channel < 3; ++channel) {
                float c = float(rgbCam[channel]);
                float l;
                if (profileVariant() == 17u) l = float(profileDecodeCurve.sample(linearClamp, float2((c * 511.0f + 0.5f) / 512.0f, 0.5f)).r);
                else if (c < 0.2085553f) l = -0.05641088f + sqrt(max(c, 0.0f) / 47.28711236f);
                else l = fast::exp2((c - 0.69336945f) / 0.08550479f) - 0.00964052f;
                linCam[channel] = half(clamp(l, 0.0f, 64.0f));
            }
        } else linCam = approxSignalToLinear3(rgbCam);
        if (profileVariant() != 23u && uniforms.vignetteStrength > 0.0f) {
            float2 d = (uvNorm - 0.5f) * float2(uniforms.vignetteAspect, 1.0f) * 0.55f;
            float cos2 = 1.0f / (1.0f + dot(d, d));
            half vig = half(mix(1.0f, cos2 * cos2, clamp(uniforms.vignetteStrength, 0.0f, 1.0f)));
            linCam *= vig;
        }
        if (profileVariant() != 24u && uniforms.halationStrength > 0.0f) {
            half hEnergy = max(pyrB.b * 0.35h + halC * 0.65h, 0.0h);
            half damp = fast::exp2(-half(uniforms.halationDampRate) * yFull * yFull);
            half hAmt = hEnergy * half(uniforms.halationStrength) * damp * 0.35h;
            linCam += half3(hAmt, hAmt * 0.28h, 0.0h);
        }
        if (profileVariant() == 16u || profileVariant() == 17u || profileVariant() == 20u) {
            for (uint channel = 0; channel < 3; ++channel) {
                float l = max(float(linCam[channel]), 0.0f);
                if (profileVariant() == 17u) {
                    float coord = (sqrt(clamp(l / 64.0f, 0.0f, 1.0f)) * 511.0f + 0.5f) / 512.0f;
                    rgbCam[channel] = profileEncodeCurve.sample(linearClamp, float2(coord, 0.5f)).r;
                } else rgbCam[channel] = profileAppleLogEncode(half(l));
            }
        } else rgbCam = approxLinearToSignal3(linCam);
    }

    // 5. Branchless 33^3 Tetrahedral 3D LUT Lookup
    half3 rgbClean = (profileVariant() == 8u || profileVariant() == 10u || profileVariant() == 20u) ? sampleTetrahedral33TwoSample(profileLut, rgbCam)
        : profileVariant() == 11u ? profileLut.sample(linearClamp, (float3(rgbCam) * 64.0f + 0.5f) / 65.0f).rgb
        : profileVariant() == 4u ? profileLut.sample(linearClamp, (float3(rgbCam) * 32.0f + 0.5f) / 33.0f).rgb
                                         : sampleTetrahedral33(texLut, rgbCam);

    // 6. Gate-Anchored Blue-Noise Grain (or +/-0.5 LSB TPDF dither when grainSigma <= 0)
    float2 uvGate = (uvNorm - uniforms.cropGateMinUV) / max(uniforms.cropGateMaxUV - uniforms.cropGateMinUV, float2(1e-6f));
    float2 noiseUV = uvGate * float2(3840.0f / 64.0f, 2160.0f / 64.0f) + uniforms.grainPhaseOffset;
    half n1 = texBlueNoise.sample(noiseRepeat, noiseUV).r - 0.5h;
    half grainDelta;
    if (uniforms.grainSigma > 0.0f) {
        half lumaGate = 1.0h - saturate(abs(yFull - 0.45h) * 1.4h);
        grainDelta = n1 * half(uniforms.grainSigma) * (0.45h + 0.55h * lumaGate);
    } else {
        half n2 = texBlueNoise.sample(noiseRepeat, noiseUV + float2(0.37f, 0.73f)).r - 0.5h;
        float lsb = (kBaseplateMode != 1u) ? (0.5f / 1023.0f) : (0.5f / 255.0f);
        grainDelta = (n1 + n2) * half(lsb);
    }

    half3 rgbMaster = saturate(rgbClean + grainDelta);

    if (kPipelineWorkMode == 0u) {
        if (gid.x < 1920u && gid.y < 1080u) {
            texPreview1080.write(half4(rgbMaster, 1.0h), gid);
        }
        return;
    }

    half3 rgbPreview = saturate(rgbClean + grainDelta * half(uniforms.previewGrainCompGain));
    writeRecordingPixel(rgbMaster, rgbPreview, gid, kPipelineWorkMode == 1u, kRecordingBT1886, texOutY, texOutUV, texPreview1080);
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
    writeRecordingPixel(rgb + grain, rgb + grain * 1.5h, gid, true, false, texOutY, texOutUV, texPreview1080);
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

// A relative arithmetic-throughput probe. The data-dependent result is consumed by the host.
kernel void m2ProfileALU(device float *result [[buffer(0)]], constant uint &seed [[buffer(1)]],
                         uint tid [[thread_position_in_grid]]) {
    float4 x = float4(float(tid + seed) * 0.00001f) + float4(0.1f, 0.2f, 0.3f, 0.4f);
    for (uint i = 0; i < 192; ++i) x = fma(x.yzwx, float4(0.99991f, 0.99987f, 0.9998f, 0.9997f), x * 0.00013f);
    result[tid] = dot(x, float4(0.25f));
}

kernel void m2ProfileCompare(
    texture2d<float, access::read> baseY [[texture(0)]],
    texture2d<float, access::read> baseUV [[texture(1)]],
    texture2d<float, access::read> basePreview [[texture(2)]],
    texture2d<float, access::read> trialY [[texture(3)]],
    texture2d<float, access::read> trialUV [[texture(4)]],
    texture2d<float, access::read> trialPreview [[texture(5)]],
    device uint4 *out [[buffer(0)]],
    uint id [[thread_position_in_grid]])
{
    uint2 p = uint2((id * 997u) % 3840u, (id * 997u / 3840u + id * 53u) % 2160u);
    // Include all four corners explicitly.
    if (id < 4u) p = uint2((id & 1u) * 3839u, (id >> 1u) * 2159u);
    uint2 q = p >> 1;
    int y0 = int(round(baseY.read(p).r * 65535.0f));
    int y1 = int(round(trialY.read(p).r * 65535.0f));
    int2 c0 = int2(round(baseUV.read(q).rg * 65535.0f));
    int2 c1 = int2(round(trialUV.read(q).rg * 65535.0f));
    int3 r0 = int3(round(basePreview.read(q).rgb * 1023.0f));
    int3 r1 = int3(round(trialPreview.read(q).rgb * 1023.0f));
    uint3 d = uint3(abs(r0 - r1));
    bool packed = (y1 & 63) == 0 && all((c1 & 63) == int2(0)) &&
        y1 >= 64 * 64 && y1 <= 940 * 64 && all(c1 >= int2(64 * 64)) && all(c1 <= int2(960 * 64));
    out[id] = uint4(abs(y0 - y1), max(abs(c0.x - c1.x), abs(c0.y - c1.y)),
                   max(d.x, max(d.y, d.z)), packed ? 0u : 1u);
}


// Diagnostic preparation is timed within the frame for the packed pyramid.
// B is rg11b10Float in production, so this is an explicit resampling candidate.
kernel void m2PackPyramid(texture2d<half, access::read> b [[texture(0)]],
    texture2d<half, access::sample> c [[texture(1)]],
    texture2d<half, access::write> packed [[texture(2)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= 320u || p.y >= 180u) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    packed.write(half4(b.read(p).rgb, c.sample(linearClamp, (float2(p) + 0.5f) / float2(320,180)).r), p);
}

kernel void m2ConvertProfileLUT(texture3d<half, access::read> source [[texture(0)]],
    texture3d<half, access::write> target [[texture(1)]], uint3 p [[thread_position_in_grid]]) {
    uint size = target.get_width();
    if (any(p >= uint3(size))) return;
    half3 rgb = half3(float3(p) / float(size - 1u));
    target.write(half4(sampleTetrahedral33(source, rgb), 1.0h), p);
}

kernel void m2ProfileCurves(texture2d<half, access::write> decode [[texture(0)]],
    texture2d<half, access::write> encode [[texture(1)]], uint i [[thread_position_in_grid]]) {
    if (i >= 512u) return;
    float c = float(i) / 511.0f;
    float l = c < 0.2085553f ? -0.05641088f + sqrt(c / 47.28711236f)
        : fast::exp2((c - 0.69336945f) / 0.08550479f) - 0.00964052f;
    float e = 64.0f * c * c;
    float code = e < 0.01f ? 47.28711236f * (e + 0.05641088f) * (e + 0.05641088f)
        : 0.08550479f * fast::log2(e + 0.00964052f) + 0.69336945f;
    decode.write(half4(half(clamp(l,0.0f,64.0f))), uint2(i,0));
    encode.write(half4(saturate(half(code))), uint2(i,0));
}

kernel void m2ProfileBandwidth(device const uint4 *source [[buffer(0)]],
    device uint4 *target [[buffer(1)]], constant uint &offset [[buffer(2)]],
    uint i [[thread_position_in_grid]]) {
    target[offset + i] = source[offset + i];
}

kernel void m2ProfileALULong(device float *result [[buffer(0)]], constant uint &seed [[buffer(1)]],
                         uint tid [[thread_position_in_grid]]) {
    float4 x = float4(float(tid + seed) * 0.00001f) + float4(0.1f, 0.2f, 0.3f, 0.4f);
    for (uint i = 0; i < 576; ++i) x = fma(x.yzwx, float4(0.99991f, 0.99987f, 0.9998f, 0.9997f), x * 0.00013f);
    result[tid] = dot(x, float4(0.25f));
}

// Deterministic stress inputs, generated only after replay timing has finished.
kernel void m2ProfileFixture(texture2d<float, access::write> y [[texture(0)]],
    texture2d<float, access::write> uv [[texture(1)]], constant uint &kind [[buffer(0)]],
    uint2 p [[thread_position_in_grid]]) {
    if (p.x >= 3840u || p.y >= 2160u) return;
    float level;
    if (kind == 1u) level = float(p.x) / 3839.0f;
    else if (kind == 2u) level = ((p.x + p.y) & 1u) ? 1.0f : 0.0f;
    else if (kind == 3u) level = float((p.x / 16u + p.y / 16u) % 16u) / 15.0f;
    else {
        uint hash = (p.x + p.y * 3840u) * 1664525u + 1013904223u;
        hash ^= hash >> 16u;
        level = float(hash & 65535u) / 65535.0f;
    }
    uint code = uint(round(64.0f + 876.0f * level));
    y.write(float4(float(code << 6u) / 65535.0f), p);
    if (((p.x | p.y) & 1u) == 0u) {
        float2 color = kind == 3u ? float2(float((p.x / 64u) % 8u), float((p.y / 64u) % 8u)) / 7.0f : float2(0.5f);
        uint2 c = uint2(round(64.0f + 896.0f * color));
        uv.write(float4(float2(c << 6u) / 65535.0f, 0, 1), p >> 1u);
    }
}
