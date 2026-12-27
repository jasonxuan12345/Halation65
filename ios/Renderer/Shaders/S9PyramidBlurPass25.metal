#include <metal_stdlib>
using namespace metal;

struct S9SeparableBlurParams {
    float sigma;
    int radius;
};

constant float3 kBt2020Luma = float3(0.2627f, 0.6780f, 0.0593f);

static inline float s9Pass25LinearLuma(half3 rgb) {
    return max(dot(float3(rgb), kBt2020Luma), 0.0f);
}

kernel void s9Pass25ExtractLumaAndHighlight(
    texture2d<half, access::read> srcLinearTex [[texture(0)]],
    texture2d<half, access::write> dstFullLumaTex [[texture(1)]],
    constant float &halationThreshold [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    const uint w = dstFullLumaTex.get_width();
    const uint h = dstFullLumaTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    (void)halationThreshold;
    const half3 rgb = half3(srcLinearTex.read(gid).rgb);
    const float y = s9Pass25LinearLuma(rgb);
    dstFullLumaTex.write(half4(half(y), 0.0h, 0.0h, 0.0h), gid);
}

kernel void s9Pass25DownsampleQuarterSeed(
    texture2d<half, access::read> srcLinearTex [[texture(0)]],
    texture2d<half, access::write> dstQuarterSeedTex [[texture(1)]],
    constant float &halationThreshold [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    const uint dstW = dstQuarterSeedTex.get_width();
    const uint dstH = dstQuarterSeedTex.get_height();
    if (gid.x >= dstW || gid.y >= dstH) {
        return;
    }
    const uint srcW = srcLinearTex.get_width();
    const uint srcH = srcLinearTex.get_height();
    const uint2 srcBase = gid * 4u;

    float ySum = 0.0f;
    float highlightSum = 0.0f;
    for (int dy = 0; dy < 4; ++dy) {
        for (int dx = 0; dx < 4; ++dx) {
            const uint sx = min(srcBase.x + uint(dx), srcW - 1u);
            const uint sy = min(srcBase.y + uint(dy), srcH - 1u);
            const half3 rgb = half3(srcLinearTex.read(uint2(sx, sy)).rgb);
            const float y = s9Pass25LinearLuma(rgb);
            const float highlight = max(y - halationThreshold, 0.0f);
            ySum += y;
            highlightSum += highlight;
        }
    }
    const float inv16 = 1.0f / 16.0f;
    dstQuarterSeedTex.write(half4(half(ySum * inv16), half(highlightSum * inv16), 0.0h, 0.0h), gid);
}

kernel void s9Pass25DownsampleHalf(
    texture2d<half, access::read> srcTex [[texture(0)]],
    texture2d<half, access::write> dstTex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    const uint dstW = dstTex.get_width();
    const uint dstH = dstTex.get_height();
    if (gid.x >= dstW || gid.y >= dstH) {
        return;
    }
    const uint srcW = srcTex.get_width();
    const uint srcH = srcTex.get_height();
    const uint2 srcBase = gid * 2u;

    float highlightSum = 0.0f;
    float lumaSum = 0.0f;
    for (int dy = 0; dy < 2; ++dy) {
        for (int dx = 0; dx < 2; ++dx) {
            const uint sx = min(srcBase.x + uint(dx), srcW - 1u);
            const uint sy = min(srcBase.y + uint(dy), srcH - 1u);
            const half2 sampleRG = srcTex.read(uint2(sx, sy)).rg;
            lumaSum += float(sampleRG.r);
            highlightSum += float(sampleRG.g);
        }
    }
    dstTex.write(half4(half(highlightSum * 0.25f), half(lumaSum * 0.25f), 0.0h, 0.0h), gid);
}

static inline half4 s9Pass25SeparableAccumulateH(
    texture2d<half, access::read> srcTex,
    uint2 gid,
    constant S9SeparableBlurParams &params
) {
    const int width = int(srcTex.get_width());
    const float sigma = max(params.sigma, 1.0e-4f);
    const int radius = params.radius;

    float4 acc = float4(0.0f);
    float weightSum = 0.0f;
    const int y = int(gid.y);
    for (int d = -radius; d <= radius; ++d) {
        const int x = clamp(int(gid.x) + d, 0, width - 1);
        const float w = exp(-0.5f * (float(d) / sigma) * (float(d) / sigma));
        acc += float4(srcTex.read(uint2(uint(x), uint(y)))) * w;
        weightSum += w;
    }
    return half4(acc / weightSum);
}

static inline half4 s9Pass25SeparableAccumulateV(
    texture2d<half, access::read> srcTex,
    uint2 gid,
    constant S9SeparableBlurParams &params
) {
    const int height = int(srcTex.get_height());
    const float sigma = max(params.sigma, 1.0e-4f);
    const int radius = params.radius;

    float4 acc = float4(0.0f);
    float weightSum = 0.0f;
    const int x = int(gid.x);
    for (int d = -radius; d <= radius; ++d) {
        const int y = clamp(int(gid.y) + d, 0, height - 1);
        const float w = exp(-0.5f * (float(d) / sigma) * (float(d) / sigma));
        acc += float4(srcTex.read(uint2(uint(x), uint(y)))) * w;
        weightSum += w;
    }
    return half4(acc / weightSum);
}

kernel void s9Pass25SeparableBlurH(
    texture2d<half, access::read> srcTex [[texture(0)]],
    texture2d<half, access::write> dstTex [[texture(1)]],
    constant S9SeparableBlurParams &params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    const uint w = dstTex.get_width();
    const uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    dstTex.write(s9Pass25SeparableAccumulateH(srcTex, gid, params), gid);
}

kernel void s9Pass25SeparableBlurV(
    texture2d<half, access::read> srcTex [[texture(0)]],
    texture2d<half, access::write> dstTex [[texture(1)]],
    constant S9SeparableBlurParams &params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    const uint w = dstTex.get_width();
    const uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    dstTex.write(s9Pass25SeparableAccumulateV(srcTex, gid, params), gid);
}