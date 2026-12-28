#include <metal_stdlib>
#include "CommonUniforms.h"
#include "OpticalFilters.h"
#include "S9SignalFrontend.h"
using namespace metal;

struct DiffusionPyramidUniforms {
    uint2 level0Size;
    float2 invLevelSize;
    float2 cropOriginUV;
    float2 cropSpanUV;
    uint diffusionType;
    uint useKarisH0ToH1;
    uint baseplateMode;
    float vignetteStrength;
    float vignetteAspect;
    float2 gateMinUV;
    float2 gateMaxUV;
};

static inline float diffusion_still_gain(float gRaw, float peakDisp, constant StillPhotoUniforms& u) {
    float gainHdr = 1.0f;
    if (u.hasInputGainMap > 0.5f) {
        if (u.inGainMapGamma < 0.0f) {
            float gLin = (gRaw <= 0.04045f) ? (gRaw / 12.92f) : pow((gRaw + 0.055f) / 1.055f, 2.4f);
            float hOrig = exp2(u.inGainMapMaxLog2);
            gainHdr = 1.0f + max(hOrig - 1.0f, 0.0f) * gLin;
        } else {
            float gNorm = pow(max(gRaw, 0.0f), max(u.inGainMapGamma, 0.1f));
            float log2Gain = mix(u.inGainMapMinLog2, u.inGainMapMaxLog2, gNorm);
            gainHdr = ((peakDisp + u.inOffsetSDR) * exp2(log2Gain) - u.inOffsetHDR) / max(peakDisp, 1e-3f);
            gainHdr = clamp(gainHdr, 1.0f, 10.0f);
        }
        float darkGate = smoothstep(0.02f, 0.08f, peakDisp);
        gainHdr = mix(1.0f, gainHdr, darkGate);
    }
    return gainHdr;
}

static inline float diffusion_soft_shoulder(float y) {
    float x = max(y, 0.0f);
    if (x <= 1.0f) {
        return x;
    }
    return 1.0f + (x - 1.0f) / (1.0f + 0.38f * (x - 1.0f));
}

static inline float diffusion_karis_w(float y) {
    return 1.0f / (1.0f + y);
}

static inline float3 diffusion_octave_weights(uint diffusionType) {
    if (diffusionType == 1u) {
        return float3(0.0f, 0.30f, 0.38f);
    }
    if (diffusionType == 2u) {
        return float3(0.18f, 0.40f, 0.42f);
    }
    if (diffusionType == 3u) {
        return float3(0.60f, 0.40f, 0.0f);
    }
    return float3(0.22f, 0.40f, 0.38f);
}

static inline float4 diffusion_jimenez13(
    texture2d<half, access::sample> src,
    sampler s,
    float2 uv,
    float2 invSrcSize,
    float karisCenterY)
{
    const float2 a = invSrcSize * 0.5f;
    const float2 b = invSrcSize * 1.5f;
    float4 sum = float4(0.0f);
    float wSum = 0.0f;
    const float wCorner = 0.125f;
    const float wEdge = 0.125f;
    const float wCenter = 0.25f;

    float4 taps[13];
    taps[0]  = float4(src.sample(s, uv));
    taps[1]  = float4(src.sample(s, uv + float2(-a.x, -a.y)));
    taps[2]  = float4(src.sample(s, uv + float2( a.x, -a.y)));
    taps[3]  = float4(src.sample(s, uv + float2(-a.x,  a.y)));
    taps[4]  = float4(src.sample(s, uv + float2( a.x,  a.y)));
    taps[5]  = float4(src.sample(s, uv + float2(-b.x,    0)));
    taps[6]  = float4(src.sample(s, uv + float2( b.x,    0)));
    taps[7]  = float4(src.sample(s, uv + float2(    0, -b.y)));
    taps[8]  = float4(src.sample(s, uv + float2(    0,  b.y)));
    taps[9]  = float4(src.sample(s, uv + float2(-a.x, -b.y)));
    taps[10] = float4(src.sample(s, uv + float2( a.x, -b.y)));
    taps[11] = float4(src.sample(s, uv + float2(-a.x,  b.y)));
    taps[12] = float4(src.sample(s, uv + float2( a.x,  b.y)));

    const float weights[13] = {
        wCenter, wCorner, wCorner, wCorner, wCorner,
        wEdge, wEdge, wEdge, wEdge,
        wCorner, wCorner, wCorner, wCorner
    };

    for (int i = 0; i < 13; ++i) {
        float w = weights[i];
        if (karisCenterY > 0.0f) {
            float y = dot(taps[i].rgb, float3(0.2627f, 0.6780f, 0.0593f));
            w *= diffusion_karis_w(y);
        }
        sum += taps[i] * w;
        wSum += w;
    }
    return sum / max(wSum, 1e-5f);
}

