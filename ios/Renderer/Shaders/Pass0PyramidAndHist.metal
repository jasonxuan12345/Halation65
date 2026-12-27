#include "CommonUniforms.h"
#include "M0QuadReduction.h"
#include "S9SignalFrontend.h"

constant uint kBaseplateMode   [[function_constant(kFC_BaseplateMode)]];
constant bool kEnableHistogram [[function_constant(kFC_EnableHistogram)]];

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
kernel void pass0APyramid(
    texture2d<float, access::sample> texCamY [[texture(0)]],
    texture2d<half, access::write> texPyr0A [[texture(1)]],
    constant FrameUniforms& uniforms [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (kEnableHistogram || gid.x >= 640u || gid.y >= 360u) return;
    texPyr0A.write(half4(pyramidStatistics(texCamY, uniforms, gid), 0.0h), gid);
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
    // One texPyr0B.rb sample per tap: .b -> wide highlight, .r -> wide local luma.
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
        auditHalfValue(v.g, outCounts, false);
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

// Verbatim 873bdf6 kernel; only the entry-point name is changed.
static inline uint histogramBinFast(float raw) {
    if (kBaseplateMode == 1u) {
        uint code = uint(fma(raw, 255.0f, 0.5f));
        uint c = clamp(code, 16u, 235u) - 16u;
        return (c * 1220945u + 521895u) >> 20;
    }
    uint code = uint(fma(raw, 65535.0f, 0.5f)) >> 6;
    uint c = clamp(code, 64u, 940u) - 64u;
    return (c * 305237u + 524288u) >> 20;
}

// Independent weighted ROI histogram: 64x64 samples over +/-3 sigma.
// Skip out-of-image samples and normalize by total weight on CPU, so edge
// taps do not duplicate clamped pixels. Maximum total weight < 4096*1024.
kernel void pass0MeterROI(
    texture2d<float, access::sample> texCamY [[texture(0)]],
    constant float4& roi [[buffer(0)]],
    device atomic_uint* counts [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= 64u || gid.y >= 64u) return;
    constexpr sampler nearestClamp(coord::normalized, address::clamp_to_edge, filter::nearest);
    float2 offset = ((float2(gid) + 0.5f) / 64.0f - 0.5f) * 6.0f;
    // Sigma is 8% of image height, circular in source pixel coordinates.
    float2 sigma = float2(roi.z * float(texCamY.get_height()) / float(texCamY.get_width()), roi.z);
    float2 uv = roi.xy + offset * sigma;
    if (any(uv < 0.0f) || any(uv > 1.0f)) return;
    uint weight = uint(round(1024.0f * fast::exp(-0.5f * dot(offset, offset))));
    uint bin = histogramBinFast(texCamY.sample(nearestClamp, uv).r);
    atomic_fetch_add_explicit(&counts[bin], weight, memory_order_relaxed);
}

// 必须由整个 SIMD-group 全部 lane 一致进入（绝不置于 divergent if 内）；
// 权重可为 0/1/2/4 任意组合，不硬编码 SIMD 宽度 32。
static inline void accumulateSlotUniform(
    threadgroup atomic_uint* bankHist,
    uint bin,
    uint weight)
{
    if (!simd_any(weight > 0u)) {
        return;
    }
    // 无效 lane (weight == 0) 填入 [0, 255] 两端哨兵，不干扰有效 lane 极值
    uint minBin = simd_min(weight > 0u ? bin : 255u);
    uint maxBin = simd_max(weight > 0u ? bin : 0u);
    if (minBin == maxBin) {
        uint totalWeight = simd_sum(weight);
        if (simd_is_first()) {
            atomic_fetch_add_explicit(&bankHist[minBin], totalWeight, memory_order_relaxed);
        }
    } else if (weight > 0u) {
        atomic_fetch_add_explicit(&bankHist[bin], weight, memory_order_relaxed);
    }
}

// 16x16 线程组协作覆盖 96x96 = 48x48 个 2x2 Quad（每线程 3x3 = 9 次 gather）。
// 前置条件：源图宽高为偶数（3840x2160 / 1920x1080 与 48 行尾组均满足，Host 侧断言）。
// bankOffset 必须在同一 SIMD-group 内一致：1-bank 传 0u，4-bank 传 (simdGroupId & 3u) * 256u。
static inline bool pass0UvInCrop(float2 uv, float4 cropRectUV) {
    const float2 mn = cropRectUV.xy;
    const float2 mx = cropRectUV.xy + cropRectUV.zw;
    return all(uv >= mn) && all(uv <= mx);
}

static inline void reduceTileCoopGather(
    texture2d<float, access::sample> texCamY,
    threadgroup atomic_uint* bankHist,
    uint2 tid,
    uint2 groupID,
    float4 cropRectUV)
{
    // coord::pixel 要求 clamp_to_edge/clamp_to_zero；gather 固定取双线性四邻域原始纹素。
    // 坐标 (px + 1.0, py + 1.0) 精确落在四纹素中心交点：
    //   g.w = (px,     py    ) 左上 | g.z = (px + 1, py    ) 右上
    //   g.x = (px,     py + 1) 左下 | g.y = (px + 1, py + 1) 右下
    constexpr sampler sGather(coord::pixel, address::clamp_to_edge, filter::nearest);
    const uint camW = texCamY.get_width();
    const uint camH = texCamY.get_height();

    for (uint qy = 0u; qy < 3u; ++qy) {
        const uint py = groupID.y * 96u + (qy * 16u + tid.y) * 2u;
        for (uint qx = 0u; qx < 3u; ++qx) {
            const uint px = groupID.x * 96u + (qx * 16u + tid.x) * 2u;

            uint b0 = 0u, b1 = 0u, b2 = 0u, b3 = 0u;
            uint w0 = 0u, w1 = 0u, w2 = 0u, w3 = 0u;

            if (px < camW && py < camH) {
                const float4 g = texCamY.gather(sGather, float2(float(px) + 1.0f, float(py) + 1.0f));
                // 按垂直列配对：(w, x) 左列、(z, y) 右列，贴合水平渐变上下同值特征
                b0 = histogramBinFast(g.w);
                b1 = histogramBinFast(g.x);
                b2 = histogramBinFast(g.z);
                b3 = histogramBinFast(g.y);

                const bool eqLeft  = (b0 == b1);
                const bool eqRight = (b2 == b3);
                w0 = eqLeft  ? 2u : 1u;
                w1 = eqLeft  ? 0u : 1u;
                w2 = eqRight ? 2u : 1u;
                w3 = eqRight ? 0u : 1u;

                if (b0 == b2) {
                    w0 += w2;
                    w2 = 0u;
                }

                const float invW = 1.0f / float(camW);
                const float invH = 1.0f / float(camH);
                if (!pass0UvInCrop(float2((float(px) + 0.5f) * invW, (float(py) + 0.5f) * invH), cropRectUV)) w0 = 0u;
                if (!pass0UvInCrop(float2((float(px) + 0.5f) * invW, (float(py + 1u) + 0.5f) * invH), cropRectUV)) w1 = 0u;
                if (!pass0UvInCrop(float2((float(px + 1u) + 0.5f) * invW, (float(py) + 0.5f) * invH), cropRectUV)) w2 = 0u;
                if (!pass0UvInCrop(float2((float(px + 1u) + 0.5f) * invW, (float(py + 1u) + 0.5f) * invH), cropRectUV)) w3 = 0u;
            }

            // 全部 256 线程一致执行（含尾组越界的空权 lane），0 发散且保屏障
            accumulateSlotUniform(bankHist, b0, w0);
            accumulateSlotUniform(bankHist, b1, w1);
            accumulateSlotUniform(bankHist, b2, w2);
            accumulateSlotUniform(bankHist, b3, w3);
        }
    }
}

// 策略 3：coop_gather_1bank (1024B)
kernel void pass0APyramidAndHistCoopGather1Bank(
    texture2d<float, access::sample> texCamY [[texture(0)]],
    texture2d<half, access::write>   texPyr0A [[texture(1)]],
    constant FrameUniforms&          uniforms [[buffer(0)]],
    device atomic_uint*              globalHist [[buffer(1)]],
    constant float4&                 cropRectUV [[buffer(2)]],
    uint2 gid      [[thread_position_in_grid]],
    uint2 tid      [[thread_position_in_threadgroup]],
    uint  localIdx [[thread_index_in_threadgroup]],
    uint2 groupID  [[threadgroup_position_in_grid]])
{
    if (!kEnableHistogram) return;
    threadgroup atomic_uint localHist[256];
    atomic_store_explicit(&localHist[localIdx], 0u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (gid.x < 640u && gid.y < 360u) {
        texPyr0A.write(half4(pyramidStatistics(texCamY, uniforms, gid), 0.0h), gid);
    }
    reduceTileCoopGather(texCamY, localHist, tid, groupID, cropRectUV);

    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint count = atomic_load_explicit(&localHist[localIdx], memory_order_relaxed);
    if (count > 0u) {
        atomic_fetch_add_explicit(&globalHist[localIdx], count, memory_order_relaxed);
    }
}

static inline float3 approxSignalToLinear3Awb(float3 code) {
    float3 c = clamp(code, 0.0f, 1.0f);
    if (kBaseplateMode == 2u) {
        float3 lo = -0.05641088f + sqrt(max(c, 0.0f) * (1.0f / 47.28711236f));
        float3 hi = fast::exp2((c - 0.69336945f) * (1.0f / 0.08550479f)) - 0.00964052f;
        return clamp(select(hi, lo, c < 0.2085553f), 0.0f, 64.0f);
    }
    if (kBaseplateMode == 0u) {
        return decode_tier_a_hlg_to_aligned_linear_bt2020(c);
    }
    return clamp(fast::powr(max(c, 1e-6f), 2.2f) * 1.283f, 0.0f, 16.0f);
}

kernel void pass0AwbGrid(
    texture2d<float, access::sample> texCamY [[texture(0)]],
    texture2d<float, access::sample> texCamUV [[texture(1)]],
    device float4* outGrid [[buffer(0)]],
    constant float4& cropRectUV [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= 32u || gid.y >= 18u) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 cellSize = float2(1.0f / 32.0f, 1.0f / 18.0f);
    const float2 center = (float2(gid) + 0.5f) * cellSize;
    const float2 taps[4] = { float2(-0.25f, -0.25f), float2(0.25f, -0.25f),
                             float2(-0.25f, 0.25f), float2(0.25f, 0.25f) };
    float3 avg709 = float3(0.0f);
    float maxSignal = 0.0f;
    float validCount = 0.0f;
    for (uint t = 0u; t < 4u; ++t) {
        float2 uv = center + taps[t] * cellSize;
        if (!pass0UvInCrop(uv, cropRectUV)) continue;
        float yRaw = texCamY.sample(linearClamp, uv).r;
        float yFull = float(decodeLumaFull(yRaw));
        float2 cRaw = texCamUV.sample(linearClamp, uv).rg;
        float2 cbcr;
        if (kBaseplateMode == 1u) {
            cbcr = cRaw * (255.0f / 224.0f) - (128.0f / 224.0f);
        } else {
            cbcr = cRaw * (65535.0f / 57344.0f) - (32768.0f / 57344.0f);
        }
        float3 rgbCam;
        if (kBaseplateMode != 1u) {
            rgbCam = float3(
                yFull + 1.4746f * cbcr.y,
                yFull - 0.164553f * cbcr.x - 0.571353f * cbcr.y,
                yFull + 1.8814f * cbcr.x);
        } else {
            rgbCam = float3(
                yFull + 1.5748f * cbcr.y,
                yFull - 0.187324f * cbcr.x - 0.468124f * cbcr.y,
                yFull + 1.8556f * cbcr.x);
        }
        rgbCam = saturate(rgbCam);
        maxSignal = max(maxSignal, max(rgbCam.x, max(rgbCam.y, rgbCam.z)));
        float3 linCam = approxSignalToLinear3Awb(rgbCam);
        float3 lin709 = linCam;
        if (kBaseplateMode != 1u) {
            lin709 = float3(
                1.6604910f * linCam.x - 0.5876411f * linCam.y - 0.0728499f * linCam.z,
                -0.1245505f * linCam.x + 1.1328999f * linCam.y - 0.0083494f * linCam.z,
                -0.0181508f * linCam.x - 0.1005789f * linCam.y + 1.1187297f * linCam.z);
        }
        lin709 = max(lin709, float3(0.0f));
        avg709 += lin709;
        validCount += 1.0f;
    }
    if (validCount <= 0.0f) {
        outGrid[gid.y * 32u + gid.x] = float4(0.0f);
        return;
    }
    avg709 /= validCount;
    outGrid[gid.y * 32u + gid.x] = float4(avg709, maxSignal);
}

kernel void pass0DChromaTNR(
    texture2d<float, access::sample> texCamY     [[texture(0)]],
    texture2d<float, access::sample> texCamUV    [[texture(1)]],
    texture2d<half,  access::read>   texHistPrev [[texture(2)]],
    texture2d<half,  access::write>  texHistCurr [[texture(3)]],
    constant FrameUniforms&          uniforms    [[buffer(0)]],
    uint2                            gid         [[thread_position_in_grid]])
{
    const uint2 histSize = uint2(texHistCurr.get_width(), texHistCurr.get_height());
    if (gid.x >= histSize.x || gid.y >= histSize.y) return;

    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) / float2(histSize);
    const float2 d  = 0.25f / float2(histSize);

    float y0 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2(-d.x, -d.y)).r);
    float y1 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2( d.x, -d.y)).r);
    float y2 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2(-d.x,  d.y)).r);
    float y3 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2( d.x,  d.y)).r);
    float meanY = (y0 + y1 + y2 + y3) * 0.25f;
    float madY  = (abs(y0 - meanY) + abs(y1 - meanY) + abs(y2 - meanY) + abs(y3 - meanY)) * 0.25f;

    float2 uvC = texCamUV.sample(linearClamp, uv).rg;
    half4 prev = texHistPrev.read(gid);

    const float darkLo = (kBaseplateMode == 2u) ? 0.14f : 0.12f;
    const float darkHi = (kBaseplateMode == 2u) ? 0.30f : 0.28f;
    float darkGate = 1.0f - smoothstep(darkLo, darkHi, meanY);

    float diffY  = abs(meanY - float(prev.r));
    float diffUV = length(uvC - float2(prev.gb));
    float mTh = max(uniforms.chromaTnrMotionThresh, 0.01f);
    float edgeGate   = 1.0f - smoothstep(0.025f, 0.075f, madY);
    float motionGate = (1.0f - smoothstep(mTh * 0.35f, mTh, diffY))
                     * (1.0f - smoothstep(mTh * 0.60f, mTh * 1.50f, diffUV));

    float alpha = (uniforms.chromaTnrReset != 0u)
        ? 0.0f
        : (clamp(uniforms.chromaTnrStrength, 0.0f, 0.78f) * darkGate * edgeGate * motionGate);
    float2 outUV = mix(uvC, float2(prev.gb), alpha);

    outUV = select(uvC, outUV, isfinite(outUV));
    texHistCurr.write(half4(half(meanY), half(outUV.x), half(outUV.y), half(madY)), gid);
}
