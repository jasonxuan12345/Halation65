#include <metal_stdlib>
#include "CommonUniforms.h"
#include "OpticalFilters.h"
#include "LensOptics.h"
using namespace metal;

inline float3 srgbToLinear3(float3 c) {
    float3 lo = c * (1.0f / 12.92f);
    float3 hi = pow((max(c, 0.0f) + 0.055f) * (1.0f / 1.055f), 2.4f);
    return select(hi, lo, c <= 0.04045f);
}

inline float3 linearToSrgb3(float3 l) {
    float3 x  = clamp(l, 0.0f, 1.0f);
    float3 lo = x * 12.92f;
    float3 hi = 1.055f * pow(x, 1.0f / 2.4f) - 0.055f;
    return select(hi, lo, x <= 0.0031308f);
}

inline half3 encodeLinear2020ToAppleLog(float3 rLin) {
    constexpr float R0    = -0.05641088f;
    constexpr float Rt    =  0.01000000f;
    constexpr float c     =  47.28711236f;
    constexpr float beta  =  0.00964052f;
    constexpr float gamma =  0.08550479f;
    constexpr float delta =  0.69336945f;

    float3 r = clamp(rLin, R0, 12.0f);
    float3 toeVal = c * (r - R0) * (r - R0);
    float3 logVal = gamma * log2(max(r + beta, 1e-6f)) + delta;
    float3 outEnc = select(logVal, toeVal, r < Rt);
    outEnc = select(outEnc, float3(0.0f), r <= R0);
    return half3(clamp(outEnc, 0.0f, 1.0f));
}

inline half3 sampleLut33Tetrahedral(texture3d<half, access::read> lutTex, half3 rgbIn) {
    half3 p   = clamp(rgbIn, half3(0.0h), half3(1.0h)) * 32.0h;
    uint3 i0  = min(uint3(p), uint3(31u));
    uint3 i1  = i0 + 1u;
    half3 f   = p - half3(i0);

    half fMax = max3(f.x, f.y, f.z);
    half fMin = min3(f.x, f.y, f.z);
    half fMid = (f.x + f.y + f.z) - fMax - fMin;

    bool xy = (f.x >= f.y), yz = (f.y >= f.z), zx = (f.z >= f.x);
    uint3 v1 = i0, v2 = i0;
    if (xy && !zx)       { v1.x = i1.x; v2.xy = (yz ? uint2(i1.x, i1.y) : uint2(i1.x, i0.y)); v2.z = (yz ? i0.z : i1.z); }
    else if (!xy && yz)  { v1.y = i1.y; v2.yz = (zx ? uint2(i1.y, i1.z) : uint2(i1.y, i0.z)); v2.x = (zx ? i0.x : i1.x); }
    else                 { v1.z = i1.z; v2.zx = (xy ? uint2(i1.z, i1.x) : uint2(i1.z, i0.x)); v2.y = (xy ? i0.y : i1.y); }

    half3 c000 = lutTex.read(i0).rgb;
    half3 cV1  = lutTex.read(v1).rgb;
    half3 cV2  = lutTex.read(v2).rgb;
    half3 c111 = lutTex.read(i1).rgb;

    return (1.0h - fMax) * c000 + (fMax - fMid) * cV1 + (fMid - fMin) * cV2 + fMin * c111;
}

static inline float stillInputGain(float gRaw, float peakDisp, constant StillPhotoUniforms& u) {
    float gainHdr = 1.0f;
    if (u.inGainMapGamma < 0.0f) {
        float gLin = (gRaw <= 0.04045f) ? (gRaw / 12.92f) : pow((gRaw + 0.055f) / 1.055f, 2.4f);
        float hOrig = exp2(u.inGainMapMaxLog2);
        gainHdr = 1.0f + max(hOrig - 1.0f, 0.0f) * gLin;
    } else {
        float gNorm    = pow(max(gRaw, 0.0f), max(u.inGainMapGamma, 0.1f));
        float log2Gain = mix(u.inGainMapMinLog2, u.inGainMapMaxLog2, gNorm);
        gainHdr = ((peakDisp + u.inOffsetSDR) * exp2(log2Gain) - u.inOffsetHDR) / max(peakDisp, 1e-3f);
        gainHdr = clamp(gainHdr, 1.0f, 10.0f);
    }
    float darkGate = smoothstep(0.02f, 0.08f, peakDisp);
    return mix(1.0f, gainHdr, darkGate);
}

