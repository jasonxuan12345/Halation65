#include "CommonUniforms.h"
#include "M0QuadReduction.h"

constant uint kBaseplateMode      [[function_constant(kFC_BaseplateMode)]];
constant uint kPipelineWorkMode   [[function_constant(kFC_PipelineWorkMode)]];
constant bool kChromaSampleTopLeft [[function_constant(kFC_ChromaSampleTopLeft)]];
constant bool kRecordingBT1886 [[function_constant(kFC_RecordingBT1886)]];
constant bool kSeriousThermal1Tap [[function_constant(kFC_SeriousThermal1Tap)]];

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

static inline void writeRecordingPixel(
    half3 rgbMaster, half3 rgbPreview, uint2 gid, uint2 local, bool writesPreview, bool encodeBT1886,
    threadgroup half2* uvTile, threadgroup half3* previewTile,
    texture2d<float, access::write> texOutY, texture2d<float, access::write> texOutUV,
    texture2d<half, access::write> texPreview1080)
{
    // Existing LUT/preview uses sRGB. Real Main10/ProRes recording uses the
    // common SDR BT.1886 reference (gamma 2.4), tagged 1-1-1; preview stays sRGB.
    if (encodeBT1886) {
        float3 signal = saturate(float3(rgbMaster));
        float3 linear = select(pow((signal + 0.055f) / 1.055f, float3(2.4f)),
                               signal / 12.92f, signal <= 0.04045f);
        rgbMaster = half3(pow(linear, float3(1.0f / 2.4f)));
    }
    half yNorm = rgbMaster.r * 0.2126h + rgbMaster.g * 0.7152h + rgbMaster.b * 0.0722h;
    uint tileIndex = m0QuadTileIndex(local);
    uvTile[tileIndex] = half2(
        rgbMaster.r * -0.114572h + rgbMaster.g * -0.385428h + rgbMaster.b * 0.5h,
        rgbMaster.r *  0.5h      + rgbMaster.g * -0.454153h + rgbMaster.b * -0.045847h);
    if (writesPreview) {
        previewTile[tileIndex] = rgbPreview;
    }

    // All recording threads publish before any 2x2 block reads its neighbours.
    threadgroup_barrier(mem_flags::mem_threadgroup);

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
            half2 uvAvg = m0AverageQuad(uvTile, tileIndex);
            if (kBaseplateMode != 1u) {
                uint2 uv10 = uint2(clamp(round(float2(uvAvg) * 896.0f + 512.0f), 64.0f, 960.0f));
                texOutUV.write(float4(float2(uv10 << 6) / 65535.0f, 0.0f, 1.0f), halfGid);
            } else {
                uint2 uv8 = uint2(clamp(round(float2(uvAvg) * 224.0f + 128.0f), 16.0f, 240.0f));
                texOutUV.write(float4(float2(uv8) / 255.0f, 0.0f, 1.0f), halfGid);
            }
            if (writesPreview) {
                texPreview1080.write(half4(m0AverageQuad(previewTile, tileIndex), 1.0h), halfGid);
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
    constant FrameUniforms&          uniforms       [[buffer(0)]],
    uint2                            gid            [[thread_position_in_grid]],
    uint2                            local          [[thread_position_in_threadgroup]])
{
    threadgroup half2 uvTile[kM0QuadTilePixels];
    threadgroup half3 previewTile[kM0QuadTilePixels];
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

    half yFull = decodeLumaFull(texCamY.sample(linearClamp, uvY).r);

    // 1. High-Frequency Radial 4-Tap Rotated-Grid Desharp
    if (!kSeriousThermal1Tap && uniforms.desharpStrength > 0.0f) {
        float2 centered = uvNorm - 0.5f;
        float r = length(centered);
        float tapScale = (0.65f + 0.75f * r) * uniforms.focalLengthNormScale;
        float2 d1 = float2(0.8944f, 0.4472f) * uniforms.invSource4KSize * tapScale;
        float2 d2 = float2(-0.4472f, 0.8944f) * uniforms.invSource4KSize * tapScale;
        half yBlur = (decodeLumaFull(texCamY.sample(linearClamp, uvY + d1).r) +
                      decodeLumaFull(texCamY.sample(linearClamp, uvY - d1).r) +
                      decodeLumaFull(texCamY.sample(linearClamp, uvY + d2).r) +
                      decodeLumaFull(texCamY.sample(linearClamp, uvY - d2).r)) * 0.25h;
        half hp = yFull - yBlur;
        yFull = saturate(yFull - hp * half(clamp(uniforms.desharpStrength, 0.0f, 1.0f) * 0.45f));
    }

    // 2. Mid-Frequency Perceptual 2nd-Order Butterworth Flat-Top Inverse LTM
    half3 pyrB = texPyr0B.sample(linearClamp, uvNorm).rgb;
    half halC  = texPyr0C.sample(linearClamp, uvNorm).r;
    if (uniforms.invLtmStrength > 0.0f) {
        half muBase = pyrB.r;
        half sigmaMad = pyrB.g * 0.25h;
        half linApprox = clamp(approxSignalToLinear3(half3(yFull)).r, 0.0h, 16.0h);
        half yPerc = sqrt(linApprox * 0.0625h);
        half gateFloor = smoothstep(half(uniforms.noiseFloorY), half(uniforms.noiseFloorY) + 0.08h, muBase);
        half edgeRatio = abs(yPerc - muBase) / max(sigmaMad + 0.025h, 0.025h);
        half er2 = edgeRatio * edgeRatio;
        half flatTop = 1.0h / (1.0h + er2 * er2);
        half detail = yFull - muBase;
        yFull = saturate(yFull - detail * half(clamp(uniforms.invLtmStrength, 0.0f, 1.0f) * 0.25f) * gateFloor * flatTop);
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
    if (uniforms.vignetteStrength > 0.0f || uniforms.halationStrength > 0.0f) {
        half3 linCam = approxSignalToLinear3(rgbCam);
        if (uniforms.vignetteStrength > 0.0f) {
            float2 d = (uvNorm - 0.5f) * float2(uniforms.vignetteAspect, 1.0f) * 0.55f;
            float cos2 = 1.0f / (1.0f + dot(d, d));
            half vig = half(mix(1.0f, cos2 * cos2, clamp(uniforms.vignetteStrength, 0.0f, 1.0f)));
            linCam *= vig;
        }
        if (uniforms.halationStrength > 0.0f) {
            half hEnergy = max(pyrB.b * 0.35h + halC * 0.65h, 0.0h);
            half damp = fast::exp2(-half(uniforms.halationDampRate) * yFull * yFull);
            half hAmt = hEnergy * half(uniforms.halationStrength) * damp * 0.35h;
            linCam += half3(hAmt, hAmt * 0.28h, 0.0h);
        }
        rgbCam = approxLinearToSignal3(linCam);
    }

    // 5. Branchless 33^3 Tetrahedral 3D LUT Lookup
    half3 rgbClean = sampleTetrahedral33(texLut, rgbCam);

    // 6. Gate-Anchored Blue-Noise Grain (or +/-0.5 LSB TPDF dither when grainSigma <= 0)
    float2 noiseUV = uvNorm * float2(3840.0f / 64.0f, 2160.0f / 64.0f) + uniforms.grainPhaseOffset;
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
    writeRecordingPixel(rgbMaster, rgbPreview, gid, local, kPipelineWorkMode == 1u, kRecordingBT1886,
                        uvTile, previewTile, texOutY, texOutUV, texPreview1080);
}

// Feed fixed colours directly into the same reduction, packing and writes as REC DualOut.
kernel void m0WriteQuadTestPattern(
    texture2d<float, access::write> texOutY        [[texture(0)]],
    texture2d<float, access::write> texOutUV       [[texture(1)]],
    texture2d<half, access::write>  texPreview1080 [[texture(2)]],
    uint2                          gid            [[thread_position_in_grid]],
    uint2                          local          [[thread_position_in_threadgroup]])
{
    threadgroup half2 uvTile[kM0QuadTilePixels];
    threadgroup half3 previewTile[kM0QuadTilePixels];
    half3 rgb = half3(half((gid.x >= 15 ? 8u : 2u) + (gid.x & 1u)),
                     half((gid.y >= 17 ? 9u : 3u) + (gid.y & 1u)),
                     half(3u + ((gid.x / 2u + gid.y / 2u) & 3u) +
                          (gid.x & 1u) + (gid.y & 1u))) / 16.0h;
    half grain = (gid.x & 1u) == 0u ? -0.015625h : 0.015625h;
    writeRecordingPixel(rgb + grain, rgb + grain * 1.5h, gid, local, true, false,
                        uvTile, previewTile, texOutY, texOutUV, texPreview1080);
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