kernel void diffusionDownsample13Tap(
    texture2d<half, access::sample> srcTex [[texture(0)]],
    texture2d<half, access::write> dstTex [[texture(1)]],
    constant DiffusionPyramidUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint w = dstTex.get_width();
    const uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    constexpr sampler linClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    const float4 out = diffusion_jimenez13(
        srcTex, linClamp, uv, u.invLevelSize, u.useKarisH0ToH1 != 0u ? 1.0f : 0.0f);
    dstTex.write(half4(half3(out.rgb), 0.0h), gid);
}

kernel void diffusionUpsampleTent9Tap(
    texture2d<half, access::sample> srcTex [[texture(0)]],
    texture2d<half, access::write> dstTex [[texture(1)]],
    constant DiffusionPyramidUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint w = dstTex.get_width();
    const uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    constexpr sampler linClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    const float2 d = u.invLevelSize;
    const float4 c0 = float4(srcTex.sample(linClamp, uv));
    const float4 px = float4(srcTex.sample(linClamp, uv + float2(-d.x, -d.y)));
    const float4 nx = float4(srcTex.sample(linClamp, uv + float2( d.x, -d.y)));
    const float4 py = float4(srcTex.sample(linClamp, uv + float2(-d.x,  d.y)));
    const float4 pz = float4(srcTex.sample(linClamp, uv + float2( d.x,  d.y)));
    const float4 ex = float4(srcTex.sample(linClamp, uv + float2(-d.x, 0.0f)));
    const float4 fx = float4(srcTex.sample(linClamp, uv + float2( d.x, 0.0f)));
    const float4 ey = float4(srcTex.sample(linClamp, uv + float2(0.0f, -d.y)));
    const float4 fy = float4(srcTex.sample(linClamp, uv + float2(0.0f,  d.y)));
    const float3 out = (c0.rgb * 4.0f + px.rgb + nx.rgb + py.rgb + pz.rgb + ex.rgb + fx.rgb + ey.rgb + fy.rgb) * (1.0f / 12.0f);
    dstTex.write(half4(half3(out), 0.0h), gid);
}

kernel void diffusionExtractHalo(
    texture2d<half, access::read> l0Tex [[texture(0)]],
    texture2d<half, access::write> h0Tex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint w = h0Tex.get_width();
    const uint h = h0Tex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    const float3 rgb = float3(l0Tex.read(gid).rgb);
    const float yLin = dot(rgb, float3(0.2627f, 0.6780f, 0.0593f));
    const float knee = smoothstep(0.20f, 0.75f, yLin);
    h0Tex.write(half4(half3(rgb * knee), 0.0h), gid);
}

kernel void diffusionComposeHalo(
    texture2d<half, access::sample> h0 [[texture(0)]],
    texture2d<half, access::sample> h1 [[texture(1)]],
    texture2d<half, access::sample> h2 [[texture(2)]],
    texture2d<half, access::sample> h3 [[texture(3)]],
    texture2d<half, access::sample> h4 [[texture(4)]],
    texture2d<half, access::write> outHalo [[texture(5)]],
    constant DiffusionPyramidUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint w = outHalo.get_width();
    const uint h = outHalo.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    constexpr sampler linClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    const float3 wOct = diffusion_octave_weights(u.diffusionType);
    float3 acc = float3(0.0f);
    if (u.diffusionType == 0u) {
        acc += float3(h1.sample(linClamp, uv).rgb) * wOct.x;
        acc += float3(h2.sample(linClamp, uv).rgb) * wOct.y;
        acc += float3(h3.sample(linClamp, uv).rgb) * wOct.z;
    } else {
        acc += float3(h0.sample(linClamp, uv).rgb) * (u.diffusionType == 3u ? wOct.x : 0.0f);
        acc += float3(h1.sample(linClamp, uv).rgb) * (u.diffusionType == 1u ? wOct.x : (u.diffusionType == 3u ? wOct.y : wOct.x));
        acc += float3(h2.sample(linClamp, uv).rgb) * (u.diffusionType == 1u ? wOct.y : (u.diffusionType == 2u ? wOct.x : 0.0f));
        acc += float3(h3.sample(linClamp, uv).rgb) * (u.diffusionType == 1u ? wOct.z : (u.diffusionType == 2u ? wOct.y : 0.0f));
        acc += float3(h4.sample(linClamp, uv).rgb) * (u.diffusionType == 2u ? wOct.z : 0.0f);
    }
    outHalo.write(half4(half3(acc), 0.0h), gid);
}

