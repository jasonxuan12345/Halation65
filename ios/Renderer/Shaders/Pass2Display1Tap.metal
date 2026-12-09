#include "CommonUniforms.h"
#include "SDRDisplayFinish.h"

constant bool kEnableDebugView [[function_constant(kFC_EnableDebugView)]];
constant uint kBaseplateMode   [[function_constant(kFC_BaseplateMode)]];
constant bool kEnableAssistLut [[function_constant(kFC_EnableAssistLut)]];
constant bool kDisplayExtendedRange [[function_constant(kFC_DisplayExtendedRange)]];

struct Pass2Vertex {
    float4 position [[position]];
    float2 uv;
};

vertex Pass2Vertex pass2Vertex(uint index [[vertex_id]]) {
    float2 p = float2((index << 1) & 2, index & 2);
    return {float4(p * 2.0f - 1.0f, 0.0f, 1.0f), float2(p.x, 1.0f - p.y)};
}

static inline float2 rotateQuadrantsUV(float2 uv, uint q) {
    if ((q & 4u) != 0u) { uv.x = 1.0f - uv.x; }
    uint qr = q & 3u;
    float2 p = select(uv, uv.yx, bool2((qr & 1u) != 0u));
    return select(p, 1.0f - p, bool2(qr == 2u || qr == 3u, qr == 1u || qr == 2u));
}

static inline half displayDither(uint2 pixel, uint sequence) {
    uint hash = pixel.x * 1973u + pixel.y * 9277u + sequence * 26699u;
    hash = (hash ^ (hash >> 16u)) * 2246822519u;
    uint other = (hash ^ (hash >> 13u)) * 3266489917u;
    // Two uniform variates: triangular, zero mean, bounded +/-0.5 of a 10-bit LSB.
    return ((half(hash & 1023u) - half(other & 1023u)) / 1023.0h) * (0.5h / 1023.0h);
}

static inline half3 applyDisplayFinish(half3 color, float2 uvRot, uint2 pixel,
                                      constant FrameUniforms& uniforms) {
    color = clamp(color, half3(0.0h), half3(32.0h));
    if (kDisplayExtendedRange) {
        color = select(color / 12.92h, pow((color + 0.055h) / 1.055h, half3(2.4h)), color > 0.04045h);
    }
    half maxH = clamp(half(uniforms.maxEdrHeadroom), 1.0h, 32.0h);
    half peak = max3(color.r, color.g, color.b);
    half knee = 0.85h;
    half span = max(maxH - knee, 0.001h);
    half compressed = min(peak, knee) + span * tanh(max(peak - knee, 0.0h) / span);
    // Blend in the shoulder continuously from headroom 2 to 1. A hard test at
    // maxH == 2 would jump for genuine >1 EDR highlights on the first ramp frame.
    half shoulder = saturate(2.0h - maxH);
    half mappedPeak = (1.0h - shoulder) * peak + shoulder * compressed;
    if (!kDisplayExtendedRange && maxH == 1.0h) {
        color = finishSDRSignal(color);
    } else {
        color *= mappedPeak / max(peak, 1e-4h);
        color = clamp(color, half3(0.0h), half3(maxH));
    }
    color = clamp(color * half(uniforms.cinemaDimFactor) + displayDither(pixel, uniforms.frameSequenceId),
                  half3(0.0h), half3(maxH));
    bool inside = all(uvRot >= uniforms.cropGateMinUV) && all(uvRot <= uniforms.cropGateMaxUV);
    // Mask after dither so XPAN bars remain exact OLED black.
    return select(half3(0.0h), color, inside);
}

