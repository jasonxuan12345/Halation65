#include "CommonUniforms.h"

constant bool kEnableDebugView [[function_constant(kFC_EnableDebugView)]];
constant uint kBaseplateMode   [[function_constant(kFC_BaseplateMode)]];

struct Pass2Vertex {
    float4 position [[position]];
    float2 uv;
};

vertex Pass2Vertex pass2Vertex(uint index [[vertex_id]]) {
    float2 p = float2((index << 1) & 2, index & 2);
    return {float4(p * 2.0f - 1.0f, 0.0f, 1.0f), float2(p.x, 1.0f - p.y)};
}

static inline float2 rotateQuadrantsUV(float2 uv, uint q) {
    uint qr = q & 3u;
    if (qr == 1u) return float2(uv.y, 1.0f - uv.x);
    if (qr == 2u) return float2(1.0f - uv.x, 1.0f - uv.y);
    if (qr == 3u) return float2(1.0f - uv.y, uv.x);
    return uv;
}

static inline half3 applyDisplayFinish(half3 color, float2 uvRot, constant FrameUniforms& uniforms) {
    if (uvRot.x < uniforms.cropGateMinUV.x || uvRot.x > uniforms.cropGateMaxUV.x ||
        uvRot.y < uniforms.cropGateMinUV.y || uvRot.y > uniforms.cropGateMaxUV.y) {
        return half3(0.0h);
    }
    half maxH = half(uniforms.maxEdrHeadroom);
    half peak = max3(color.r, color.g, color.b);
    if (peak > 0.85h && maxH < 2.0h) {
        half knee = 0.85h;
        half span = max(maxH - knee, 0.001h);
        half compressed = knee + span * tanh((peak - knee) / span);
        color *= (compressed / max(peak, 1e-4h));
    }
    color = min(color, half3(maxH));
    return saturate(color * half(uniforms.cinemaDimFactor));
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
    constant FrameUniforms&          uniforms       [[buffer(0)]])
{
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uvRot = rotateQuadrantsUV(in.uv, uniforms.rotationQuadrants);

    if (!kEnableDebugView || uniforms.debugViewMode == kDebugView_Normal) {
        half3 color = texPreview1080.sample(linearClamp, uvRot).rgb;
        return half4(applyDisplayFinish(color, uvRot, uniforms), 1.0h);
    }

    if (uniforms.debugViewMode == kDebugView_Stripes10Bit) {
        uint2 pixel = min(uint2(uvRot * float2(texCamY.get_width(), texCamY.get_height())),
                          uint2(texCamY.get_width() - 1u, texCamY.get_height() - 1u));
        float luma = texCamY.read(pixel).r;
        float yFull = (kBaseplateMode == 1u)
            ? saturate(luma * (255.0f / 219.0f) - (16.0f / 219.0f))
            : saturate(luma * (65535.0f / 56064.0f) - (4096.0f / 56064.0f));
        return half4(half3(half(fract(yFull * 64.0f))), 1.0h);
    }

    if (uniforms.debugViewMode == kDebugView_Pyr0A) {
        half3 p = texPyr0A.sample(linearClamp, uvRot).rgb;
        if (!all(isfinite(p))) return half4(1.0h, 0.0h, 1.0h, 1.0h);
        return half4(saturate(half3(p.r, p.g * 0.25h, p.b * 0.25h)), 1.0h);
    }

    if (uniforms.debugViewMode == kDebugView_Pyr0CHalation) {
        half h = texPyr0C.sample(linearClamp, uvRot).r;
        if (!isfinite(h)) return half4(1.0h, 0.0h, 1.0h, 1.0h);
        half v = saturate(h * 0.5h);
        return half4(v, v * v * 0.4h, 0.0h, 1.0h);
    }

    if (uniforms.debugViewMode == kDebugView_NanOverlay) {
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
    return half4(applyDisplayFinish(saturate(rgb), uvRot, uniforms), 1.0h);
}