struct AnamorphicStreakUniforms {
    float2 invLevelSize;
    float threshold;
    float attenuation;
    uint stride;
    uint applyThreshold;
    uint vertical;
    uint pad0;
};

static inline float3 lensAnamorphicStreakExtractIfNeeded(
    float3 rgb,
    uint applyThreshold,
    float threshold,
    float3 lumaW)
{
    if (applyThreshold == 0u) {
        return rgb;
    }
    const float y = max(dot(rgb, lumaW), 0.0f);
    const float knee = 0.15f;
    float soft = clamp(y - threshold + knee, 0.0f, 2.0f * knee);
    soft = (soft * soft) / (4.0f * knee + 1e-5f);
    const float contrib = max(y - threshold, soft) / max(y, 1e-4f);
    return rgb * contrib;
}

kernel void lensAnamorphicStreak1D(
    texture2d<half, access::sample> srcTex [[texture(0)]],
    texture2d<half, access::write> dstTex [[texture(1)]],
    constant AnamorphicStreakUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint w = dstTex.get_width();
    const uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    constexpr sampler linClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    const float2 dir = (u.vertical != 0u) ? float2(0.0f, 1.0f) : float2(1.0f, 0.0f);
    const float2 stepUV = dir * u.invLevelSize * float(max(u.stride, 1u));
    const float3 lumaW = float3(0.2627f, 0.6780f, 0.0593f);

    float3 acc = float3(0.0f);
    float wSum = 0.0f;
    for (int k = -3; k <= 3; ++k) {
        const float3 tap = lensAnamorphicStreakExtractIfNeeded(
            float3(srcTex.sample(linClamp, uv + stepUV * float(k)).rgb),
            u.applyThreshold, u.threshold, lumaW);
        const float wk = pow(max(u.attenuation, 1e-4f), abs(float(k)) * float(max(u.stride, 1u)));
        acc += tap * wk;
        wSum += wk;
    }
    dstTex.write(half4(half3(acc / max(wSum, 1e-5f)), 0.0h), gid);
}

static inline float diffusion_vignette(float2 uvGate, float aspect, float strength) {
    float2 d = (uvGate - 0.5f) * float2(aspect, 1.0f) * 0.85f;
    float r2 = dot(d, d);
    float cosTheta = rsqrt(1.0f + r2 * 0.35f);
    float vig = cosTheta * cosTheta * cosTheta * cosTheta;
    return mix(1.0f, vig, clamp(strength, 0.0f, 1.0f));
}

static inline float3 diffusion_video_scene_rgb(
    float yFull,
    half2 chroma,
    uint baseplateMode)
{
    float3 rgb;
    if (baseplateMode != 1u) {
        rgb = float3(
            yFull + 1.4746f * float(chroma.y),
            yFull - 0.164553f * float(chroma.x) - 0.571353f * float(chroma.y),
            yFull + 1.8814f * float(chroma.x));
    } else {
        rgb = float3(
            yFull + 1.5748f * float(chroma.y),
            yFull - 0.187324f * float(chroma.x) - 0.468124f * float(chroma.y),
            yFull + 1.8556f * float(chroma.x));
    }
  return max(rgb, 0.0f);
}

static inline float4 diffusionSeedVideoTap(
    float2 uvy,
    texture2d<float, access::sample> texCamY,
    texture2d<float, access::sample> texCamUV,
    sampler linClamp,
    uint baseplateMode)
{
    float yRaw = texCamY.sample(linClamp, uvy).r;
    float yDec = (baseplateMode == 1u)
        ? saturate(yRaw * (255.0f / 219.0f) - (16.0f / 219.0f))
        : saturate(yRaw * (65535.0f / 56064.0f) - (4096.0f / 56064.0f));
    half2 c = (baseplateMode == 1u)
        ? half2(texCamUV.sample(linClamp, uvy).rg * (255.0f / 224.0f) - (128.0f / 224.0f))
        : half2(texCamUV.sample(linClamp, uvy).rg * (65535.0f / 57344.0f) - (32768.0f / 57344.0f));
    float3 sig = diffusion_video_scene_rgb(yDec, c, baseplateMode);
    float3 lin = sig;
    if (baseplateMode == 2u) {
        lin = float3(decode_tier_s_apple_log(sig));
    } else if (baseplateMode == 0u) {
        lin = decode_tier_a_hlg_to_aligned_linear_bt2020(sig);
    } else {
        lin = select(pow((max(sig, 0.0f) + 0.055f) * (1.0f / 1.055f), 2.4f), sig * (1.0f / 12.92f), sig <= 0.04045f);
    }
    float yL = dot(lin, float3(0.2627f, 0.6780f, 0.0593f));
    return float4(lin, yL);
}