fragment half4 pass2Fragment(
    Pass2Vertex                      in             [[stage_in]],
    texture2d<half, access::sample>  texPreview1080 [[texture(0)]],
    texture2d<float, access::sample> texCamY        [[texture(1)]],
    texture2d<half, access::sample>  texPyr0A       [[texture(2)]],
    texture2d<half, access::sample>  texPyr0B       [[texture(3)]],
    texture2d<half, access::sample>  texPyr0C       [[texture(4)]],
    texture2d<float, access::sample> texMockY       [[texture(5)]],
    texture2d<float, access::sample> texMockUV      [[texture(6)]],
    texture3d<half, access::sample>  texAssistLut   [[texture(7)]],
    constant FrameUniforms&          uniforms       [[buffer(0)]])
{
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uvRot = rotateQuadrantsUV(in.uv, uniforms.rotationQuadrants);
    const uint debugViewMode = as_type<uint>(uniforms.shadowLiftParam);

    if (!kEnableDebugView || debugViewMode == kDebugView_Normal) {
        half3 color = texPreview1080.sample(linearClamp, uvRot).rgb;
        if (kEnableAssistLut) {
            half3 uvLut = saturate(color) * (32.0h / 33.0h) + (0.5h / 33.0h);
            color = texAssistLut.sample(linearClamp, float3(uvLut)).rgb;
        }
        return half4(applyDisplayFinish(color, uvRot, uint2(in.position.xy), uniforms), 1.0h);
    }

    if (debugViewMode == kDebugView_Stripes10Bit) {
        uint2 pixel = min(uint2(uvRot * float2(texCamY.get_width(), texCamY.get_height())),
                          uint2(texCamY.get_width() - 1u, texCamY.get_height() - 1u));
        float luma = texCamY.read(pixel).r;
        float yFull = (kBaseplateMode == 1u)
            ? saturate(luma * (255.0f / 219.0f) - (16.0f / 219.0f))
            : saturate(luma * (65535.0f / 56064.0f) - (4096.0f / 56064.0f));
        return half4(half3(half(fract(yFull * 64.0f))), 1.0h);
    }

    if (debugViewMode == kDebugView_Pyr0A) {
        half3 p = texPyr0A.sample(linearClamp, uvRot).rgb;
        if (!all(isfinite(p))) return half4(1.0h, 0.0h, 1.0h, 1.0h);
        return half4(saturate(half3(p.r, p.g * 0.25h, p.b * 0.25h)), 1.0h);
    }

    if (debugViewMode == kDebugView_Pyr0CHalation) {
        half h = texPyr0C.sample(linearClamp, uvRot).r;
        if (!isfinite(h)) return half4(1.0h, 0.0h, 1.0h, 1.0h);
        half v = saturate(h * 0.5h);
        return half4(v, v * v * 0.4h, 0.0h, 1.0h);
    }

    if (debugViewMode == kDebugView_NanOverlay) {
        half3 preview = texPreview1080.sample(linearClamp, uvRot).rgb;
        half3 pA = texPyr0A.sample(linearClamp, uvRot).rgb;
        half3 pB = texPyr0B.sample(linearClamp, uvRot).rgb;
        half  pC = texPyr0C.sample(linearClamp, uvRot).r;
        bool bad = !all(isfinite(preview)) || !all(isfinite(pA)) || !all(isfinite(pB)) || !isfinite(pC) ||
                   any(pA < 0.0h) || any(pB < 0.0h) || (pC < 0.0h);
        if (bad) return half4(1.0h, 0.0h, 0.0h, 1.0h);
        return half4(saturate(preview) * 0.55h, 1.0h);
    }

    // kDebugView_MockEncodeReadback: read back written 4K Y/UV mock encode buffer (BT.709 video range)
    float yRaw = texMockY.sample(linearClamp, uvRot).r;
    float2 uvRaw = texMockUV.sample(linearClamp, uvRot).rg;
    half yFull = (kBaseplateMode == 1u)
        ? saturate(half(yRaw * (255.0f / 219.0f) - (16.0f / 219.0f)))
        : saturate(half(yRaw * (65535.0f / 56064.0f) - (4096.0f / 56064.0f)));
    half2 chroma = (kBaseplateMode == 1u)
        ? half2(uvRaw * (255.0f / 224.0f) - (128.0f / 224.0f))
        : half2(uvRaw * (65535.0f / 57344.0f) - (32768.0f / 57344.0f));
    half3 rgb = half3(
        yFull + 1.5748h * chroma.y,
        yFull - 0.187324h * chroma.x - 0.468124h * chroma.y,
        yFull + 1.8556h * chroma.x);
    return half4(applyDisplayFinish(saturate(rgb), uvRot, uint2(in.position.xy), uniforms), 1.0h);
}
