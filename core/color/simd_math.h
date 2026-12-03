#ifndef REALTIME_LUT_CAMERA_COLOR_SIMD_MATH_H_
#define REALTIME_LUT_CAMERA_COLOR_SIMD_MATH_H_

#include <cmath>
#include <cstdint>
#include <cstring>

#include "cst_transform.h"
#include "lut_types.h"

#if defined(_MSC_VER)
#define LUT_FORCEINLINE __forceinline
#if defined(_M_X64) || defined(_M_IX86)
#define LUT_VECTORCALL __vectorcall
#else
#define LUT_VECTORCALL
#endif
#elif defined(__GNUC__) || defined(__clang__)
#define LUT_FORCEINLINE __attribute__((always_inline)) inline
#define LUT_VECTORCALL
#else
#define LUT_FORCEINLINE inline
#define LUT_VECTORCALL
#endif

#if defined(__AVX2__) && (defined(__FMA__) || defined(_MSC_VER))
#include <immintrin.h>
#define LUT_SIMD_AVX2 1
#elif defined(__aarch64__) || defined(_M_ARM64)
#include <arm_neon.h>
#define LUT_SIMD_NEON 1
#else
#define LUT_SIMD_SCALAR 1
#endif

namespace lut_engine::color::simd {

// ===========================================================================
// 跨平台 SoA SIMD 抽象层（x86 AVX2 8-wide / ARM64 NEON 4-wide / 标量 4-wide）
// 无除法 log2/exp2 FMA 核 + 128-bit 顶点四面体插值后转置，零堆分配、零动态全局初始化
// ===========================================================================

#if defined(LUT_SIMD_AVX2)
inline constexpr uint32_t kSimdWidth = 8u;

struct SimdFloat {
    __m256 v;
};

struct SimdInt {
    __m256i v;
};

struct SimdMask {
    __m256 v;
};

LUT_FORCEINLINE SimdFloat Splat(float x) noexcept { return {_mm256_set1_ps(x)}; }
LUT_FORCEINLINE SimdInt SplatI(int32_t x) noexcept { return {_mm256_set1_epi32(x)}; }
LUT_FORCEINLINE SimdFloat Load(const float* p) noexcept { return {_mm256_loadu_ps(p)}; }
LUT_FORCEINLINE void Store(float* p, SimdFloat a) noexcept { _mm256_storeu_ps(p, a.v); }
LUT_FORCEINLINE void StoreI(int32_t* p, SimdInt a) noexcept { _mm256_storeu_si256(reinterpret_cast<__m256i*>(p), a.v); }

LUT_FORCEINLINE SimdFloat Add(SimdFloat a, SimdFloat b) noexcept { return {_mm256_add_ps(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Sub(SimdFloat a, SimdFloat b) noexcept { return {_mm256_sub_ps(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Mul(SimdFloat a, SimdFloat b) noexcept { return {_mm256_mul_ps(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Div(SimdFloat a, SimdFloat b) noexcept { return {_mm256_div_ps(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat FastRcp(SimdFloat b) noexcept {
    const __m256 r = _mm256_rcp_ps(b.v);
    // 1 次 Newton-Raphson 迭代达到 FP32 ~23-bit 精度
    return {_mm256_mul_ps(r, _mm256_fnmadd_ps(b.v, r, _mm256_set1_ps(2.0f)))};
}
LUT_FORCEINLINE SimdFloat FastRsqrt(SimdFloat x) noexcept {
    const __m256 r = _mm256_rsqrt_ps(x.v);
    const __m256 hx = _mm256_mul_ps(_mm256_set1_ps(0.5f), x.v);
    return {_mm256_mul_ps(r, _mm256_fnmadd_ps(hx, _mm256_mul_ps(r, r), _mm256_set1_ps(1.5f)))};
}
LUT_FORCEINLINE SimdFloat FastSqrtPos(SimdFloat x) noexcept {
    const __m256 pos = _mm256_cmp_ps(x.v, _mm256_setzero_ps(), _CMP_GT_OQ);
    return {_mm256_and_ps(pos, Mul(x, FastRsqrt(x)).v)};
}
LUT_FORCEINLINE SimdFloat Fma(SimdFloat a, SimdFloat b, SimdFloat c) noexcept { return {_mm256_fmadd_ps(a.v, b.v, c.v)}; }
LUT_FORCEINLINE SimdFloat Fnma(SimdFloat a, SimdFloat b, SimdFloat c) noexcept { return {_mm256_fnmadd_ps(a.v, b.v, c.v)}; }
LUT_FORCEINLINE SimdFloat Min(SimdFloat a, SimdFloat b) noexcept { return {_mm256_min_ps(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Max(SimdFloat a, SimdFloat b) noexcept { return {_mm256_max_ps(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Sqrt(SimdFloat a) noexcept { return {_mm256_sqrt_ps(a.v)}; }
LUT_FORCEINLINE SimdFloat RoundNearest(SimdFloat a) noexcept {
    return {_mm256_round_ps(a.v, _MM_FROUND_TO_NEAREST_INT | _MM_FROUND_NO_EXC)};
}
LUT_FORCEINLINE SimdFloat Trunc(SimdFloat a) noexcept {
    return {_mm256_round_ps(a.v, _MM_FROUND_TO_ZERO | _MM_FROUND_NO_EXC)};
}

LUT_FORCEINLINE SimdMask CmpLt(SimdFloat a, SimdFloat b) noexcept { return {_mm256_cmp_ps(a.v, b.v, _CMP_LT_OQ)}; }
LUT_FORCEINLINE SimdMask CmpLe(SimdFloat a, SimdFloat b) noexcept { return {_mm256_cmp_ps(a.v, b.v, _CMP_LE_OQ)}; }
LUT_FORCEINLINE SimdMask CmpGt(SimdFloat a, SimdFloat b) noexcept { return {_mm256_cmp_ps(a.v, b.v, _CMP_GT_OQ)}; }
LUT_FORCEINLINE SimdMask CmpGe(SimdFloat a, SimdFloat b) noexcept { return {_mm256_cmp_ps(a.v, b.v, _CMP_GE_OQ)}; }

LUT_FORCEINLINE SimdFloat Select(SimdMask m, SimdFloat t_val, SimdFloat f_val) noexcept {
    return {_mm256_blendv_ps(f_val.v, t_val.v, m.v)};
}
LUT_FORCEINLINE SimdInt SelectI(SimdMask m, SimdInt t_val, SimdInt f_val) noexcept {
    return {_mm256_castps_si256(_mm256_blendv_ps(
        _mm256_castsi256_ps(f_val.v), _mm256_castsi256_ps(t_val.v), m.v))};
}

LUT_FORCEINLINE SimdMask MaskAnd(SimdMask a, SimdMask b) noexcept { return {_mm256_and_ps(a.v, b.v)}; }
LUT_FORCEINLINE SimdMask MaskOr(SimdMask a, SimdMask b) noexcept { return {_mm256_or_ps(a.v, b.v)}; }
LUT_FORCEINLINE SimdMask MaskAndNot(SimdMask not_a, SimdMask b) noexcept { return {_mm256_andnot_ps(not_a.v, b.v)}; }
LUT_FORCEINLINE SimdMask MaskNot(SimdMask a) noexcept {
    return {_mm256_xor_ps(a.v, _mm256_castsi256_ps(_mm256_set1_epi32(-1)))};
}

LUT_FORCEINLINE int Movemask(SimdMask m) noexcept { return _mm256_movemask_ps(m.v); }
LUT_FORCEINLINE bool Any(SimdMask m) noexcept { return _mm256_movemask_ps(m.v) != 0; }

LUT_FORCEINLINE SimdFloat BitAnd(SimdFloat a, SimdInt mask) noexcept {
    return {_mm256_and_ps(a.v, _mm256_castsi256_ps(mask.v))};
}
LUT_FORCEINLINE SimdFloat BitOr(SimdFloat a, SimdFloat b) noexcept { return {_mm256_or_ps(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Abs(SimdFloat a) noexcept {
    return {_mm256_andnot_ps(_mm256_set1_ps(-0.0f), a.v)};
}

LUT_FORCEINLINE SimdInt BitCastToInt(SimdFloat a) noexcept { return {_mm256_castps_si256(a.v)}; }
LUT_FORCEINLINE SimdFloat BitCastToFloat(SimdInt a) noexcept { return {_mm256_castsi256_ps(a.v)}; }
LUT_FORCEINLINE SimdInt ToInt(SimdFloat a) noexcept { return {_mm256_cvttps_epi32(a.v)}; }
LUT_FORCEINLINE SimdInt RoundToInt(SimdFloat a) noexcept { return {_mm256_cvtps_epi32(a.v)}; }
LUT_FORCEINLINE SimdFloat ToFloat(SimdInt a) noexcept { return {_mm256_cvtepi32_ps(a.v)}; }
LUT_FORCEINLINE SimdInt AddI(SimdInt a, SimdInt b) noexcept { return {_mm256_add_epi32(a.v, b.v)}; }
LUT_FORCEINLINE SimdInt SubI(SimdInt a, SimdInt b) noexcept { return {_mm256_sub_epi32(a.v, b.v)}; }
LUT_FORCEINLINE SimdInt MulI(SimdInt a, SimdInt b) noexcept { return {_mm256_mullo_epi32(a.v, b.v)}; }
LUT_FORCEINLINE SimdInt AndI(SimdInt a, SimdInt b) noexcept { return {_mm256_and_si256(a.v, b.v)}; }
LUT_FORCEINLINE SimdInt MinI(SimdInt a, SimdInt b) noexcept { return {_mm256_min_epi32(a.v, b.v)}; }
template<int N>
LUT_FORCEINLINE SimdInt ShiftLeftI(SimdInt a) noexcept { return {_mm256_slli_epi32(a.v, N)}; }
template<int N>
LUT_FORCEINLINE SimdInt ShiftRightArithI(SimdInt a) noexcept { return {_mm256_srai_epi32(a.v, N)}; }
LUT_FORCEINLINE SimdInt MulHiU16In32(SimdInt a, SimdInt b) noexcept {
    return {_mm256_mulhi_epu16(a.v, b.v)};
}
LUT_FORCEINLINE SimdMask CmpGtI(SimdInt a, SimdInt b) noexcept {
    return {_mm256_castsi256_ps(_mm256_cmpgt_epi32(a.v, b.v))};
}
LUT_FORCEINLINE SimdFloat TableLookup8(const float (&tab)[8], SimdInt idx) noexcept {
    return {_mm256_permutevar8x32_ps(_mm256_loadu_ps(tab), idx.v)};
}

LUT_FORCEINLINE SimdFloat MulU32Div3Seed(SimdInt bits) noexcept {
    const __m256i mul = _mm256_set1_epi32(static_cast<int32_t>(0xAAAAAAABu));
    const __m256i even = _mm256_srli_epi64(_mm256_mul_epu32(bits.v, mul), 33);
    const __m256i odd = _mm256_srli_epi64(_mm256_mul_epu32(_mm256_srli_epi64(bits.v, 32), mul), 33);
    const __m256i q = _mm256_or_si256(even, _mm256_slli_epi64(odd, 32));
    return {_mm256_castsi256_ps(_mm256_sub_epi32(_mm256_set1_epi32(0x54a1be00), q))};
}

LUT_FORCEINLINE SimdFloat MulU32Div5Seed(SimdInt bits) noexcept {
    const __m256i mul = _mm256_set1_epi32(static_cast<int32_t>(0xCCCCCCCDu));
    const __m256i even = _mm256_srli_epi64(_mm256_mul_epu32(bits.v, mul), 34);
    const __m256i odd = _mm256_srli_epi64(_mm256_mul_epu32(_mm256_srli_epi64(bits.v, 32), mul), 34);
    const __m256i q = _mm256_or_si256(even, _mm256_slli_epi64(odd, 32));
    return {_mm256_castsi256_ps(_mm256_sub_epi32(_mm256_set1_epi32(0x4c2e9800), q))};
}

#elif defined(LUT_SIMD_NEON)
inline constexpr uint32_t kSimdWidth = 4u;

struct SimdFloat {
    float32x4_t v;
};

struct SimdInt {
    int32x4_t v;
};

struct SimdMask {
    uint32x4_t v;
};

LUT_FORCEINLINE SimdFloat Splat(float x) noexcept { return {vdupq_n_f32(x)}; }
LUT_FORCEINLINE SimdInt SplatI(int32_t x) noexcept { return {vdupq_n_s32(x)}; }
LUT_FORCEINLINE SimdFloat Load(const float* p) noexcept { return {vld1q_f32(p)}; }
LUT_FORCEINLINE void Store(float* p, SimdFloat a) noexcept { vst1q_f32(p, a.v); }
LUT_FORCEINLINE void StoreI(int32_t* p, SimdInt a) noexcept { vst1q_s32(p, a.v); }

LUT_FORCEINLINE SimdFloat Add(SimdFloat a, SimdFloat b) noexcept { return {vaddq_f32(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Sub(SimdFloat a, SimdFloat b) noexcept { return {vsubq_f32(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Mul(SimdFloat a, SimdFloat b) noexcept { return {vmulq_f32(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Div(SimdFloat a, SimdFloat b) noexcept { return {vdivq_f32(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat FastRcp(SimdFloat b) noexcept {
    float32x4_t r = vrecpeq_f32(b.v);
    r = vmulq_f32(r, vrecpsq_f32(b.v, r));
    r = vmulq_f32(r, vrecpsq_f32(b.v, r));
    return {r};
}
LUT_FORCEINLINE SimdFloat FastRsqrt(SimdFloat x) noexcept {
    float32x4_t r = vrsqrteq_f32(x.v);
    r = vmulq_f32(r, vrsqrtsq_f32(x.v, vmulq_f32(r, r)));
    r = vmulq_f32(r, vrsqrtsq_f32(x.v, vmulq_f32(r, r)));
    return {r};
}
LUT_FORCEINLINE SimdFloat FastSqrtPos(SimdFloat x) noexcept { return {vsqrtq_f32(x.v)}; }
LUT_FORCEINLINE SimdFloat Fma(SimdFloat a, SimdFloat b, SimdFloat c) noexcept { return {vfmaq_f32(c.v, a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Fnma(SimdFloat a, SimdFloat b, SimdFloat c) noexcept { return {vfmsq_f32(c.v, a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Min(SimdFloat a, SimdFloat b) noexcept { return {vminq_f32(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Max(SimdFloat a, SimdFloat b) noexcept { return {vmaxq_f32(a.v, b.v)}; }
LUT_FORCEINLINE SimdFloat Sqrt(SimdFloat a) noexcept { return {vsqrtq_f32(a.v)}; }
LUT_FORCEINLINE SimdFloat RoundNearest(SimdFloat a) noexcept { return {vrndnq_f32(a.v)}; }
LUT_FORCEINLINE SimdFloat Trunc(SimdFloat a) noexcept { return {vrndq_f32(a.v)}; }

LUT_FORCEINLINE SimdMask CmpLt(SimdFloat a, SimdFloat b) noexcept { return {vcltq_f32(a.v, b.v)}; }
LUT_FORCEINLINE SimdMask CmpLe(SimdFloat a, SimdFloat b) noexcept { return {vcleq_f32(a.v, b.v)}; }
LUT_FORCEINLINE SimdMask CmpGt(SimdFloat a, SimdFloat b) noexcept { return {vcgtq_f32(a.v, b.v)}; }
LUT_FORCEINLINE SimdMask CmpGe(SimdFloat a, SimdFloat b) noexcept { return {vcgeq_f32(a.v, b.v)}; }

LUT_FORCEINLINE SimdFloat Select(SimdMask m, SimdFloat t_val, SimdFloat f_val) noexcept {
    return {vbslq_f32(m.v, t_val.v, f_val.v)};
}
LUT_FORCEINLINE SimdInt SelectI(SimdMask m, SimdInt t_val, SimdInt f_val) noexcept {
    return {vbslq_s32(m.v, t_val.v, f_val.v)};
}

LUT_FORCEINLINE SimdMask MaskAnd(SimdMask a, SimdMask b) noexcept { return {vandq_u32(a.v, b.v)}; }
LUT_FORCEINLINE SimdMask MaskOr(SimdMask a, SimdMask b) noexcept { return {vorrq_u32(a.v, b.v)}; }
LUT_FORCEINLINE SimdMask MaskAndNot(SimdMask not_a, SimdMask b) noexcept { return {vbicq_u32(b.v, not_a.v)}; }
LUT_FORCEINLINE SimdMask MaskNot(SimdMask a) noexcept { return {vmvnq_u32(a.v)}; }

LUT_FORCEINLINE int Movemask(SimdMask m) noexcept {
    static constexpr uint32_t kBits[4] = {1u, 2u, 4u, 8u};
    const uint32x4_t masked = vandq_u32(m.v, vld1q_u32(kBits));
    return static_cast<int>(vaddvq_u32(masked));
}
LUT_FORCEINLINE bool Any(SimdMask m) noexcept { return vmaxvq_u32(m.v) != 0u; }

LUT_FORCEINLINE SimdFloat BitAnd(SimdFloat a, SimdInt mask) noexcept {
    return {vreinterpretq_f32_s32(vandq_s32(vreinterpretq_s32_f32(a.v), mask.v))};
}
LUT_FORCEINLINE SimdFloat BitOr(SimdFloat a, SimdFloat b) noexcept {
    return {vreinterpretq_f32_u32(vorrq_u32(vreinterpretq_u32_f32(a.v), vreinterpretq_u32_f32(b.v)))};
}
LUT_FORCEINLINE SimdFloat Abs(SimdFloat a) noexcept { return {vabsq_f32(a.v)}; }

LUT_FORCEINLINE SimdInt BitCastToInt(SimdFloat a) noexcept { return {vreinterpretq_s32_f32(a.v)}; }
LUT_FORCEINLINE SimdFloat BitCastToFloat(SimdInt a) noexcept { return {vreinterpretq_f32_s32(a.v)}; }
LUT_FORCEINLINE SimdInt ToInt(SimdFloat a) noexcept { return {vcvtq_s32_f32(a.v)}; }
LUT_FORCEINLINE SimdInt RoundToInt(SimdFloat a) noexcept { return {vcvtnq_s32_f32(a.v)}; }
LUT_FORCEINLINE SimdFloat ToFloat(SimdInt a) noexcept { return {vcvtq_f32_s32(a.v)}; }
LUT_FORCEINLINE SimdInt AddI(SimdInt a, SimdInt b) noexcept { return {vaddq_s32(a.v, b.v)}; }
LUT_FORCEINLINE SimdInt SubI(SimdInt a, SimdInt b) noexcept { return {vsubq_s32(a.v, b.v)}; }
LUT_FORCEINLINE SimdInt MulI(SimdInt a, SimdInt b) noexcept { return {vmulq_s32(a.v, b.v)}; }
LUT_FORCEINLINE SimdInt AndI(SimdInt a, SimdInt b) noexcept { return {vandq_s32(a.v, b.v)}; }
LUT_FORCEINLINE SimdInt MinI(SimdInt a, SimdInt b) noexcept { return {vminq_s32(a.v, b.v)}; }
template<int N>
LUT_FORCEINLINE SimdInt ShiftLeftI(SimdInt a) noexcept { return {vshlq_n_s32(a.v, N)}; }
template<int N>
LUT_FORCEINLINE SimdInt ShiftRightArithI(SimdInt a) noexcept { return {vshrq_n_s32(a.v, N)}; }
LUT_FORCEINLINE SimdInt MulHiU16In32(SimdInt a, SimdInt b) noexcept {
    return {vreinterpretq_s32_u32(vshrq_n_u32(
        vmulq_u32(vreinterpretq_u32_s32(a.v), vreinterpretq_u32_s32(b.v)), 16))};
}
LUT_FORCEINLINE SimdMask CmpGtI(SimdInt a, SimdInt b) noexcept {
    return {vcgtq_s32(a.v, b.v)};
}
LUT_FORCEINLINE SimdFloat TableLookup8(const float (&tab)[8], SimdInt idx) noexcept {
    int32_t lanes[4];
    vst1q_s32(lanes, idx.v);
    const float vals[4] = {
        tab[lanes[0] & 7], tab[lanes[1] & 7], tab[lanes[2] & 7], tab[lanes[3] & 7]
    };
    return {vld1q_f32(vals)};
}

LUT_FORCEINLINE SimdFloat MulU32Div3Seed(SimdInt bits) noexcept {
    const uint32x4_t u = vreinterpretq_u32_s32(bits.v);
    const uint32x2_t mul = vdup_n_u32(0xAAAAAAABu);
    const uint64x2_t lo = vshrq_n_u64(vmull_u32(vget_low_u32(u), mul), 33);
    const uint64x2_t hi = vshrq_n_u64(vmull_u32(vget_high_u32(u), mul), 33);
    const uint32x4_t q = vcombine_u32(vmovn_u64(lo), vmovn_u64(hi));
    return {vreinterpretq_f32_u32(vsubq_u32(vdupq_n_u32(0x54a1be00u), q))};
}

LUT_FORCEINLINE SimdFloat MulU32Div5Seed(SimdInt bits) noexcept {
    const uint32x4_t u = vreinterpretq_u32_s32(bits.v);
    const uint32x2_t mul = vdup_n_u32(0xCCCCCCCDu);
    const uint64x2_t lo = vshrq_n_u64(vmull_u32(vget_low_u32(u), mul), 34);
    const uint64x2_t hi = vshrq_n_u64(vmull_u32(vget_high_u32(u), mul), 34);
    const uint32x4_t q = vcombine_u32(vmovn_u64(lo), vmovn_u64(hi));
    return {vreinterpretq_f32_u32(vsubq_u32(vdupq_n_u32(0x4c2e9800u), q))};
}

#else
inline constexpr uint32_t kSimdWidth = 4u;

struct SimdFloat {
    float v[4];
};

struct SimdInt {
    int32_t v[4];
};

struct SimdMask {
    uint32_t v[4];
};

LUT_FORCEINLINE SimdFloat Splat(float x) noexcept { return {{x, x, x, x}}; }
LUT_FORCEINLINE SimdInt SplatI(int32_t x) noexcept { return {{x, x, x, x}}; }
LUT_FORCEINLINE SimdFloat Load(const float* p) noexcept { return {{p[0], p[1], p[2], p[3]}}; }
LUT_FORCEINLINE void Store(float* p, SimdFloat a) noexcept {
    for (uint32_t i = 0; i < 4u; ++i) p[i] = a.v[i];
}
LUT_FORCEINLINE void StoreI(int32_t* p, SimdInt a) noexcept {
    for (uint32_t i = 0; i < 4u; ++i) p[i] = a.v[i];
}

LUT_FORCEINLINE SimdFloat Add(SimdFloat a, SimdFloat b) noexcept {
    return {{a.v[0] + b.v[0], a.v[1] + b.v[1], a.v[2] + b.v[2], a.v[3] + b.v[3]}};
}
LUT_FORCEINLINE SimdFloat Sub(SimdFloat a, SimdFloat b) noexcept {
    return {{a.v[0] - b.v[0], a.v[1] - b.v[1], a.v[2] - b.v[2], a.v[3] - b.v[3]}};
}
LUT_FORCEINLINE SimdFloat Mul(SimdFloat a, SimdFloat b) noexcept {
    return {{a.v[0] * b.v[0], a.v[1] * b.v[1], a.v[2] * b.v[2], a.v[3] * b.v[3]}};
}
LUT_FORCEINLINE SimdFloat Div(SimdFloat a, SimdFloat b) noexcept {
    return {{a.v[0] / b.v[0], a.v[1] / b.v[1], a.v[2] / b.v[2], a.v[3] / b.v[3]}};
}
LUT_FORCEINLINE SimdFloat FastRcp(SimdFloat b) noexcept {
    return {{1.0f / b.v[0], 1.0f / b.v[1], 1.0f / b.v[2], 1.0f / b.v[3]}};
}
LUT_FORCEINLINE SimdFloat FastRsqrt(SimdFloat x) noexcept {
    return {{1.0f / std::sqrt(x.v[0]), 1.0f / std::sqrt(x.v[1]),
             1.0f / std::sqrt(x.v[2]), 1.0f / std::sqrt(x.v[3])}};
}
LUT_FORCEINLINE SimdFloat FastSqrtPos(SimdFloat x) noexcept {
    return {{std::sqrt(x.v[0]), std::sqrt(x.v[1]), std::sqrt(x.v[2]), std::sqrt(x.v[3])}};
}
LUT_FORCEINLINE SimdFloat Fma(SimdFloat a, SimdFloat b, SimdFloat c) noexcept {
    return {{std::fma(a.v[0], b.v[0], c.v[0]), std::fma(a.v[1], b.v[1], c.v[1]),
             std::fma(a.v[2], b.v[2], c.v[2]), std::fma(a.v[3], b.v[3], c.v[3])}};
}
LUT_FORCEINLINE SimdFloat Fnma(SimdFloat a, SimdFloat b, SimdFloat c) noexcept {
    return {{std::fma(-a.v[0], b.v[0], c.v[0]), std::fma(-a.v[1], b.v[1], c.v[1]),
             std::fma(-a.v[2], b.v[2], c.v[2]), std::fma(-a.v[3], b.v[3], c.v[3])}};
}
LUT_FORCEINLINE SimdFloat Min(SimdFloat a, SimdFloat b) noexcept {
    return {{a.v[0] < b.v[0] ? a.v[0] : b.v[0], a.v[1] < b.v[1] ? a.v[1] : b.v[1],
             a.v[2] < b.v[2] ? a.v[2] : b.v[2], a.v[3] < b.v[3] ? a.v[3] : b.v[3]}};
}
LUT_FORCEINLINE SimdFloat Max(SimdFloat a, SimdFloat b) noexcept {
    return {{a.v[0] > b.v[0] ? a.v[0] : b.v[0], a.v[1] > b.v[1] ? a.v[1] : b.v[1],
             a.v[2] > b.v[2] ? a.v[2] : b.v[2], a.v[3] > b.v[3] ? a.v[3] : b.v[3]}};
}
LUT_FORCEINLINE SimdFloat Sqrt(SimdFloat a) noexcept {
    return {{std::sqrt(a.v[0]), std::sqrt(a.v[1]), std::sqrt(a.v[2]), std::sqrt(a.v[3])}};
}
LUT_FORCEINLINE SimdFloat RoundNearest(SimdFloat a) noexcept {
    return {{std::rint(a.v[0]), std::rint(a.v[1]),
             std::rint(a.v[2]), std::rint(a.v[3])}};
}
LUT_FORCEINLINE SimdFloat Trunc(SimdFloat a) noexcept {
    return {{std::trunc(a.v[0]), std::trunc(a.v[1]), std::trunc(a.v[2]), std::trunc(a.v[3])}};
}

LUT_FORCEINLINE SimdMask CmpLt(SimdFloat a, SimdFloat b) noexcept {
    return {{a.v[0] < b.v[0] ? ~0u : 0u, a.v[1] < b.v[1] ? ~0u : 0u,
             a.v[2] < b.v[2] ? ~0u : 0u, a.v[3] < b.v[3] ? ~0u : 0u}};
}
LUT_FORCEINLINE SimdMask CmpLe(SimdFloat a, SimdFloat b) noexcept {
    return {{a.v[0] <= b.v[0] ? ~0u : 0u, a.v[1] <= b.v[1] ? ~0u : 0u,
             a.v[2] <= b.v[2] ? ~0u : 0u, a.v[3] <= b.v[3] ? ~0u : 0u}};
}
LUT_FORCEINLINE SimdMask CmpGt(SimdFloat a, SimdFloat b) noexcept {
    return {{a.v[0] > b.v[0] ? ~0u : 0u, a.v[1] > b.v[1] ? ~0u : 0u,
             a.v[2] > b.v[2] ? ~0u : 0u, a.v[3] > b.v[3] ? ~0u : 0u}};
}
LUT_FORCEINLINE SimdMask CmpGe(SimdFloat a, SimdFloat b) noexcept {
    return {{a.v[0] >= b.v[0] ? ~0u : 0u, a.v[1] >= b.v[1] ? ~0u : 0u,
             a.v[2] >= b.v[2] ? ~0u : 0u, a.v[3] >= b.v[3] ? ~0u : 0u}};
}

LUT_FORCEINLINE SimdFloat Select(SimdMask m, SimdFloat t_val, SimdFloat f_val) noexcept {
    return {{m.v[0] ? t_val.v[0] : f_val.v[0], m.v[1] ? t_val.v[1] : f_val.v[1],
             m.v[2] ? t_val.v[2] : f_val.v[2], m.v[3] ? t_val.v[3] : f_val.v[3]}};
}
LUT_FORCEINLINE SimdInt SelectI(SimdMask m, SimdInt t_val, SimdInt f_val) noexcept {
    return {{m.v[0] ? t_val.v[0] : f_val.v[0], m.v[1] ? t_val.v[1] : f_val.v[1],
             m.v[2] ? t_val.v[2] : f_val.v[2], m.v[3] ? t_val.v[3] : f_val.v[3]}};
}

LUT_FORCEINLINE SimdMask MaskAnd(SimdMask a, SimdMask b) noexcept {
    return {{a.v[0] & b.v[0], a.v[1] & b.v[1], a.v[2] & b.v[2], a.v[3] & b.v[3]}};
}
LUT_FORCEINLINE SimdMask MaskOr(SimdMask a, SimdMask b) noexcept {
    return {{a.v[0] | b.v[0], a.v[1] | b.v[1], a.v[2] | b.v[2], a.v[3] | b.v[3]}};
}
LUT_FORCEINLINE SimdMask MaskAndNot(SimdMask not_a, SimdMask b) noexcept {
    return {{~not_a.v[0] & b.v[0], ~not_a.v[1] & b.v[1],
             ~not_a.v[2] & b.v[2], ~not_a.v[3] & b.v[3]}};
}
LUT_FORCEINLINE SimdMask MaskNot(SimdMask a) noexcept {
    return {{~a.v[0], ~a.v[1], ~a.v[2], ~a.v[3]}};
}

LUT_FORCEINLINE int Movemask(SimdMask m) noexcept {
    return (m.v[0] ? 1 : 0) | (m.v[1] ? 2 : 0) | (m.v[2] ? 4 : 0) | (m.v[3] ? 8 : 0);
}
LUT_FORCEINLINE bool Any(SimdMask m) noexcept { return (m.v[0] | m.v[1] | m.v[2] | m.v[3]) != 0u; }

LUT_FORCEINLINE SimdInt BitCastToInt(SimdFloat a) noexcept {
    SimdInt out{};
    std::memcpy(out.v, a.v, sizeof(out.v));
    return out;
}
LUT_FORCEINLINE SimdFloat BitCastToFloat(SimdInt a) noexcept {
    SimdFloat out{};
    std::memcpy(out.v, a.v, sizeof(out.v));
    return out;
}
LUT_FORCEINLINE SimdFloat BitAnd(SimdFloat a, SimdInt mask) noexcept {
    SimdInt ai = BitCastToInt(a);
    for (uint32_t i = 0; i < 4u; ++i) ai.v[i] &= mask.v[i];
    return BitCastToFloat(ai);
}
LUT_FORCEINLINE SimdFloat BitOr(SimdFloat a, SimdFloat b) noexcept {
    SimdInt ai = BitCastToInt(a);
    const SimdInt bi = BitCastToInt(b);
    for (uint32_t i = 0; i < 4u; ++i) ai.v[i] |= bi.v[i];
    return BitCastToFloat(ai);
}
LUT_FORCEINLINE SimdFloat Abs(SimdFloat a) noexcept {
    return {{std::fabs(a.v[0]), std::fabs(a.v[1]), std::fabs(a.v[2]), std::fabs(a.v[3])}};
}

LUT_FORCEINLINE SimdInt ToInt(SimdFloat a) noexcept {
    return {{static_cast<int32_t>(a.v[0]), static_cast<int32_t>(a.v[1]),
             static_cast<int32_t>(a.v[2]), static_cast<int32_t>(a.v[3])}};
}
LUT_FORCEINLINE SimdInt RoundToInt(SimdFloat a) noexcept {
    return {{static_cast<int32_t>(std::rint(a.v[0])), static_cast<int32_t>(std::rint(a.v[1])),
             static_cast<int32_t>(std::rint(a.v[2])), static_cast<int32_t>(std::rint(a.v[3]))}};
}
LUT_FORCEINLINE SimdFloat ToFloat(SimdInt a) noexcept {
    return {{static_cast<float>(a.v[0]), static_cast<float>(a.v[1]),
             static_cast<float>(a.v[2]), static_cast<float>(a.v[3])}};
}
LUT_FORCEINLINE SimdInt AddI(SimdInt a, SimdInt b) noexcept {
    return {{a.v[0] + b.v[0], a.v[1] + b.v[1], a.v[2] + b.v[2], a.v[3] + b.v[3]}};
}
LUT_FORCEINLINE SimdInt SubI(SimdInt a, SimdInt b) noexcept {
    return {{a.v[0] - b.v[0], a.v[1] - b.v[1], a.v[2] - b.v[2], a.v[3] - b.v[3]}};
}
LUT_FORCEINLINE SimdInt MulI(SimdInt a, SimdInt b) noexcept {
    return {{a.v[0] * b.v[0], a.v[1] * b.v[1], a.v[2] * b.v[2], a.v[3] * b.v[3]}};
}
LUT_FORCEINLINE SimdInt AndI(SimdInt a, SimdInt b) noexcept {
    return {{a.v[0] & b.v[0], a.v[1] & b.v[1], a.v[2] & b.v[2], a.v[3] & b.v[3]}};
}
LUT_FORCEINLINE SimdInt MinI(SimdInt a, SimdInt b) noexcept {
    return {{a.v[0] < b.v[0] ? a.v[0] : b.v[0], a.v[1] < b.v[1] ? a.v[1] : b.v[1],
             a.v[2] < b.v[2] ? a.v[2] : b.v[2], a.v[3] < b.v[3] ? a.v[3] : b.v[3]}};
}
template<int N>
LUT_FORCEINLINE SimdInt ShiftLeftI(SimdInt a) noexcept {
    return {{static_cast<int32_t>(static_cast<uint32_t>(a.v[0]) << N),
             static_cast<int32_t>(static_cast<uint32_t>(a.v[1]) << N),
             static_cast<int32_t>(static_cast<uint32_t>(a.v[2]) << N),
             static_cast<int32_t>(static_cast<uint32_t>(a.v[3]) << N)}};
}
template<int N>
LUT_FORCEINLINE SimdInt ShiftRightArithI(SimdInt a) noexcept {
    return {{a.v[0] >> N, a.v[1] >> N, a.v[2] >> N, a.v[3] >> N}};
}
LUT_FORCEINLINE SimdInt MulHiU16In32(SimdInt a, SimdInt b) noexcept {
    SimdInt r;
    for (uint32_t i = 0u; i < 4u; ++i) {
        r.v[i] = static_cast<int32_t>(
            (static_cast<uint32_t>(a.v[i]) * static_cast<uint32_t>(b.v[i])) >> 16u);
    }
    return r;
}
LUT_FORCEINLINE SimdMask CmpGtI(SimdInt a, SimdInt b) noexcept {
    return {{
        a.v[0] > b.v[0] ? 0xFFFFFFFFu : 0u,
        a.v[1] > b.v[1] ? 0xFFFFFFFFu : 0u,
        a.v[2] > b.v[2] ? 0xFFFFFFFFu : 0u,
        a.v[3] > b.v[3] ? 0xFFFFFFFFu : 0u,
    }};
}
LUT_FORCEINLINE SimdFloat TableLookup8(const float (&tab)[8], SimdInt idx) noexcept {
    return {{
        tab[idx.v[0] & 7], tab[idx.v[1] & 7], tab[idx.v[2] & 7], tab[idx.v[3] & 7]
    }};
}

LUT_FORCEINLINE SimdFloat MulU32Div3Seed(SimdInt bits) noexcept {
    SimdInt out{};
    for (uint32_t i = 0; i < 4u; ++i) {
        const uint32_t u = static_cast<uint32_t>(bits.v[i]);
        const uint32_t q = static_cast<uint32_t>((static_cast<uint64_t>(u) * 0xAAAAAAABull) >> 33u);
        out.v[i] = static_cast<int32_t>(0x54a1be00u - q);
    }
    return BitCastToFloat(out);
}

LUT_FORCEINLINE SimdFloat MulU32Div5Seed(SimdInt bits) noexcept {
    SimdInt out{};
    for (uint32_t i = 0; i < 4u; ++i) {
        const uint32_t u = static_cast<uint32_t>(bits.v[i]);
        const uint32_t q = static_cast<uint32_t>((static_cast<uint64_t>(u) * 0xCCCCCCCDull) >> 34u);
        out.v[i] = static_cast<int32_t>(0x4c2e9800u - q);
    }
    return BitCastToFloat(out);
}
#endif

// ===========================================================================
// 公共 SoA Vec3f 组合与 FMA 无除法超越函数核
// ===========================================================================

struct SimdVec3 {
    SimdFloat r;
    SimdFloat g;
    SimdFloat b;
};

LUT_FORCEINLINE SimdFloat Clamp01(SimdFloat x) noexcept {
    const SimdFloat zero = Splat(0.0f);
    const SimdFloat one = Splat(1.0f);
    // NaN 安全：x > 0 失败时落入 0
    return Min(Select(CmpGt(x, zero), x, zero), one);
}

LUT_FORCEINLINE SimdVec3 Clamp01Vec3(SimdVec3 c) noexcept {
    return {Clamp01(c.r), Clamp01(c.g), Clamp01(c.b)};
}

/// 无除法 FMA log2(x)（正有限输入，误差 < 5e-8）
LUT_FORCEINLINE SimdFloat FastLog2(SimdFloat x) noexcept {
    const SimdInt adj = SubI(BitCastToInt(x), SplatI(0x3f3504f3));
    const SimdInt exp = ShiftRightArithI<23>(adj);
    const SimdFloat m = BitCastToFloat(AddI(AndI(adj, SplatI(0x007fffff)), SplatI(0x3f3504f3)));
    const SimdFloat f = Sub(m, Splat(1.0f));
    const SimdFloat f2 = Mul(f, f);
    const SimdFloat f4 = Mul(f2, f2);

    // Estrin 并行树求解 8 阶 Chebyshev 多项式（log2(1+f)/f on [sqrt(0.5)-1, sqrt(2)-1]）
    const SimdFloat p01 = Fma(f, Splat(-0.721347451f), Splat(1.44269502f));
    const SimdFloat p23 = Fma(f, Splat(-0.360693276f), Splat(0.480910748f));
    const SimdFloat p45 = Fma(f, Splat(-0.239169881f), Splat(0.287903249f));
    const SimdFloat p67 = Fma(f, Splat(-0.205861881f), Splat(0.216078222f));
    const SimdFloat p03 = Fma(f2, p23, p01);
    const SimdFloat p68 = Fma(f2, Splat(0.123109683f), p67);
    const SimdFloat p48 = Fma(f2, p68, p45);
    const SimdFloat p = Fma(f4, p48, p03);
    return Fma(f, p, ToFloat(exp));
}

/// 无除法 FMA exp2(y)（y 夹紧至 [-126, 127]，防止负偏置移位符号翻转与溢出）
LUT_FORCEINLINE SimdFloat FastExp2(SimdFloat y) noexcept {
    y = Min(Max(y, Splat(-126.0f)), Splat(127.0f));
    const SimdFloat n = RoundNearest(y);
    const SimdFloat r = Sub(y, n);
    const SimdFloat r2 = Mul(r, r);
    const SimdFloat r4 = Mul(r2, r2);

    const SimdFloat p01 = Fma(r, Splat(0.693147182f), Splat(1.0f));
    const SimdFloat p23 = Fma(r, Splat(0.0555032715f), Splat(0.240226507f));
    const SimdFloat p45 = Fma(r, Splat(0.0013400428f), Splat(0.00961805694f));
    const SimdFloat p03 = Fma(r2, p23, p01);
    const SimdFloat p46 = Fma(r2, Splat(0.000154614449f), p45);
    const SimdFloat p = Fma(r4, p46, p03);

    const SimdInt scale_bits = ShiftLeftI<23>(AddI(RoundToInt(n), SplatI(127)));
    return Mul(BitCastToFloat(scale_bits), p);
}

LUT_FORCEINLINE SimdFloat EncodeRec709ChannelSoA(SimdFloat linear) noexcept {
    const SimdFloat x = Clamp01(linear);
    const SimdFloat lin_seg = Mul(Splat(4.5f), x);
    const SimdFloat safe_x = Max(x, Splat(k709LinearCut));
    const SimdFloat s1 = Mul(safe_x, FastRsqrt(safe_x));
    const SimdFloat q = Mul(s1, FastRsqrt(s1));
    const SimdFloat q2 = Mul(q, q);
    const SimdFloat q4 = Mul(q2, q2);
    const SimdFloat p01 = Fma(q, Splat(0.0803798139f), Splat(-0.102653213f));
    const SimdFloat p23 = Fma(q, Splat(-0.445028663f), Splat(1.28215933f));
    const SimdFloat p45 = Fma(q, Splat(-0.115014382f), Splat(0.278636158f));
    const SimdFloat p03 = Fma(q2, p23, p01);
    const SimdFloat p46 = Fma(q2, Splat(0.0215210393f), p45);
    const SimdFloat pow_seg = Fma(q4, p46, p03);
    return Select(CmpLt(x, Splat(k709LinearCut)), lin_seg, pow_seg);
}

LUT_FORCEINLINE SimdVec3 EncodeRec709Vec3SoA(SimdVec3 lin) noexcept {
    return {
        EncodeRec709ChannelSoA(lin.r),
        EncodeRec709ChannelSoA(lin.g),
        EncodeRec709ChannelSoA(lin.b)
    };
}

/// 非负立方根 SoA：对称 [2/3, 4/3] 查表 + 7 阶尾项 Estrin（相对误差 <= 9.3e-8，0/1 精确）
LUT_FORCEINLINE SimdFloat FastCbrtPosSoA(SimdFloat x) noexcept {
    const SimdFloat safe = Max(x, Splat(1e-36f));
    const SimdInt xa = AddI(BitCastToInt(safe), SplatI(0x00555555));
    const SimdInt eb = AddI(ShiftRightArithI<23>(xa), SplatI(2));
    const SimdInt q = MulHiU16In32(eb, SplatI(21846));
    const SimdInt r = SubI(eb, AddI(ShiftLeftI<1>(q), q));
    const SimdFloat scale = BitCastToFloat(ShiftLeftI<23>(AddI(q, SplatI(84))));
    alignas(32) static constexpr float kTab[8] = {
        1.0f, 1.25992107f, 1.58740103f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f
    };
    const SimdFloat sr = Mul(scale, TableLookup8(kTab, r));
    const SimdFloat m = BitCastToFloat(AddI(AndI(xa, SplatI(0x007FFFFF)), SplatI(0x3F2AAAAB)));
    const SimdFloat t = Sub(m, Splat(1.0f));
    const SimdFloat t2 = Mul(t, t);
    const SimdFloat t4 = Mul(t2, t2);
    const SimdFloat p01 = Fma(t, Splat(-0.111111097f), Splat(0.333333313f));
    const SimdFloat p23 = Fma(t, Splat(-0.0411570519f), Splat(0.0617338941f));
    const SimdFloat p45 = Fma(t, Splat(-0.0232597217f), Splat(0.0299343541f));
    const SimdFloat p67 = Fma(t, Splat(-0.0187788941f), Splat(0.0223879777f));
    const SimdFloat p03 = Fma(t2, p23, p01);
    const SimdFloat p47 = Fma(t2, p67, p45);
    const SimdFloat tail = Mul(t, Fma(t4, p47, p03));
    return Select(CmpGt(x, Splat(0.0f)), Fma(sr, tail, sr), Splat(0.0f));
}

/// 有符号立方根 SoA：复用 FastCbrtPosSoA 并保留输入符号位（零输入精确返 0）
LUT_FORCEINLINE SimdFloat FastSignedCbrtSoA(SimdFloat x) noexcept {
    const SimdFloat ax = Abs(x);
    const SimdFloat mag = FastCbrtPosSoA(ax);
    const SimdFloat signed_mag = BitOr(mag, BitAnd(x, SplatI(static_cast<int32_t>(0x80000000u))));
    return Select(CmpGt(ax, Splat(0.0f)), signed_mag, Splat(0.0f));
}

#if defined(LUT_SIMD_AVX2)
namespace detail {

LUT_FORCEINLINE void HalfOklabToLinear709Avx2(
    __m128 l4, __m128 a4, __m128 b4, __m128& out_r, __m128& out_g, __m128& out_b) noexcept {
    const __m256d ld = _mm256_cvtps_pd(l4);
    const __m256d ad = _mm256_cvtps_pd(a4);
    const __m256d bd = _mm256_cvtps_pd(b4);
    const __m256d lp = _mm256_fmadd_pd(_mm256_set1_pd(0.39633779217376786), ad,
        _mm256_fmadd_pd(_mm256_set1_pd(0.21580375806075880), bd, ld));
    const __m256d mp = _mm256_fmadd_pd(_mm256_set1_pd(-0.10556134232365635), ad,
        _mm256_fmadd_pd(_mm256_set1_pd(-0.06385417477170591), bd, ld));
    const __m256d sp = _mm256_fmadd_pd(_mm256_set1_pd(-0.08948418209496575), ad,
        _mm256_fmadd_pd(_mm256_set1_pd(-1.29148553786409170), bd, ld));
    const __m256d l = _mm256_mul_pd(_mm256_mul_pd(lp, lp), lp);
    const __m256d m = _mm256_mul_pd(_mm256_mul_pd(mp, mp), mp);
    const __m256d s = _mm256_mul_pd(_mm256_mul_pd(sp, sp), sp);
    out_r = _mm256_cvtpd_ps(_mm256_fmadd_pd(_mm256_set1_pd(4.0767416613479940), l,
        _mm256_fmadd_pd(_mm256_set1_pd(-3.3077115904081930), m, _mm256_mul_pd(_mm256_set1_pd(0.2309699287294280), s))));
    out_g = _mm256_cvtpd_ps(_mm256_fmadd_pd(_mm256_set1_pd(-1.2684380040921763), l,
        _mm256_fmadd_pd(_mm256_set1_pd(2.6097574006633715), m, _mm256_mul_pd(_mm256_set1_pd(-0.3413193963102197), s))));
    out_b = _mm256_cvtpd_ps(_mm256_fmadd_pd(_mm256_set1_pd(-0.0041960865418372), l,
        _mm256_fmadd_pd(_mm256_set1_pd(-0.7034186144594493), m, _mm256_mul_pd(_mm256_set1_pd(1.7076147009309444), s))));
}

} // namespace detail
#elif defined(LUT_SIMD_NEON)
namespace detail {

LUT_FORCEINLINE void HalfOklabToLinear709Neon(
    float64x2_t ld, float64x2_t ad, float64x2_t bd,
    float64x2_t& out_r, float64x2_t& out_g, float64x2_t& out_b) noexcept {
    const float64x2_t lp = vfmaq_f64(
        vfmaq_f64(ld, vdupq_n_f64(0.21580375806075880), bd),
        vdupq_n_f64(0.39633779217376786), ad);
    const float64x2_t mp = vfmaq_f64(
        vfmaq_f64(ld, vdupq_n_f64(-0.06385417477170591), bd),
        vdupq_n_f64(-0.10556134232365635), ad);
    const float64x2_t sp = vfmaq_f64(
        vfmaq_f64(ld, vdupq_n_f64(-1.29148553786409170), bd),
        vdupq_n_f64(-0.08948418209496575), ad);

    const float64x2_t l = vmulq_f64(vmulq_f64(lp, lp), lp);
    const float64x2_t m = vmulq_f64(vmulq_f64(mp, mp), mp);
    const float64x2_t s = vmulq_f64(vmulq_f64(sp, sp), sp);

    out_r = vfmaq_f64(
        vfmaq_f64(vmulq_f64(vdupq_n_f64(0.2309699287294280), s),
                  vdupq_n_f64(-3.3077115904081930), m),
        vdupq_n_f64(4.0767416613479940), l);
    out_g = vfmaq_f64(
        vfmaq_f64(vmulq_f64(vdupq_n_f64(-0.3413193963102197), s),
                  vdupq_n_f64(2.6097574006633715), m),
        vdupq_n_f64(-1.2684380040921763), l);
    out_b = vfmaq_f64(
        vfmaq_f64(vmulq_f64(vdupq_n_f64(1.7076147009309444), s),
                  vdupq_n_f64(-0.7034186144594493), m),
        vdupq_n_f64(-0.0041960865418372), l);
}

} // namespace detail
#endif

template<bool NonNegative>
LUT_FORCEINLINE SimdVec3 Linear709ToOklabCoreSoA(SimdVec3 lin) noexcept {
    const SimdFloat l = Fma(Splat(0.4122214708f), lin.r,
        Fma(Splat(0.5363325363f), lin.g, Mul(Splat(0.0514459929f), lin.b)));
    const SimdFloat m = Fma(Splat(0.2119034982f), lin.r,
        Fma(Splat(0.6806995451f), lin.g, Mul(Splat(0.1073969566f), lin.b)));
    const SimdFloat s = Fma(Splat(0.0883024619f), lin.r,
        Fma(Splat(0.2817188376f), lin.g, Mul(Splat(0.6299787005f), lin.b)));

    const SimdFloat lp = NonNegative ? FastCbrtPosSoA(l) : FastSignedCbrtSoA(l);
    const SimdFloat mp = NonNegative ? FastCbrtPosSoA(m) : FastSignedCbrtSoA(m);
    const SimdFloat sp = NonNegative ? FastCbrtPosSoA(s) : FastSignedCbrtSoA(s);

    return {
        Fma(Splat(0.2104542553f), lp, Fma(Splat(0.7936177850f), mp, Mul(Splat(-0.0040720468f), sp))),
        Fma(Splat(1.9779984951f), lp, Fma(Splat(-2.4285922050f), mp, Mul(Splat(0.4505937099f), sp))),
        Fma(Splat(0.0259040371f), lp, Fma(Splat(0.7827717662f), mp, Mul(Splat(-0.8086757660f), sp)))
    };
}

LUT_FORCEINLINE SimdVec3 Linear709ToOklabSoA(SimdVec3 lin) noexcept {
    return Linear709ToOklabCoreSoA<false>(lin);
}

LUT_FORCEINLINE SimdVec3 Linear709PosToOklabSoA(SimdVec3 lin) noexcept {
    return Linear709ToOklabCoreSoA<true>(lin);
}

LUT_FORCEINLINE SimdVec3 OklabToLinear709SoA(SimdVec3 lab) noexcept {
    const SimdFloat lp = Fma(Splat(0.396337792f), lab.g, Fma(Splat(0.215803758f), lab.b, lab.r));
    const SimdFloat mp = Fma(Splat(-0.105561342f), lab.g, Fma(Splat(-0.063854175f), lab.b, lab.r));
    const SimdFloat sp = Fma(Splat(-0.089484182f), lab.g, Fma(Splat(-1.291485538f), lab.b, lab.r));

    const SimdFloat l = Mul(Mul(lp, lp), lp);
    const SimdFloat m = Mul(Mul(mp, mp), mp);
    const SimdFloat s = Mul(Mul(sp, sp), sp);

    return {
        Fma(Splat(4.076741661f), l, Fma(Splat(-3.307711590f), m, Mul(Splat(0.230969929f), s))),
        Fma(Splat(-1.268438004f), l, Fma(Splat(2.609757401f), m, Mul(Splat(-0.341319396f), s))),
        Fma(Splat(-0.004196087f), l, Fma(Splat(-0.703418614f), m, Mul(Splat(1.707614701f), s)))
    };
}

/// 双精度 SIMD 逆 OKLab（消除暗部与高饱和相消误差，确保近黑区 0 ULP）
LUT_FORCEINLINE SimdVec3 OklabToLinear709DoubleSoA(SimdVec3 lab) noexcept {
#if defined(LUT_SIMD_AVX2)
    __m128 rl, gl, bl, rh, gh, bh;
    detail::HalfOklabToLinear709Avx2(
        _mm256_castps256_ps128(lab.r.v), _mm256_castps256_ps128(lab.g.v), _mm256_castps256_ps128(lab.b.v),
        rl, gl, bl);
    detail::HalfOklabToLinear709Avx2(
        _mm256_extractf128_ps(lab.r.v, 1), _mm256_extractf128_ps(lab.g.v, 1), _mm256_extractf128_ps(lab.b.v, 1),
        rh, gh, bh);
    return {
        {_mm256_insertf128_ps(_mm256_castps128_ps256(rl), rh, 1)},
        {_mm256_insertf128_ps(_mm256_castps128_ps256(gl), gh, 1)},
        {_mm256_insertf128_ps(_mm256_castps128_ps256(bl), bh, 1)}
    };
#elif defined(LUT_SIMD_NEON)
    float64x2_t rl, gl, bl, rh, gh, bh;
    detail::HalfOklabToLinear709Neon(
        vcvt_f64_f32(vget_low_f32(lab.r.v)),
        vcvt_f64_f32(vget_low_f32(lab.g.v)),
        vcvt_f64_f32(vget_low_f32(lab.b.v)), rl, gl, bl);
    detail::HalfOklabToLinear709Neon(
        vcvt_high_f64_f32(lab.r.v),
        vcvt_high_f64_f32(lab.g.v),
        vcvt_high_f64_f32(lab.b.v), rh, gh, bh);
    return {
        {vcvt_high_f32_f64(vcvt_f32_f64(rl), rh)},
        {vcvt_high_f32_f64(vcvt_f32_f64(gl), gh)},
        {vcvt_high_f32_f64(vcvt_f32_f64(bl), bh)}
    };
#else
    alignas(16) float lr[kSimdWidth], lg[kSimdWidth], lb[kSimdWidth];
    alignas(16) float rr[kSimdWidth], rg[kSimdWidth], rb[kSimdWidth];
    Store(lr, lab.r); Store(lg, lab.g); Store(lb, lab.b);
    for (uint32_t k = 0u; k < kSimdWidth; ++k) {
        const double lv = static_cast<double>(lr[k]);
        const double av = static_cast<double>(lg[k]);
        const double bv = static_cast<double>(lb[k]);
        const double lp = lv + 0.39633779217376786 * av + 0.21580375806075880 * bv;
        const double mp = lv - 0.10556134232365635 * av - 0.06385417477170591 * bv;
        const double sp = lv - 0.08948418209496575 * av - 1.29148553786409170 * bv;
        const double l = lp * lp * lp;
        const double m = mp * mp * mp;
        const double s = sp * sp * sp;
        rr[k] = static_cast<float>( 4.0767416613479940 * l - 3.3077115904081930 * m + 0.2309699287294280 * s);
        rg[k] = static_cast<float>(-1.2684380040921763 * l + 2.6097574006633715 * m - 0.3413193963102197 * s);
        rb[k] = static_cast<float>(-0.0041960865418372 * l - 0.7034186144594493 * m + 1.7076147009309444 * s);
    }
    return {Load(rr), Load(rg), Load(rb)};
#endif
}

/// 寄存器级 C^1.6 = c_sq * (c_sq)^(-1/5) SoA
LUT_FORCEINLINE SimdFloat FastPow08FromSqSoA(SimdFloat c_sq) noexcept {
    const SimdFloat safe_c = Max(c_sq, Splat(1e-30f));
    SimdFloat r = MulU32Div5Seed(BitCastToInt(safe_c));
    const SimdFloat one = Splat(1.0f);
    const SimdFloat c02 = Splat(0.2f);
    const SimdFloat c012 = Splat(0.12f);
    for (uint32_t iter = 0u; iter < 2u; ++iter) {
        const SimdFloat r2 = Mul(r, r);
        const SimdFloat h = Fnma(safe_c, Mul(Mul(r2, r2), r), one);
        r = Mul(r, Fma(h, Fma(h, c012, c02), one));
    }
    return Mul(Max(c_sq, Splat(0.0f)), r);
}

/// 零开方 BT.1886 2.4 解码 SoA：对称 [2/3, 4/3] 查表 + 7 阶尾项 Estrin（相对误差 <= 1.87e-7，0/1 精确）
template<bool Clamped = false>
LUT_FORCEINLINE SimdFloat DecodeBt1886ChannelSoA(SimdFloat code) noexcept {
    const SimdFloat x = Clamped ? code : Clamp01(code);
    const SimdFloat safe = Max(x, Splat(1e-15f));
    const SimdInt xa = AddI(BitCastToInt(safe), SplatI(0x00555555));
    const SimdInt eb = AddI(ShiftRightArithI<23>(xa), SplatI(3));
    const SimdInt q = MulHiU16In32(eb, SplatI(13108));
    const SimdInt r = SubI(eb, AddI(ShiftLeftI<2>(q), q));
    const SimdFloat scale = BitCastToFloat(ShiftLeftI<23>(AddI(ShiftLeftI<1>(q), SplatI(75))));
    alignas(32) static constexpr float kTab[8] = {
        1.0f, 1.31950796f, 1.74110115f, 2.29739666f, 3.03143311f, 1.0f, 1.0f, 1.0f
    };
    const SimdFloat sr = Mul(Mul(x, x), Mul(scale, TableLookup8(kTab, r)));
    const SimdFloat m = BitCastToFloat(AddI(AndI(xa, SplatI(0x007FFFFF)), SplatI(0x3F2AAAAB)));
    const SimdFloat t = Sub(m, Splat(1.0f));
    const SimdFloat t2 = Mul(t, t);
    const SimdFloat t4 = Mul(t2, t2);
    const SimdFloat p01 = Fma(t, Splat(-0.119999982f), Splat(0.399999976f));
    const SimdFloat p23 = Fma(t, Splat(-0.0416044965f), Splat(0.0640052035f));
    const SimdFloat p45 = Fma(t, Splat(-0.0227637403f), Splat(0.029721057f));
    const SimdFloat p67 = Fma(t, Splat(-0.0179234184f), Splat(0.0215781722f));
    const SimdFloat p03 = Fma(t2, p23, p01);
    const SimdFloat p47 = Fma(t2, p67, p45);
    const SimdFloat tail = Mul(t, Fma(t4, p47, p03));
    return Select(CmpGt(x, Splat(1e-15f)), Fma(sr, tail, sr), Splat(0.0f));
}

LUT_FORCEINLINE SimdVec3 DecodeBt1886RgbSoA(SimdVec3 code) noexcept {
    return {DecodeBt1886ChannelSoA(code.r), DecodeBt1886ChannelSoA(code.g),
            DecodeBt1886ChannelSoA(code.b)};
}

LUT_FORCEINLINE SimdVec3 DecodeBt1886Clamped01RgbSoA(SimdVec3 code) noexcept {
    return {DecodeBt1886ChannelSoA<true>(code.r), DecodeBt1886ChannelSoA<true>(code.g),
            DecodeBt1886ChannelSoA<true>(code.b)};
}

/// 零开方 BT.1886 1/2.4 编码 SoA：对称 [2/3, 4/3] 查表 + 7 阶尾项 Estrin（相对误差 <= 1.17e-7，0/1 精确）
template<bool Clamped = false>
LUT_FORCEINLINE SimdFloat EncodeBt1886ChannelSoA(SimdFloat linear) noexcept {
    const SimdFloat x = Clamped ? linear : Clamp01(linear);
    const SimdFloat safe = Max(x, Splat(1e-30f));
    const SimdInt xa = AddI(BitCastToInt(safe), SplatI(0x00555555));
    const SimdInt eb = AddI(ShiftRightArithI<23>(xa), SplatI(5));
    const SimdInt q = MulHiU16In32(eb, SplatI(5462));
    const SimdInt q3 = AddI(ShiftLeftI<1>(q), q);
    const SimdInt r = SubI(eb, ShiftLeftI<2>(q3));
    const SimdInt q5 = AddI(ShiftLeftI<2>(q), q);
    const SimdFloat scale = BitCastToFloat(ShiftLeftI<23>(AddI(q5, SplatI(72))));
    alignas(32) static constexpr float kTab[8] = {
        1.0f, 1.33483982f, 1.78179741f, 2.37841415f,
        3.17480206f, 4.23785257f, 5.65685415f, 7.5509944f
    };
    const SimdFloat rem_lo = TableLookup8(kTab, r);
    const SimdFloat rem_hi = Select(CmpGtI(r, SplatI(7)), Splat(10.0793686f), Splat(1.0f));
    const SimdFloat sr = Mul(Mul(scale, rem_hi), rem_lo);
    const SimdFloat m = BitCastToFloat(AddI(AndI(xa, SplatI(0x007FFFFF)), SplatI(0x3F2AAAAB)));
    const SimdFloat t = Sub(m, Splat(1.0f));
    const SimdFloat t2 = Mul(t, t);
    const SimdFloat t4 = Mul(t2, t2);
    const SimdFloat p01 = Fma(t, Splat(-0.121527761f), Splat(0.416666657f));
    const SimdFloat p23 = Fma(t, Splat(-0.041427929f), Splat(0.0641447604f));
    const SimdFloat p45 = Fma(t, Splat(-0.0224824846f), Splat(0.0294606779f));
    const SimdFloat p67 = Fma(t, Splat(-0.0175907928f), Splat(0.0212299377f));
    const SimdFloat p03 = Fma(t2, p23, p01);
    const SimdFloat p47 = Fma(t2, p67, p45);
    const SimdFloat tail = Mul(t, Fma(t4, p47, p03));
    return Select(CmpGt(x, Splat(0.0f)), Fma(sr, tail, sr), Splat(0.0f));
}

LUT_FORCEINLINE SimdVec3 EncodeBt1886RgbSoA(SimdVec3 linear) noexcept {
    return {EncodeBt1886ChannelSoA(linear.r), EncodeBt1886ChannelSoA(linear.g),
            EncodeBt1886ChannelSoA(linear.b)};
}

LUT_FORCEINLINE SimdVec3 EncodeBt1886Clamped01RgbSoA(SimdVec3 linear) noexcept {
    return {EncodeBt1886ChannelSoA<true>(linear.r), EncodeBt1886ChannelSoA<true>(linear.g),
            EncodeBt1886ChannelSoA<true>(linear.b)};
}

LUT_FORCEINLINE SimdFloat EncodeSrgbChannelSoA(SimdFloat linear) noexcept {
    const SimdFloat x = Clamp01(linear);
    const SimdFloat safe_x = Max(x, Splat(kSrgbLinearCut));
    const SimdFloat power = EncodeBt1886ChannelSoA<true>(safe_x);
    return Select(CmpLe(x, Splat(kSrgbLinearCut)), Mul(Splat(12.92f), x),
                  Fma(Splat(1.055f), power, Splat(-0.055f)));
}

/// 无除法 exp(-x) SoA（x ∈ [0, 0.75] 走 6 阶 Estrin 多项式误差 < 5.2e-8，超界回退 FastExp2）
LUT_FORCEINLINE SimdFloat FastExpNegSmallSoA(SimdFloat x) noexcept {
    const SimdFloat zero = Splat(0.0f);
    const SimdFloat xc = Max(x, zero);
    if (Any(CmpGt(xc, Splat(0.75f)))) {
        const SimdFloat exp_val = FastExp2(Mul(Splat(-1.4426950408889634f), xc));
        return Select(CmpLe(x, zero), Splat(1.0f), exp_val);
    }
    const SimdFloat x2 = Mul(xc, xc);
    const SimdFloat x4 = Mul(x2, x2);
    const SimdFloat p01 = Fma(xc, Splat(-0.999999702f), Splat(1.0f));
    const SimdFloat p23 = Fma(xc, Splat(-0.166613668f), Splat(0.499993443f));
    const SimdFloat p45 = Fma(xc, Splat(-0.007918288f), Splat(0.0414611399f));
    const SimdFloat p03 = Fma(x2, p23, p01);
    const SimdFloat p46 = Fma(x2, Splat(0.000958771561f), p45);
    return Fma(x4, p46, p03);
}

LUT_FORCEINLINE SimdFloat NormalizeLutCoordSoA(
    SimdFloat val, float min_v, float max_v, float inv_span, bool has_custom) noexcept {
    if (min_v == 0.0f && max_v == 1.0f) {
        return Clamp01(val);
    }
    const float inv = has_custom ? inv_span : ((max_v - min_v > 1e-6f) ? (1.0f / (max_v - min_v)) : 0.0f);
    if (inv > 0.0f) {
        return Clamp01(Mul(Sub(val, Splat(min_v)), Splat(inv)));
    }
    return Clamp01(val);
}

namespace detail {

LUT_FORCEINLINE void SwapTetEdge(SimdFloat& fa, SimdInt& da, SimdFloat& fb, SimdInt& db) noexcept {
    const SimdMask sw = CmpLt(fa, fb);
    const SimdFloat tf = Select(sw, fb, fa);
    const SimdInt td = SelectI(sw, db, da);
    fb = Select(sw, fa, fb);
    db = SelectI(sw, da, db);
    fa = tf;
    da = td;
}

#if defined(LUT_SIMD_AVX2)
LUT_FORCEINLINE __m128 EvalTetLaneAvx2(
    const Vec3f* grid, int k0, int k1, int k2, int k3, __m128 w0, __m128 w1, __m128 w2) noexcept {
    const __m128 c0 = _mm_load_ps(&grid[k0].r);
    const __m128 c1 = _mm_load_ps(&grid[k1].r);
    const __m128 c2 = _mm_load_ps(&grid[k2].r);
    const __m128 c3 = _mm_load_ps(&grid[k3].r);
    __m128 res = _mm_fmadd_ps(w0, _mm_sub_ps(c1, c0), c0);
    res = _mm_fmadd_ps(w1, _mm_sub_ps(c2, c1), res);
    return _mm_fmadd_ps(w2, _mm_sub_ps(c3, c2), res);
}
#endif

} // namespace detail

/// 128-bit 顶点四面体插值核心（u/v/w ∈ [0, 1]，寄存器抽取零栈溢写，供分块叶子核复用）
LUT_FORCEINLINE SimdVec3 SampleLutTetrahedralNormalizedCoreSoA(
    const Vec3f* grid, int32_t N, SimdFloat u, SimdFloat v, SimdFloat w) noexcept {
    const int32_t max_u = N - 1;
    const SimdFloat max_idx_f = Splat(static_cast<float>(max_u));
    const SimdInt max_idx_i = SplatI(max_u);

    const SimdFloat pr = Mul(u, max_idx_f);
    const SimdFloat pg = Mul(v, max_idx_f);
    const SimdFloat pb = Mul(w, max_idx_f);

    const SimdInt i0r = MinI(ToInt(pr), max_idx_i);
    const SimdInt i0g = MinI(ToInt(pg), max_idx_i);
    const SimdInt i0b = MinI(ToInt(pb), max_idx_i);

    const SimdInt one_i = SplatI(1);
    const SimdInt i1r = MinI(AddI(i0r, one_i), max_idx_i);
    const SimdInt i1g = MinI(AddI(i0g, one_i), max_idx_i);
    const SimdInt i1b = MinI(AddI(i0b, one_i), max_idx_i);

    SimdFloat f0 = Sub(pr, ToFloat(i0r));
    SimdFloat f1 = Sub(pg, ToFloat(i0g));
    SimdFloat f2 = Sub(pb, ToFloat(i0b));

    const SimdInt n_i = SplatI(N);
    const SimdInt n2_i = SplatI(N * N);
    const SimdInt base_idx = AddI(MulI(AddI(MulI(i0b, n_i), i0g), n_i), i0r);

    SimdInt d0 = SubI(i1r, i0r);
    SimdInt d1 = MulI(SubI(i1g, i0g), n_i);
    SimdInt d2 = MulI(SubI(i1b, i0b), n2_i);

    detail::SwapTetEdge(f0, d0, f1, d1);
    detail::SwapTetEdge(f1, d1, f2, d2);
    detail::SwapTetEdge(f0, d0, f1, d1);

    const SimdInt idx1 = AddI(base_idx, d0);
    const SimdInt idx2 = AddI(idx1, d1);
    const SimdInt idx3 = AddI(idx2, d2);

#if defined(LUT_SIMD_AVX2)
    // 寄存器直接抽取顶点下标与权重，在独立叶子核内无额外寄存器压力与栈停顿
    const __m128i b_lo = _mm256_castsi256_si128(base_idx.v);
    const __m128i b_hi = _mm256_extracti128_si256(base_idx.v, 1);
    const __m128i i1_lo = _mm256_castsi256_si128(idx1.v);
    const __m128i i1_hi = _mm256_extracti128_si256(idx1.v, 1);
    const __m128i i2_lo = _mm256_castsi256_si128(idx2.v);
    const __m128i i2_hi = _mm256_extracti128_si256(idx2.v, 1);
    const __m128i i3_lo = _mm256_castsi256_si128(idx3.v);
    const __m128i i3_hi = _mm256_extracti128_si256(idx3.v, 1);

    const __m128 f0_lo = _mm256_castps256_ps128(f0.v);
    const __m128 f0_hi = _mm256_extractf128_ps(f0.v, 1);
    const __m128 f1_lo = _mm256_castps256_ps128(f1.v);
    const __m128 f1_hi = _mm256_extractf128_ps(f1.v, 1);
    const __m128 f2_lo = _mm256_castps256_ps128(f2.v);
    const __m128 f2_hi = _mm256_extractf128_ps(f2.v, 1);

    __m128 lanes[8];
    lanes[0] = detail::EvalTetLaneAvx2(grid, _mm_extract_epi32(b_lo, 0), _mm_extract_epi32(i1_lo, 0), _mm_extract_epi32(i2_lo, 0), _mm_extract_epi32(i3_lo, 0),
        _mm_shuffle_ps(f0_lo, f0_lo, 0x00), _mm_shuffle_ps(f1_lo, f1_lo, 0x00), _mm_shuffle_ps(f2_lo, f2_lo, 0x00));
    lanes[1] = detail::EvalTetLaneAvx2(grid, _mm_extract_epi32(b_lo, 1), _mm_extract_epi32(i1_lo, 1), _mm_extract_epi32(i2_lo, 1), _mm_extract_epi32(i3_lo, 1),
        _mm_shuffle_ps(f0_lo, f0_lo, 0x55), _mm_shuffle_ps(f1_lo, f1_lo, 0x55), _mm_shuffle_ps(f2_lo, f2_lo, 0x55));
    lanes[2] = detail::EvalTetLaneAvx2(grid, _mm_extract_epi32(b_lo, 2), _mm_extract_epi32(i1_lo, 2), _mm_extract_epi32(i2_lo, 2), _mm_extract_epi32(i3_lo, 2),
        _mm_shuffle_ps(f0_lo, f0_lo, 0xAA), _mm_shuffle_ps(f1_lo, f1_lo, 0xAA), _mm_shuffle_ps(f2_lo, f2_lo, 0xAA));
    lanes[3] = detail::EvalTetLaneAvx2(grid, _mm_extract_epi32(b_lo, 3), _mm_extract_epi32(i1_lo, 3), _mm_extract_epi32(i2_lo, 3), _mm_extract_epi32(i3_lo, 3),
        _mm_shuffle_ps(f0_lo, f0_lo, 0xFF), _mm_shuffle_ps(f1_lo, f1_lo, 0xFF), _mm_shuffle_ps(f2_lo, f2_lo, 0xFF));
    lanes[4] = detail::EvalTetLaneAvx2(grid, _mm_extract_epi32(b_hi, 0), _mm_extract_epi32(i1_hi, 0), _mm_extract_epi32(i2_hi, 0), _mm_extract_epi32(i3_hi, 0),
        _mm_shuffle_ps(f0_hi, f0_hi, 0x00), _mm_shuffle_ps(f1_hi, f1_hi, 0x00), _mm_shuffle_ps(f2_hi, f2_hi, 0x00));
    lanes[5] = detail::EvalTetLaneAvx2(grid, _mm_extract_epi32(b_hi, 1), _mm_extract_epi32(i1_hi, 1), _mm_extract_epi32(i2_hi, 1), _mm_extract_epi32(i3_hi, 1),
        _mm_shuffle_ps(f0_hi, f0_hi, 0x55), _mm_shuffle_ps(f1_hi, f1_hi, 0x55), _mm_shuffle_ps(f2_hi, f2_hi, 0x55));
    lanes[6] = detail::EvalTetLaneAvx2(grid, _mm_extract_epi32(b_hi, 2), _mm_extract_epi32(i1_hi, 2), _mm_extract_epi32(i2_hi, 2), _mm_extract_epi32(i3_hi, 2),
        _mm_shuffle_ps(f0_hi, f0_hi, 0xAA), _mm_shuffle_ps(f1_hi, f1_hi, 0xAA), _mm_shuffle_ps(f2_hi, f2_hi, 0xAA));
    lanes[7] = detail::EvalTetLaneAvx2(grid, _mm_extract_epi32(b_hi, 3), _mm_extract_epi32(i1_hi, 3), _mm_extract_epi32(i2_hi, 3), _mm_extract_epi32(i3_hi, 3),
        _mm_shuffle_ps(f0_hi, f0_hi, 0xFF), _mm_shuffle_ps(f1_hi, f1_hi, 0xFF), _mm_shuffle_ps(f2_hi, f2_hi, 0xFF));

    // 2 组 4x4 寄存器转置拼装为 8-wide SoA
    _MM_TRANSPOSE4_PS(lanes[0], lanes[1], lanes[2], lanes[3]);
    _MM_TRANSPOSE4_PS(lanes[4], lanes[5], lanes[6], lanes[7]);
    const SimdFloat out_r{_mm256_insertf128_ps(_mm256_castps128_ps256(lanes[0]), lanes[4], 1)};
    const SimdFloat out_g{_mm256_insertf128_ps(_mm256_castps128_ps256(lanes[1]), lanes[5], 1)};
    const SimdFloat out_b{_mm256_insertf128_ps(_mm256_castps128_ps256(lanes[2]), lanes[6], 1)};
    return Clamp01Vec3({out_r, out_g, out_b});
#elif defined(LUT_SIMD_NEON)
    alignas(16) int32_t i0_arr[4], i1_arr[4], i2_arr[4], i3_arr[4];
    alignas(16) float f0_arr[4], f1_arr[4], f2_arr[4];
    StoreI(i0_arr, base_idx); StoreI(i1_arr, idx1); StoreI(i2_arr, idx2); StoreI(i3_arr, idx3);
    Store(f0_arr, f0); Store(f1_arr, f1); Store(f2_arr, f2);
    float32x4_t lanes[4];
    for (uint32_t k = 0u; k < 4u; ++k) {
        const float32x4_t c0 = vld1q_f32(&grid[i0_arr[k]].r);
        const float32x4_t c1 = vld1q_f32(&grid[i1_arr[k]].r);
        const float32x4_t c2 = vld1q_f32(&grid[i2_arr[k]].r);
        const float32x4_t c3 = vld1q_f32(&grid[i3_arr[k]].r);
        float32x4_t res = vfmaq_n_f32(c0, vsubq_f32(c1, c0), f0_arr[k]);
        res = vfmaq_n_f32(res, vsubq_f32(c2, c1), f1_arr[k]);
        res = vfmaq_n_f32(res, vsubq_f32(c3, c2), f2_arr[k]);
        lanes[k] = res;
    }
    const float32x4x2_t t01 = vtrnq_f32(lanes[0], lanes[1]);
    const float32x4x2_t t23 = vtrnq_f32(lanes[2], lanes[3]);
    const SimdFloat out_r{vcombine_f32(vget_low_f32(t01.val[0]), vget_low_f32(t23.val[0]))};
    const SimdFloat out_g{vcombine_f32(vget_low_f32(t01.val[1]), vget_low_f32(t23.val[1]))};
    const SimdFloat out_b{vcombine_f32(vget_high_f32(t01.val[0]), vget_high_f32(t23.val[0]))};
    return Clamp01Vec3({out_r, out_g, out_b});
#else
    SimdFloat out_r{}, out_g{}, out_b{};
    for (uint32_t k = 0u; k < 4u; ++k) {
        const Vec3f& c0 = grid[base_idx.v[k]];
        const Vec3f& c1 = grid[idx1.v[k]];
        const Vec3f& c2 = grid[idx2.v[k]];
        const Vec3f& c3 = grid[idx3.v[k]];
        const Vec3f res = c0 + f0.v[k] * (c1 - c0) + f1.v[k] * (c2 - c1) + f2.v[k] * (c3 - c2);
        out_r.v[k] = res.r;
        out_g.v[k] = res.g;
        out_b.v[k] = res.b;
    }
    return Clamp01Vec3({out_r, out_g, out_b});
#endif
}

inline SimdVec3 LUT_VECTORCALL SampleLutTetrahedralSoA(const ParsedCubeLut& lut, SimdVec3 rgb) noexcept {
    SimdFloat u{}, v{}, w{};
    if (!lut.has_custom_domain ||
        (lut.domain_min.r == 0.0f && lut.domain_max.r == 1.0f &&
         lut.domain_min.g == 0.0f && lut.domain_max.g == 1.0f &&
         lut.domain_min.b == 0.0f && lut.domain_max.b == 1.0f)) {
        u = Clamp01(rgb.r);
        v = Clamp01(rgb.g);
        w = Clamp01(rgb.b);
    } else {
        u = NormalizeLutCoordSoA(
            rgb.r, lut.domain_min.r, lut.domain_max.r, lut.domain_inv_span.r, lut.has_custom_domain);
        v = NormalizeLutCoordSoA(
            rgb.g, lut.domain_min.g, lut.domain_max.g, lut.domain_inv_span.g, lut.has_custom_domain);
        w = NormalizeLutCoordSoA(
            rgb.b, lut.domain_min.b, lut.domain_max.b, lut.domain_inv_span.b, lut.has_custom_domain);
    }
    return SampleLutTetrahedralNormalizedCoreSoA(lut.grid.data(), static_cast<int32_t>(lut.dimension), u, v, w);
}

LUT_FORCEINLINE void StoreRgba16fStrided(
    uint16_t* out, size_t stride_u16, SimdVec3 value) noexcept {
#if defined(LUT_SIMD_AVX2)
    __m128 lo_r = _mm256_castps256_ps128(value.r.v);
    __m128 lo_g = _mm256_castps256_ps128(value.g.v);
    __m128 lo_b = _mm256_castps256_ps128(value.b.v);
    __m128 lo_a = _mm_set1_ps(1.0f);
    _MM_TRANSPOSE4_PS(lo_r, lo_g, lo_b, lo_a);

    __m128 hi_r = _mm256_extractf128_ps(value.r.v, 1);
    __m128 hi_g = _mm256_extractf128_ps(value.g.v, 1);
    __m128 hi_b = _mm256_extractf128_ps(value.b.v, 1);
    __m128 hi_a = _mm_set1_ps(1.0f);
    _MM_TRANSPOSE4_PS(hi_r, hi_g, hi_b, hi_a);

    const __m128i h[8] = {
        _mm_cvtps_ph(lo_r, _MM_FROUND_TO_NEAREST_INT),
        _mm_cvtps_ph(lo_g, _MM_FROUND_TO_NEAREST_INT),
        _mm_cvtps_ph(lo_b, _MM_FROUND_TO_NEAREST_INT),
        _mm_cvtps_ph(lo_a, _MM_FROUND_TO_NEAREST_INT),
        _mm_cvtps_ph(hi_r, _MM_FROUND_TO_NEAREST_INT),
        _mm_cvtps_ph(hi_g, _MM_FROUND_TO_NEAREST_INT),
        _mm_cvtps_ph(hi_b, _MM_FROUND_TO_NEAREST_INT),
        _mm_cvtps_ph(hi_a, _MM_FROUND_TO_NEAREST_INT)
    };
    for (size_t k = 0u; k < 8u; ++k) {
        const int64_t bits64 = _mm_cvtsi128_si64(h[k]);
        std::memcpy(out + k * stride_u16, &bits64, sizeof(bits64));
    }
#else
    alignas(16) float rs[kSimdWidth], gs[kSimdWidth], bs[kSimdWidth];
    Store(rs, value.r);
    Store(gs, value.g);
    Store(bs, value.b);
    for (uint32_t k = 0u; k < kSimdWidth; ++k) {
        uint16_t* dst = out + static_cast<size_t>(k) * stride_u16;
        dst[0] = Float32ToFloat16(rs[k]);
        dst[1] = Float32ToFloat16(gs[k]);
        dst[2] = Float32ToFloat16(bs[k]);
        dst[3] = 0x3c00u;
    }
#endif
}

LUT_FORCEINLINE void StoreRgba16fBatch(uint16_t* out, SimdVec3 value) noexcept {
#if defined(LUT_SIMD_AVX2)
    __m128 lo_r = _mm256_castps256_ps128(value.r.v);
    __m128 lo_g = _mm256_castps256_ps128(value.g.v);
    __m128 lo_b = _mm256_castps256_ps128(value.b.v);
    __m128 lo_a = _mm_set1_ps(1.0f);
    _MM_TRANSPOSE4_PS(lo_r, lo_g, lo_b, lo_a);

    __m128 hi_r = _mm256_extractf128_ps(value.r.v, 1);
    __m128 hi_g = _mm256_extractf128_ps(value.g.v, 1);
    __m128 hi_b = _mm256_extractf128_ps(value.b.v, 1);
    __m128 hi_a = _mm_set1_ps(1.0f);
    _MM_TRANSPOSE4_PS(hi_r, hi_g, hi_b, hi_a);

    const __m256 p0 = _mm256_set_m128(lo_g, lo_r);
    const __m256 p1 = _mm256_set_m128(lo_a, lo_b);
    const __m256 p2 = _mm256_set_m128(hi_g, hi_r);
    const __m256 p3 = _mm256_set_m128(hi_a, hi_b);
    const __m128i h0 = _mm256_cvtps_ph(p0, _MM_FROUND_TO_NEAREST_INT);
    const __m128i h1 = _mm256_cvtps_ph(p1, _MM_FROUND_TO_NEAREST_INT);
    const __m128i h2 = _mm256_cvtps_ph(p2, _MM_FROUND_TO_NEAREST_INT);
    const __m128i h3 = _mm256_cvtps_ph(p3, _MM_FROUND_TO_NEAREST_INT);
    std::memcpy(out + 0, &h0, sizeof(h0));
    std::memcpy(out + 8, &h1, sizeof(h1));
    std::memcpy(out + 16, &h2, sizeof(h2));
    std::memcpy(out + 24, &h3, sizeof(h3));
#elif defined(LUT_SIMD_NEON)
    uint16x4x4_t rgba;
    rgba.val[0] = vreinterpret_u16_f16(vcvt_f16_f32(value.r.v));
    rgba.val[1] = vreinterpret_u16_f16(vcvt_f16_f32(value.g.v));
    rgba.val[2] = vreinterpret_u16_f16(vcvt_f16_f32(value.b.v));
    rgba.val[3] = vdup_n_u16(0x3c00u);
    vst4_u16(out, rgba);
#else
    StoreRgba16fStrided(out, 4u, value);
#endif
}

} // namespace lut_engine::color::simd

#endif // REALTIME_LUT_CAMERA_COLOR_SIMD_MATH_H_