static inline half karisHighlight(float yLin) {
    half e = max(half(yLin) - 0.85h, 0.0h);
    return e / (1.0h + 0.125h * e);
}

static inline float stillPhotoTapLuma(texture2d<float, access::sample> texPhotoIn,
                               texture2d<float, access::sample> texGainIn,
                               sampler linClamp, float2 uv, bool useGain,
                               constant StillPhotoUniforms& u) {
    constexpr float3 kLumaP3 = float3(0.2290f, 0.6917f, 0.0793f);
    float3 disp = srgbToLinear3(texPhotoIn.sample(linClamp, uv).rgb);
    float peak = max3(disp.r, disp.g, disp.b);
    float gain = useGain ? stillInputGain(texGainIn.sample(linClamp, uv).r, peak, u) : 1.0f;
    return dot(disp, kLumaP3) * gain;
}

static inline float3 stillPhotoLensSampleStill(
    float2 uvTap,
    texture2d<float, access::sample> texPhotoIn,
    texture2d<float, access::sample> texGainIn,
    sampler linClamp,
    float2 uvMin,
    float2 uvMax,
    float2 ca,
    constant StillPhotoUniforms& u,
    constant LensOpticsUniforms& lensOptics)
{
    float2 srcTap = clamp(uvTap, uvMin, uvMax);
    float3 disp = srgbToLinear3(texPhotoIn.sample(linClamp, srcTap).rgb);
    float peak = max3(disp.r, disp.g, disp.b);
    float gain = (u.hasInputGainMap > 0.5f)
        ? stillInputGain(texGainIn.sample(linClamp, srcTap).r, peak, u) : 1.0f;
    float3 rgb = disp * gain;
    if (lensOptics.lateralCA > 0.0f) {
        float2 uvR = clamp(srcTap + ca, uvMin, uvMax);
        float2 uvB = clamp(srcTap - ca, uvMin, uvMax);
        float3 dR = srgbToLinear3(texPhotoIn.sample(linClamp, uvR).rgb);
        float3 dB = srgbToLinear3(texPhotoIn.sample(linClamp, uvB).rgb);
        float gR = (u.hasInputGainMap > 0.5f)
            ? stillInputGain(texGainIn.sample(linClamp, uvR).r, max3(dR.r, dR.g, dR.b), u) : 1.0f;
        float gB = (u.hasInputGainMap > 0.5f)
            ? stillInputGain(texGainIn.sample(linClamp, uvB).r, max3(dB.r, dB.g, dB.b), u) : 1.0f;
        rgb = float3(dR.r * gR, rgb.g, dB.b * gB);
    }
    return rgb;
}

// 960x720 RG11B10. .b is Karis-weighted highlight energy in linear Display P3.
kernel void kernelStillPhotoPyr0A(
    texture2d<float, access::sample> texPhotoIn [[texture(0)]],
    texture2d<float, access::sample> texGainIn  [[texture(1)]],
    texture2d<half,  access::write>  texPyr0A   [[texture(2)]],
    constant StillPhotoUniforms&     u          [[buffer(0)]],
    uint2                            gid        [[thread_position_in_grid]])
{
    if (gid.x >= 960u || gid.y >= 720u) return;
    constexpr sampler linClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) * float2(1.0f / 960.0f, 1.0f / 720.0f);
    const float2 d = 2.0f / float2(float(texPhotoIn.get_width()), float(texPhotoIn.get_height()));
    const bool useGain = u.hasInputGainMap > 0.5f;

    float y0 = stillPhotoTapLuma(texPhotoIn, texGainIn, linClamp, uv, useGain, u);
    float y1 = stillPhotoTapLuma(texPhotoIn, texGainIn, linClamp, uv + float2(-d.x, -d.y), useGain, u);
    float y2 = stillPhotoTapLuma(texPhotoIn, texGainIn, linClamp, uv + float2( d.x, -d.y), useGain, u);
    float y3 = stillPhotoTapLuma(texPhotoIn, texGainIn, linClamp, uv + float2(-d.x,  d.y), useGain, u);
    float y4 = stillPhotoTapLuma(texPhotoIn, texGainIn, linClamp, uv + float2( d.x,  d.y), useGain, u);
    half hRaw = (karisHighlight(y0) + karisHighlight(y1) + karisHighlight(y2) + karisHighlight(y3) + karisHighlight(y4)) * 0.2h;
    half hEnergy = isfinite(hRaw) ? clamp(hRaw, 0.0h, 32.0h) : 0.0h;
    half yStore = isfinite(y0) ? clamp(half(y0), 0.0h, 32.0h) : 0.0h;
    texPyr0A.write(half4(yStore, 0.0h, hEnergy, 1.0h), gid);
}

