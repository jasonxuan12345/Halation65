#include "CommonUniforms.h"
#include "M0QuadReduction.h"

constant uint kBaseplateMode   [[function_constant(kFC_BaseplateMode)]];
constant bool kEnableHistogram [[function_constant(kFC_EnableHistogram)]];
constant uint kHistogramStrategy [[function_constant(kFC_HistogramStrategy)]];

static inline half decodeLumaFull(float lumaRaw) {
    if (kBaseplateMode == 1u) {
        return saturate(half(lumaRaw * (255.0f / 219.0f) - (16.0f / 219.0f)));
    }
    return saturate(half(lumaRaw * (65535.0f / 56064.0f) - (4096.0f / 56064.0f)));
}

static inline half approxSceneLinear(half yFull) {
    float y = clamp(float(yFull), 0.0f, 1.0f);
    if (kBaseplateMode == 2u) {
        // Apple Log segmented inverse (anchored at 18% mid-grey)
        if (y < 0.2085553f) {
            float l = -0.05641088f + sqrt(max(y, 0.0f) * (1.0f / 47.28711236f));
            return half(max(l, 0.0f));
        }
        float l = fast::exp2((y - 0.69336945f) * (1.0f / 0.08550479f)) - 0.00964052f;
        return half(clamp(l, 0.0f, 64.0f));
    }
    if (kBaseplateMode == 0u) {
        // BT.2100 HLG inverse OETF scaled by BT.2408 kappa (~3.7741)
        float l = (y <= 0.5f)
            ? (y * y) * (3.7741f / 3.0f)
            : (fast::exp((y - 0.55991073f) * (1.0f / 0.17883277f)) + 0.28466892f) * (3.7741f / 12.0f);
        return half(clamp(l, 0.0f, 64.0f));
    }
    // 8-bit Rec.709 approximate linear
    return half(clamp(fast::powr(max(y, 1e-6f), 2.2f) * 1.283f, 0.0f, 16.0f));
}

// Shared five-tap statistics for both statically selected entry points.
static inline half3 pyramidStatistics(texture2d<float, access::sample> texCamY,
                                     constant FrameUniforms& uniforms, uint2 gid) {
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) * float2(1.0f / 640.0f, 1.0f / 360.0f);
    const float2 d = uniforms.invSource4KSize * 2.0f;

    half y0 = decodeLumaFull(texCamY.sample(linearClamp, uv).r);
    half y1 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2(-d.x, -d.y)).r);
    half y2 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2( d.x, -d.y)).r);
    half y3 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2(-d.x,  d.y)).r);
    half y4 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2( d.x,  d.y)).r);

    half l0 = approxSceneLinear(y0);
    half l1 = approxSceneLinear(y1);
    half l2 = approxSceneLinear(y2);
    half l3 = approxSceneLinear(y3);
    half l4 = approxSceneLinear(y4);

    // Karis-weighted highlight extraction clamped strictly <= 32.0h to prevent RG11B10Float Inf/NaN
    half e0 = max(l0 - 0.85h, 0.0h); e0 = e0 / (1.0h + 0.125h * e0);
    half e1 = max(l1 - 0.85h, 0.0h); e1 = e1 / (1.0h + 0.125h * e1);
    half e2 = max(l2 - 0.85h, 0.0h); e2 = e2 / (1.0h + 0.125h * e2);
    half e3 = max(l3 - 0.85h, 0.0h); e3 = e3 / (1.0h + 0.125h * e3);
    half e4 = max(l4 - 0.85h, 0.0h); e4 = e4 / (1.0h + 0.125h * e4);
    half hRaw = (e0 + e1 + e2 + e3 + e4) * 0.2h;
    half hEnergy = isfinite(hRaw) ? clamp(hRaw, 0.0h, 32.0h) : 0.0h;

    // Perceptual domain stats for Desharp & Inverse LTM (eliminates dark-halo artifacts)
    half p0 = sqrt(clamp(l0, 0.0h, 16.0h) * 0.0625h);
    half p1 = sqrt(clamp(l1, 0.0h, 16.0h) * 0.0625h);
    half p2 = sqrt(clamp(l2, 0.0h, 16.0h) * 0.0625h);
    half p3 = sqrt(clamp(l3, 0.0h, 16.0h) * 0.0625h);
    half p4 = sqrt(clamp(l4, 0.0h, 16.0h) * 0.0625h);

    half muY = (p0 + p1 + p2 + p3 + p4) * 0.2h;
    half mad = (abs(p0 - muY) + abs(p1 - muY) + abs(p2 - muY) + abs(p3 - muY) + abs(p4 - muY)) * 0.2h;
    half mad4 = clamp(mad * 4.0h, 0.0h, 4.0h);

    muY  = isfinite(muY)  ? clamp(muY,  0.0h, 1.0h) : 0.0h;
    mad4 = isfinite(mad4) ? clamp(mad4, 0.0h, 4.0h) : 0.0h;

    return half3(muY, mad4, hEnergy);
}