kernel void diffusionSeedVideo(
    texture2d<float, access::sample> texCamY [[texture(0)]],
    texture2d<float, access::sample> texCamUV [[texture(1)]],
    texture2d<half, access::write> l0Out [[texture(2)]],
    constant FrameUniforms& uniforms [[buffer(0)]],
    constant OpticalFilterUniforms& opticalFilters [[buffer(1)]],
    constant DiffusionPyramidUniforms& du [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint w = l0Out.get_width();
    const uint h = l0Out.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    constexpr sampler linClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    const float2 d = uniforms.invSource4KSize;

    float4 c  = diffusionSeedVideoTap(uv, texCamY, texCamUV, linClamp, du.baseplateMode);
    float4 n  = diffusionSeedVideoTap(uv + float2(0.0f, -d.y), texCamY, texCamUV, linClamp, du.baseplateMode);
    float4 s  = diffusionSeedVideoTap(uv + float2(0.0f,  d.y), texCamY, texCamUV, linClamp, du.baseplateMode);
    float4 wx = diffusionSeedVideoTap(uv + float2(-d.x, 0.0f), texCamY, texCamUV, linClamp, du.baseplateMode);
    float4 ex = diffusionSeedVideoTap(uv + float2( d.x, 0.0f), texCamY, texCamUV, linClamp, du.baseplateMode);
    float w0 = diffusion_karis_w(c.w);
    float w1 = diffusion_karis_w(n.w) + diffusion_karis_w(s.w) + diffusion_karis_w(wx.w) + diffusion_karis_w(ex.w);
    float3 rgb = (c.rgb * w0 + n.rgb + s.rgb + wx.rgb + ex.rgb) / max(w0 + w1, 1e-5f);

    float2 gateSize = max(uniforms.cropGateMaxUV - uniforms.cropGateMinUV, float2(1e-6f));
    float2 uvGate = (uv - uniforms.cropGateMinUV) / gateSize;
    rgb *= diffusion_vignette(uvGate, uniforms.vignetteAspect * (gateSize.x / gateSize.y), du.vignetteStrength);
    rgb *= optical_gnd_gain(uv, opticalFilters);

    const float yCap = dot(rgb, float3(0.2627f, 0.6780f, 0.0593f));
    rgb *= diffusion_soft_shoulder(yCap) / max(yCap, 1e-5f);
    l0Out.write(half4(half3(clamp(rgb, 0.0f, 2.6f)), 0.0h), gid);
}

static inline float3 diffusionSeedStill24MPLinearTap(
    float2 uv,
    texture2d<float, access::sample> texPhotoIn,
    texture2d<float, access::sample> texGainIn,
    sampler linClamp,
    constant StillPhotoUniforms& u)
{
    float3 disp = select(
        pow((max(texPhotoIn.sample(linClamp, uv).rgb, 0.0f) + 0.055f) * (1.0f / 1.055f), 2.4f),
        texPhotoIn.sample(linClamp, uv).rgb * (1.0f / 12.92f),
        texPhotoIn.sample(linClamp, uv).rgb <= 0.04045f);
    float peak = max3(disp.r, disp.g, disp.b);
    float gain = diffusion_still_gain(texGainIn.sample(linClamp, uv).r, peak, u);
    return disp * gain;
}

kernel void diffusionSeedStill24MP(
    texture2d<float, access::sample> texPhotoIn [[texture(0)]],
    texture2d<float, access::sample> texGainIn [[texture(1)]],
    texture2d<half, access::write> l0Out [[texture(2)]],
    constant StillPhotoUniforms& u [[buffer(0)]],
    constant OpticalFilterUniforms& opticalFilters [[buffer(1)]],
    constant DiffusionPyramidUniforms& du [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint w = l0Out.get_width();
    const uint h = l0Out.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    constexpr sampler linClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr float3 kLumaP3 = float3(0.2290f, 0.6917f, 0.0793f);
    const float2 gateUV = (float2(gid) + 0.5f) / float2(float(w), float(h));
    const float2 srcUV = u.cropOriginUV + gateUV * u.cropSpanUV;
    const float2 d = float2(u.opticalScale / float(u.srcWidth), u.opticalScale / float(u.srcHeight));

    float3 c = diffusionSeedStill24MPLinearTap(srcUV, texPhotoIn, texGainIn, linClamp, u);
    float3 n = diffusionSeedStill24MPLinearTap(srcUV + float2(0.0f, -d.y), texPhotoIn, texGainIn, linClamp, u);
    float3 s = diffusionSeedStill24MPLinearTap(srcUV + float2(0.0f,  d.y), texPhotoIn, texGainIn, linClamp, u);
    float3 wx = diffusionSeedStill24MPLinearTap(srcUV + float2(-d.x, 0.0f), texPhotoIn, texGainIn, linClamp, u);
    float3 ex = diffusionSeedStill24MPLinearTap(srcUV + float2( d.x, 0.0f), texPhotoIn, texGainIn, linClamp, u);
    float wC = diffusion_karis_w(dot(c, kLumaP3));
    float wS = diffusion_karis_w(dot(n, kLumaP3)) + diffusion_karis_w(dot(s, kLumaP3))
             + diffusion_karis_w(dot(wx, kLumaP3)) + diffusion_karis_w(dot(ex, kLumaP3));
    float3 rgb = (c * wC + n + s + wx + ex) / max(wC + wS, 1e-5f);

    float2 centered = gateUV - 0.5f;
    float2 aspectCentered = centered * float2(1.0f, float(u.outHeight) / float(u.outWidth));
    float r2 = dot(aspectCentered, aspectCentered) * 2.2f;
    float cosTheta = rsqrt(1.0f + r2 * 0.35f);
    rgb *= mix(1.0f, cosTheta * cosTheta * cosTheta * cosTheta, u.vignetteStrength);
    rgb *= optical_gnd_gain(gateUV, opticalFilters);

    float yCap = dot(rgb, kLumaP3);
    rgb *= diffusion_soft_shoulder(yCap) / max(yCap, 1e-5f);
    l0Out.write(half4(half3(clamp(rgb, 0.0f, 2.6f)), 0.0h), gid);
}

static inline float3 diffusionSeedS9LinearTap(
    float2 u,
    texture2d<half, access::read> linearTex,
    uint srcW,
    uint srcH)
{
    uint2 g = uint2(clamp(int2(u * float2(srcW, srcH)), int2(0), int2(srcW - 1, srcH - 1)));
    return float3(linearTex.read(g).rgb);
}

kernel void diffusionSeedS9Linear(
    texture2d<half, access::read> linearTex [[texture(0)]],
    texture2d<half, access::write> l0Out [[texture(1)]],
    constant OpticalFilterUniforms& opticalFilters [[buffer(0)]],
    constant DiffusionPyramidUniforms& du [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint srcW = linearTex.get_width();
    const uint srcH = linearTex.get_height();
    const uint w = l0Out.get_width();
    const uint h = l0Out.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    const float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    const uint2 srcGid = uint2(clamp(int2(uv * float2(srcW, srcH)), int2(0), int2(srcW - 1, srcH - 1)));
    const float2 srcD = float2(1.0f / float(srcW), 1.0f / float(srcH));

    float3 c = diffusionSeedS9LinearTap(uv, linearTex, srcW, srcH);
    float3 n = diffusionSeedS9LinearTap(uv + float2(0.0f, -srcD.y), linearTex, srcW, srcH);
    float3 s = diffusionSeedS9LinearTap(uv + float2(0.0f,  srcD.y), linearTex, srcW, srcH);
    float3 wx = diffusionSeedS9LinearTap(uv + float2(-srcD.x, 0.0f), linearTex, srcW, srcH);
    float3 ex = diffusionSeedS9LinearTap(uv + float2( srcD.x, 0.0f), linearTex, srcW, srcH);
    const float3 kLuma = float3(0.2627f, 0.6780f, 0.0593f);
    float wC = diffusion_karis_w(dot(c, kLuma));
    float wS = diffusion_karis_w(dot(n, kLuma)) + diffusion_karis_w(dot(s, kLuma))
             + diffusion_karis_w(dot(wx, kLuma)) + diffusion_karis_w(dot(ex, kLuma));
    float3 rgb = (c * wC + n + s + wx + ex) / max(wC + wS, 1e-5f);

    if (du.vignetteStrength > 0.0f) {
        float2 d = (uv - 0.5f) * float2(du.vignetteAspect, 1.0f) * 0.55f;
        float cos2 = 1.0f / (1.0f + dot(d, d));
        rgb *= mix(1.0f, cos2 * cos2, clamp(du.vignetteStrength, 0.0f, 1.0f));
    }
    rgb *= optical_gnd_gain(uv, opticalFilters);
    float yCap = dot(rgb, kLuma);
    rgb *= diffusion_soft_shoulder(yCap) / max(yCap, 1e-5f);
    (void)srcGid;
    l0Out.write(half4(half3(clamp(rgb, 0.0f, 2.6f)), 0.0h), gid);
}