kernel void kernelStillPhotoPyr0B(
    texture2d<half, access::sample> texPyr0A [[texture(0)]],
    texture2d<half, access::write>  texPyr0B [[texture(1)]],
    uint2                           gid      [[thread_position_in_grid]])
{
    if (gid.x >= 480u || gid.y >= 360u) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) * float2(1.0f / 480.0f, 1.0f / 360.0f);
    const float2 d = float2(1.0f / 960.0f, 1.0f / 720.0f);

    half3 c0 = texPyr0A.sample(linearClamp, uv).rgb;
    half3 c1 = texPyr0A.sample(linearClamp, uv + float2(-d.x, -d.y)).rgb;
    half3 c2 = texPyr0A.sample(linearClamp, uv + float2( d.x, -d.y)).rgb;
    half3 c3 = texPyr0A.sample(linearClamp, uv + float2(-d.x,  d.y)).rgb;
    half3 c4 = texPyr0A.sample(linearClamp, uv + float2( d.x,  d.y)).rgb;

    half3 out = (c0 * 2.0h + c1 + c2 + c3 + c4) * (1.0h / 6.0h);
    out = select(half3(0.0h), clamp(out, 0.0h, 32.0h), isfinite(out));
    texPyr0B.write(half4(out, 0.0h), gid);
}

kernel void kernelStillPhotoPyr0C(
    texture2d<half, access::sample> texPyr0B [[texture(0)]],
    texture2d<half, access::write>  texPyr0C [[texture(1)]],
    uint2                           gid      [[thread_position_in_grid]])
{
    if (gid.x >= 240u || gid.y >= 180u) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) * float2(1.0f / 240.0f, 1.0f / 180.0f);
    const float2 stepUV = float2(1.5f / 480.0f, 1.5f / 360.0f);

    half2 acc = texPyr0B.sample(linearClamp, uv).rb * 0.227027h;
    acc += texPyr0B.sample(linearClamp, uv + float2( stepUV.x,  0.0f)).rb * 0.121622h;
    acc += texPyr0B.sample(linearClamp, uv + float2(-stepUV.x,  0.0f)).rb * 0.121622h;
    acc += texPyr0B.sample(linearClamp, uv + float2( 0.0f,  stepUV.y)).rb * 0.121622h;
    acc += texPyr0B.sample(linearClamp, uv + float2( 0.0f, -stepUV.y)).rb * 0.121622h;
    acc += texPyr0B.sample(linearClamp, uv + float2( stepUV.x,  stepUV.y)).rb * 0.071622h;
    acc += texPyr0B.sample(linearClamp, uv + float2(-stepUV.x,  stepUV.y)).rb * 0.071622h;
    acc += texPyr0B.sample(linearClamp, uv + float2( stepUV.x, -stepUV.y)).rb * 0.071622h;
    acc += texPyr0B.sample(linearClamp, uv + float2(-stepUV.x, -stepUV.y)).rb * 0.071622h;

    half outH = isfinite(acc.y) ? clamp(acc.y, 0.0h, 32.0h) : 0.0h;
    half outWideMuY = isfinite(acc.x) ? clamp(acc.x, 0.0h, 32.0h) : 0.0h;
    texPyr0C.write(half4(outH, outWideMuY, 0.0h, 0.0h), gid);
}