// Integer code normalization avoids FP16 overflow at 65535 and ambiguous bin
// rounding. x420 stores the ten-bit code in the upper ten bits of UNorm16.
static inline uint histogramBin(float raw) {
    if (kBaseplateMode == 1u) {
        int code = int(round(raw * 255.0f));
        return min(255u, uint((max(code - 16, 0) * 255 + 109) / 219));
    }
    int code = int(round(raw * 65535.0f)) >> 6;
    return min(255u, uint((max(code - 64, 0) * 255 + 438) / 876));
}

// A separate non-histogram entry point guarantees zero threadgroup allocation
// and no atomic instructions; it shares all optical math with the fused kernel.
kernel void pass0APyramid(
    texture2d<float, access::sample> texCamY [[texture(0)]],
    texture2d<half, access::write> texPyr0A [[texture(1)]],
    constant FrameUniforms& uniforms [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (kEnableHistogram || gid.x >= 640u || gid.y >= 360u) return;
    texPyr0A.write(half4(pyramidStatistics(texCamY, uniforms, gid), 0.0h), gid);
}

static inline void pyramidAndHistogram(
    texture2d<float, access::sample> texCamY,
    texture2d<half, access::write> texPyr0A,
    constant FrameUniforms& uniforms,
    device atomic_uint* globalHist,
    threadgroup atomic_uint* localHist,
    uint2 gid, uint localIdx, uint2 groupID) {
    if (!kEnableHistogram) return; // Function constant; uniform for all threads.
    const uint banks = kHistogramStrategy == 2u ? 4u : 1u;
    for (uint bank = 0; bank < banks; ++bank)
        atomic_store_explicit(&localHist[bank * 256u + localIdx], 0u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (gid.x < 640u && gid.y < 360u) {
        texPyr0A.write(half4(pyramidStatistics(texCamY, uniforms, gid), 0.0h), gid);
    }
    // Every candidate reads every source pixel. Cooperative readers traverse a
    // 96x96 source tile contiguously; padded threads still own valid tail pixels.
    const bool cooperative = kHistogramStrategy >= 3u;
    const bool mergeRuns = kHistogramStrategy == 1u || kHistogramStrategy == 2u || kHistogramStrategy == 4u;
    const uint bankOffset = kHistogramStrategy == 2u ? (localIdx / 64u) * 256u : 0u;
    uint previous = 0u, runCount = 0u;
    for (uint i = 0; i < 36u; ++i) {
        const uint offset = localIdx + i * 256u;
        const uint2 source = cooperative
            ? groupID * 96u + uint2(offset % 96u, offset / 96u)
            : gid * 6u + uint2(i % 6u, i / 6u);
        if (source.x < 3840u && source.y < 2160u) {
            uint bin = histogramBin(texCamY.read(source).r);
            if (!mergeRuns) {
                atomic_fetch_add_explicit(&localHist[bankOffset + bin], 1u, memory_order_relaxed);
            } else if (runCount == 0u || bin == previous) {
                previous = bin;
                ++runCount;
            } else {
                atomic_fetch_add_explicit(&localHist[bankOffset + previous], runCount, memory_order_relaxed);
                previous = bin;
                runCount = 1u;
            }
        }
    }
    if (mergeRuns && runCount > 0u)
        atomic_fetch_add_explicit(&localHist[bankOffset + previous], runCount, memory_order_relaxed);
    // Padded bottom-row threads participate in both barriers; never return on
    // image bounds before the reduction completes.
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint count = 0u;
    for (uint bank = 0; bank < banks; ++bank)
        count += atomic_load_explicit(&localHist[bank * 256u + localIdx], memory_order_relaxed);
    if (count > 0u) atomic_fetch_add_explicit(&globalHist[localIdx], count, memory_order_relaxed);
}

kernel void pass0APyramidAndHist(
    texture2d<float, access::sample> texCamY [[texture(0)]],
    texture2d<half, access::write> texPyr0A [[texture(1)]],
    constant FrameUniforms& uniforms [[buffer(0)]],
    device atomic_uint* globalHist [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]],
    uint localIdx [[thread_index_in_threadgroup]],
    uint2 groupID [[threadgroup_position_in_grid]]) {
    threadgroup atomic_uint localHist[256];
    pyramidAndHistogram(texCamY, texPyr0A, uniforms, globalHist, localHist, gid, localIdx, groupID);
}

kernel void pass0APyramidAndHistBanked(
    texture2d<float, access::sample> texCamY [[texture(0)]],
    texture2d<half, access::write> texPyr0A [[texture(1)]],
    constant FrameUniforms& uniforms [[buffer(0)]],
    device atomic_uint* globalHist [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]],
    uint localIdx [[thread_index_in_threadgroup]],
    uint2 groupID [[threadgroup_position_in_grid]]) {
    threadgroup atomic_uint localHist[1024];
    pyramidAndHistogram(texCamY, texPyr0A, uniforms, globalHist, localHist, gid, localIdx, groupID);
}

kernel void pass0BDownsample(
    texture2d<half, access::sample> texPyr0A [[texture(0)]],
    texture2d<half, access::write>  texPyr0B [[texture(1)]],
    uint2                           gid [[thread_position_in_grid]])
{
    if (gid.x >= 320u || gid.y >= 180u) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) * float2(1.0f / 320.0f, 1.0f / 180.0f);
    const float2 d = float2(1.0f / 640.0f, 1.0f / 360.0f);

    half3 c0 = texPyr0A.sample(linearClamp, uv).rgb;
    half3 c1 = texPyr0A.sample(linearClamp, uv + float2(-d.x, -d.y)).rgb;
    half3 c2 = texPyr0A.sample(linearClamp, uv + float2( d.x, -d.y)).rgb;
    half3 c3 = texPyr0A.sample(linearClamp, uv + float2(-d.x,  d.y)).rgb;
    half3 c4 = texPyr0A.sample(linearClamp, uv + float2( d.x,  d.y)).rgb;

    half3 out = (c0 * 2.0h + c1 + c2 + c3 + c4) * (1.0h / 6.0h);
    out = select(half3(0.0h), clamp(out, 0.0h, 32.0h), isfinite(out));
    texPyr0B.write(half4(out, 0.0h), gid);
}

kernel void pass0CHalationBlur(
    texture2d<half, access::sample> texPyr0B [[texture(0)]],
    texture2d<half, access::write>  texPyr0C [[texture(1)]],
    uint2                           gid [[thread_position_in_grid]])
{
    if (gid.x >= 160u || gid.y >= 90u) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) * float2(1.0f / 160.0f, 1.0f / 90.0f);
    const float2 stepUV = float2(1.5f / 320.0f, 1.5f / 180.0f);

    // 9-tap circular Gaussian filter (4K equivalent ~45-55px wide halation radius)
    half acc = texPyr0B.sample(linearClamp, uv).b * 0.227027h;
    acc += texPyr0B.sample(linearClamp, uv + float2( stepUV.x,  0.0f)).b * 0.121622h;
    acc += texPyr0B.sample(linearClamp, uv + float2(-stepUV.x,  0.0f)).b * 0.121622h;
    acc += texPyr0B.sample(linearClamp, uv + float2( 0.0f,  stepUV.y)).b * 0.121622h;
    acc += texPyr0B.sample(linearClamp, uv + float2( 0.0f, -stepUV.y)).b * 0.121622h;
    acc += texPyr0B.sample(linearClamp, uv + float2( stepUV.x,  stepUV.y)).b * 0.071622h;
    acc += texPyr0B.sample(linearClamp, uv + float2(-stepUV.x,  stepUV.y)).b * 0.071622h;
    acc += texPyr0B.sample(linearClamp, uv + float2( stepUV.x, -stepUV.y)).b * 0.071622h;
    acc += texPyr0B.sample(linearClamp, uv + float2(-stepUV.x, -stepUV.y)).b * 0.071622h;

    half out = isfinite(acc) ? clamp(acc, 0.0h, 32.0h) : 0.0h;
    texPyr0C.write(half4(out, 0.0h, 0.0h, 0.0h), gid);
}