kernel void kernelStillPhoto24MPDualOut(
    texture2d<float, access::sample> texPhotoIn   [[texture(0)]],
    texture2d<float, access::sample> texGainIn    [[texture(1)]],
    texture2d<half,  access::sample> texPyr0B     [[texture(2)]],
    texture2d<half,  access::sample> texPyr0C     [[texture(3)]],
    texture3d<half,  access::read>   texLut33     [[texture(4)]],
    texture2d<half,  access::sample> texBlueNoise [[texture(5)]],
    texture2d<half,  access::write>  texSdrOut    [[texture(6)]],
    texture2d<half,  access::write>  texGainOut   [[texture(7)]],
    texture2d<half,  access::sample> texDiffHalo [[texture(8)]],
    texture2d<half,  access::sample> texDiffVeil [[texture(9)]],
    texture2d<half,  access::sample> texLensStreak [[texture(10)]],
    constant StillPhotoUniforms&     u            [[buffer(0)]],
    constant OpticalFilterUniforms&  opticalFilters [[buffer(1)]],
    constant LensOpticsUniforms&     lensOptics   [[buffer(2)]],
    uint2                            group        [[threadgroup_position_in_grid]],
    uint                             quad         [[quadgroup_index_in_threadgroup]],
    uint                             lane         [[thread_index_in_quadgroup]])
{
    // Hardware quads are not thread_position_in_grid neighbours. Map each quad
    // onto a true 2x2 so quad_shuffle_xor(1/2) averages that pixel quad.
    uint2 gid = group * 16u + uint2((quad % 8u) * 2u + (lane & 1u), (quad / 8u) * 2u + (lane >> 1u));
    uint2 clampedGid = min(gid, uint2(u.outWidth - 1u, u.outHeight - 1u));
    float2 gateUV    = (float2(clampedGid) + 0.5f) / float2(float(u.outWidth), float(u.outHeight));
    float2 srcUV     = u.cropOriginUV + gateUV * u.cropSpanUV;

    constexpr sampler linClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler noiseWrap(coord::normalized, address::repeat, filter::linear);
    constexpr float3 kLumaP3 = float3(0.2290f, 0.6917f, 0.0793f);

    // 1. 线性域反 Deep Fusion 尺度自适应去白边 (按亮度比例缩放，杜绝 sRGB 域伪色)
    float2 d = float2(u.opticalScale / float(u.srcWidth), u.opticalScale / float(u.srcHeight));
    float3 cLinC = srgbToLinear3(texPhotoIn.sample(linClamp, srcUV).rgb);
    float3 cLinN = srgbToLinear3(texPhotoIn.sample(linClamp, srcUV + float2(0.0f, -d.y)).rgb);
    float3 cLinS = srgbToLinear3(texPhotoIn.sample(linClamp, srcUV + float2(0.0f,  d.y)).rgb);
    float3 cLinW = srgbToLinear3(texPhotoIn.sample(linClamp, srcUV + float2(-d.x, 0.0f)).rgb);
    float3 cLinE = srgbToLinear3(texPhotoIn.sample(linClamp, srcUV + float2( d.x, 0.0f)).rgb);

    float yC   = dot(cLinC, kLumaP3);
    float yAvg = 0.25f * dot(cLinN + cLinS + cLinW + cLinE, kLumaP3);
    float lap  = yC - yAvg;
    float overshoot = max(abs(lap) - 0.020f, 0.0f) * sign(lap);
    float2 centered = gateUV - 0.5f;
    float edgeMask  = smoothstep(0.18f, 0.88f, dot(centered, centered) * 2.0f);
    float lumaDelta = -u.deDeepFusionDering * overshoot - 0.18f * edgeMask * lap;
    float yDering   = max(yC + lumaDelta, 0.0f);
    float3 rgbDispP3 = clamp(cLinC * (yDering / max(yC, 1e-4f)), 0.0f, 1.0f);

    // 2. [v1.1 补丁 5] 保色相 0.18 不动点反 S 曲线 + 暗部线性脚保护
    float yDisp = dot(rgbDispP3, kLumaP3);
    float ySafe = max(yDisp, 0.002f);
    float yFlat = 0.18f * pow(ySafe * (1.0f / 0.18f), u.ispInvSExponent);
    float3 rgbFlatP3 = rgbDispP3 * (yFlat / ySafe);

    // 3. 解码原厂辅助 HDRGainMap + [v1.1 补丁 5] 暗部噪点门控
    float gainHdr = 1.0f;
    float peakDisp = max3(rgbDispP3.r, rgbDispP3.g, rgbDispP3.b);
    if (u.hasInputGainMap > 0.5f) {
        float gRaw = texGainIn.sample(linClamp, srcUV).r;
        if (u.inGainMapGamma < 0.0f) {
            float gLin = (gRaw <= 0.04045f) ? (gRaw / 12.92f) : pow((gRaw + 0.055f) / 1.055f, 2.4f);
            float hOrig = exp2(u.inGainMapMaxLog2);
            gainHdr = 1.0f + max(hOrig - 1.0f, 0.0f) * gLin;
        } else {
            float gNorm    = pow(max(gRaw, 0.0f), max(u.inGainMapGamma, 0.1f));
            float log2Gain = mix(u.inGainMapMinLog2, u.inGainMapMaxLog2, gNorm);
            gainHdr = ((peakDisp + u.inOffsetSDR) * exp2(log2Gain) - u.inOffsetHDR) / max(peakDisp, 1e-3f);
            gainHdr = clamp(gainHdr, 1.0f, 10.0f);
        }
        float darkGate = smoothstep(0.02f, 0.08f, peakDisp);
        gainHdr = mix(1.0f, gainHdr, darkGate);
    }
    float hiBlend = smoothstep(0.65f, 0.96f, peakDisp);
    float3 rgbSceneP3 = mix(rgbFlatP3, rgbDispP3, hiBlend) * gainHdr;
    if (lens_optics_active(lensOptics)) {
        const LensRadialFrame frame = lens_radial_frame(gateUV, lensOptics.aspect);
        if (frame.r > 0.22f && (lensOptics.lateralCA > 0.0f || lensOptics.swirlStrength > 0.0f)) {
            const float2 uvMin = u.cropOriginUV;
            const float2 uvMax = u.cropOriginUV + u.cropSpanUV;
            const float2 ca = lens_ca_uv_offset(frame.e_r, frame.r, lensOptics);
            const float2 swirl = lens_swirl_uv_step(frame.e_t, frame.r, lensOptics);
            if (lensOptics.swirlStrength > 0.0f) {
                float3 taps[5];
                for (int k = -2; k <= 2; ++k) {
                    float2 gateTap = gateUV + swirl * float(k);
                    taps[k + 2] = stillPhotoLensSampleStill(
                        u.cropOriginUV + gateTap * u.cropSpanUV,
                        texPhotoIn, texGainIn, linClamp, uvMin, uvMax, ca, u, lensOptics);
                }
                rgbSceneP3 = lens_compose_swirl(taps, kLumaP3, lensOptics);
            } else {
                rgbSceneP3 = stillPhotoLensSampleStill(
                    srcUV, texPhotoIn, texGainIn, linClamp, uvMin, uvMax, ca, u, lensOptics);
            }
        }
    }
    float  ySceneLin  = dot(rgbSceneP3, kLumaP3);

    // 4. Pre-LUT 中心光学暗角 + 960p 等比例胶片红晕 (Halation)
    float2 aspectCentered = centered * float2(1.0f, float(u.outHeight) / float(u.outWidth));
    float r2 = dot(aspectCentered, aspectCentered) * 2.2f;
    float cosTheta = rsqrt(1.0f + r2 * 0.35f);
    float vigFactor = mix(1.0f, cosTheta * cosTheta * cosTheta * cosTheta, u.vignetteStrength);
    rgbSceneP3 *= vigFactor;

    float gndGain = 1.0f;
    if (optical_filters_active(opticalFilters) || u.halationStrength > 1e-4f || lens_optics_active(lensOptics)) {
        const half3 pyrB = texPyr0B.sample(linClamp, srcUV).rgb;
        const half2 pyrC = texPyr0C.sample(linClamp, srcUV).rg;
        if (optical_filters_active(opticalFilters)) {
            const float3 rgbHalo = float3(texDiffHalo.sample(linClamp, gateUV).rgb);
            const float3 rgbVeil = float3(texDiffVeil.sample(linClamp, gateUV).rgb);
            rgbSceneP3 = optical_apply_filters_linear(
                rgbSceneP3, kLumaP3,
                float(pyrB.r * pyrB.r * 16.0h), rgbHalo, rgbVeil,
                gateUV, opticalFilters, gndGain);
        }
        if (lens_optics_active(lensOptics)) {
            const float3 rgbHalo = float3(texDiffHalo.sample(linClamp, gateUV).rgb);
            const float3 rgbVeil = float3(texDiffVeil.sample(linClamp, gateUV).rgb);
            const float3 rgbStreak = float3(texLensStreak.sample(linClamp, gateUV).rgb);
            rgbSceneP3 = lens_apply_optics_linear(
                rgbSceneP3, kLumaP3,
                float(pyrB.r * pyrB.r * 16.0h), rgbHalo, rgbVeil, rgbStreak,
                gateUV, lensOptics);
        }
        if (u.halationStrength > 1e-4f) {
            float hEnergy = float(0.45h * pyrB.b + 0.55h * pyrC.r);
            float wDamp   = exp2(-6.0f * min(ySceneLin, 2.0f));
            rgbSceneP3 += u.halationStrength * hEnergy * wDamp * gndGain * float3(1.00f, 0.26f, 0.04f);
        }
    }

    // 5. 精确 CIE D65 M_P3_to_BT2020 + Apple Log 编码 + 33^3 四面体双 LUT 查表
    float3 rgbScene2020 = float3(
        dot(rgbSceneP3, float3( 0.753833f, 0.198597f, 0.047570f)),
        dot(rgbSceneP3, float3( 0.045744f, 0.941777f, 0.012479f)),
        dot(rgbSceneP3, float3(-0.001210f, 0.017602f, 0.983609f))
    );
    half3 appleLogIn = encodeLinear2020ToAppleLog(rgbScene2020);
    half3 lutOut709Enc = sampleLut33Tetrahedral(texLut33, appleLogIn);

    // 6. 解码 BT.1886 (2.4) 至显示线性 Rec.709 -> M_709_to_P3 装入 Display P3 容器
    float3 rgbGraded709Lin = pow(max(float3(lutOut709Enc), float3(0.0f)), 2.4f);
    float3 rgbGradedP3Lin  = float3(
        dot(rgbGraded709Lin, float3(0.822462f, 0.177538f, 0.000000f)),
        dot(rgbGraded709Lin, float3(0.033194f, 0.966806f, 0.000000f)),
        dot(rgbGraded709Lin, float3(0.017083f, 0.072397f, 0.910520f))
    );
    rgbGradedP3Lin = clamp(rgbGradedP3Lin, 0.0f, 1.0f);
    float ySdrLin  = dot(rgbGradedP3Lin, kLumaP3);

    // 7. 3840 物理片门尺度锁定的有机银盐颗粒 + 8-bit TPDF 防断层微抖动
    float3 sdrP3Encoded = linearToSrgb3(rgbGradedP3Lin);
    float  aspectOut    = float(u.outWidth) / max(float(u.outHeight), 1.0f);
    float2 grainUV      = (gateUV * float2(3840.0f, 3840.0f / aspectOut)) * (1.0f / 64.0f) + u.grainPhaseOffset;
    float  n1 = float(texBlueNoise.sample(noiseWrap, grainUV).r);
    float  n2 = float(texBlueNoise.sample(noiseWrap, grainUV + float2(0.37f, 0.71f)).g);
    float  tpdf = (n1 + n2 - 1.0f);
    float  yEncSdr = dot(sdrP3Encoded, kLumaP3);
    float  grainBell = 4.0f * yEncSdr * (1.0f - yEncSdr);
    float  grainAmp  = (u.grainSigma > 1e-4f) ? (u.grainSigma * grainBell) : (0.5f / 255.0f);
    sdrP3Encoded = clamp(sdrP3Encoded + tpdf * grainAmp, 0.0f, 1.0f);

    if (gid.x < u.outWidth && gid.y < u.outHeight) {
        texSdrOut.write(half4(half3(sdrP3Encoded), 1.0h), gid);
    }

    // 8. 胶片软肩一致性 Gain Map 计算 + quad_shuffle_xor 2x2 均值半分辨率同核写出
    float normLog2Gain = 0.0f;
    if (u.filmMaxHeadroomLog2 > 0.01f && ySceneLin > 0.78f) {
        float hFilm    = exp2(u.filmMaxHeadroomLog2);
        float sdrGate  = smoothstep(0.72f, 0.95f, ySdrLin);
        float edrBoost = 1.0f + (hFilm - 1.0f) * tanh((ySceneLin - 0.78f) * (1.0f / 2.20f)) * sdrGate;
        constexpr float eps = 1.0f / 64.0f;
        float ratio    = (ySdrLin * edrBoost + eps) / (ySdrLin + eps);
        normLog2Gain   = clamp(log2(max(ratio, 1.0f)) / u.filmMaxHeadroomLog2, 0.0f, 1.0f);
    }

    float gQuadAvg = normLog2Gain;
    gQuadAvg += quad_shuffle_xor(gQuadAvg, 1);
    gQuadAvg += quad_shuffle_xor(gQuadAvg, 2);
    gQuadAvg *= 0.25f;

    uint2 halfGid = gid >> 1u;
    uint2 halfDim = uint2(max(u.outWidth >> 1u, 1u), max(u.outHeight >> 1u, 1u));
    if (((gid.x | gid.y) & 1u) == 0u && halfGid.x < halfDim.x && halfGid.y < halfDim.y) {
        texGainOut.write(half4(half(gQuadAvg), 0.0h, 0.0h, 1.0h), halfGid);
    }
}