static inline void auditHalfValue(
    half val,
    device atomic_uint* outCounts,
    bool trackMax)
{
    float f = float(val);
    if (isnan(f)) {
        atomic_fetch_add_explicit(&outCounts[0], 1u, memory_order_relaxed);
    } else if (isinf(f)) {
        atomic_fetch_add_explicit(&outCounts[1], 1u, memory_order_relaxed);
    } else {
        if (f < 0.0f) {
            atomic_fetch_add_explicit(&outCounts[2], 1u, memory_order_relaxed);
        } else if (trackMax) {
            uint bits = as_type<uint>(f);
            atomic_fetch_max_explicit(&outCounts[3], bits, memory_order_relaxed);
        }
    }
}

kernel void m0AuditPyramid(
    texture2d<half, access::read> texPyr0A [[texture(0)]],
    texture2d<half, access::read> texPyr0B [[texture(1)]],
    texture2d<half, access::read> texPyr0C [[texture(2)]],
    device atomic_uint*           outCounts [[buffer(0)]],
    uint                          lane [[thread_position_in_grid]])
{
    for (uint i = lane; i < 640u * 360u; i += 256u) {
        half4 v = texPyr0A.read(uint2(i % 640u, i / 640u));
        auditHalfValue(v.r, outCounts, false);
        auditHalfValue(v.g, outCounts, false);
        auditHalfValue(v.b, outCounts, true);
    }
    for (uint i = lane; i < 320u * 180u; i += 256u) {
        half4 v = texPyr0B.read(uint2(i % 320u, i / 320u));
        auditHalfValue(v.r, outCounts, false);
        auditHalfValue(v.g, outCounts, false);
        auditHalfValue(v.b, outCounts, true);
    }
    for (uint i = lane; i < 160u * 90u; i += 256u) {
        half4 v = texPyr0C.read(uint2(i % 160u, i / 160u));
        auditHalfValue(v.r, outCounts, true);
    }
}

// Compare the old shuffle and the coordinate-based reduction in one dispatch.
kernel void m0QuadShuffleSelfTest(
    device float4*       outAverages [[buffer(0)]],
    device uint4*        outSources  [[buffer(1)]],
    device atomic_uint* outWrites   [[buffer(2)]],
    uint2               gid         [[thread_position_in_grid]],
    uint2               local       [[thread_position_in_threadgroup]],
    uint                quad        [[quadgroup_index_in_threadgroup]],
    uint                lane        [[thread_index_in_quadgroup]])
{
    threadgroup float2 tile[kM0QuadTilePixels];
    float2 v = float2(float(gid.x) * 3.0f + float(gid.y) * 5.0f,
                      float(gid.x) * 7.0f + 11.0f);
    float2 avg = v;
    avg += quad_shuffle_xor(avg, 1);
    avg += quad_shuffle_xor(avg, 2);
    avg *= 0.25f;
    uint source = (quad << 24) | (lane << 16) | (gid.y << 8) | gid.x;
    uint4 sources = uint4(source, quad_shuffle_xor(source, 1), quad_shuffle_xor(source, 2),
                          quad_shuffle_xor(source, 3));
    uint tileIndex = m0QuadTileIndex(local);
    tile[tileIndex] = v;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (((gid.x | gid.y) & 1u) == 0u) {
        uint2 dst = gid >> 1;
        uint index = dst.y * 8u + dst.x;
        outAverages[index] = float4(avg, m0AverageQuad(tile, tileIndex));
        outSources[index] = sources;
        atomic_fetch_add_explicit(&outWrites[index], 1u, memory_order_relaxed);
    }
}
