#include "lut_baker.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include "color_science.h"
#include "mobius_align.h"
#include "simd_math.h"

namespace lut_engine::color {
namespace {

using namespace simd;

constexpr uint32_t kDim = BakedLut33::kDim;
constexpr float kGridStep = 1.0f / static_cast<float>(kDim - 1u);
constexpr float kPiF = 3.14159265358979323846f;

constexpr float kLuma709R = 0.2126390059f;
constexpr float kLuma709G = 0.7151686788f;
constexpr float kLuma709B = 0.0721923154f;

constexpr float kHkPeakCos = 0.0871557427f;
constexpr float kHkPeakSin = -0.9961946981f;
constexpr float kSkinUnitCos = 0.7431448255f;
constexpr float kSkinUnitSin = 0.6691306064f;
constexpr float kCosSkin28 = 0.8829475929f;
constexpr float kSigmaHRad = 28.0f * (kPiF / 180.0f);
constexpr float kInvSigmaHRadSq = 1.0f / (kSigmaHRad * kSigmaHRad);

#if defined(_MSC_VER)
#define LUT_NOINLINE __declspec(noinline)
#else
#define LUT_NOINLINE __attribute__((noinline))
#endif

LUT_FORCEINLINE float SanitizeClampF(float val, float lo, float hi, float fallback) noexcept {
    if (!std::isfinite(val)) return fallback;
    if (val < lo) return lo;
    if (val > hi) return hi;
    return val;
}

bool IsValidLut(const ParsedCubeLut* lut) noexcept {
    if (lut == nullptr) return true;
    const size_t n = lut->dimension;
    return n >= 2u && n <= 1024u && lut->grid.size() == n * n * n;
}

struct BakeMatrices {
    Mat3f to_output;
    Mat3f to_camera;
    Mat3f to_working;
    Mat3f white_balance;
    IdtTargetGamut working_gamut = IdtTargetGamut::kLinearRec709;
};

BakeMatrices PrepareMatrices(ColorSpaceId input, ColorSpaceId working,
                             const DualLutRecipeParams& params) noexcept {
    const Mat3f wb = PrecomputeCat16WbMatrix(params.wb_ab_offset, params.wb_gm_offset, working);
    const Mat3f to_working = GetColorSpaceMatrix(input, working);
    const Mat3f input_wb = MatMul3(wb, to_working);
    const bool technical_base = params.base_lut != nullptr &&
        params.base_lut->detected_role == LutRoleType::kTechnicalBaseLog;
    const IdtTargetGamut gamut = working == ColorSpaceId::kLinearVGamut
        ? IdtTargetGamut::kLinearVGamut : IdtTargetGamut::kLinearRec709;
    BakeMatrices matrices{input_wb, Mat3f{}, to_working, wb, gamut};
    if (IsFilmicSdrOutput(params.odt_mode)) {
        matrices.to_output = MatMul3(GetColorSpaceMatrix(working, ColorSpaceId::kLinearRec709), input_wb);
        if (technical_base) {
            const CameraGamutId camera = ResolveBaseLutInputGamut(
                *params.base_lut, params.base_input_gamut_override, nullptr);
            matrices.to_camera = MatMul3(GetWorkingToCameraGamutMatrix(working, camera), input_wb);
        }
    }
    return matrices;
}

LUT_FORCEINLINE SimdVec3 ApplyMat3SoA(const Mat3f& m, SimdVec3 v) noexcept {
    return {
        Fma(Splat(m.m[0]), v.r, Fma(Splat(m.m[1]), v.g, Mul(Splat(m.m[2]), v.b))),
        Fma(Splat(m.m[3]), v.r, Fma(Splat(m.m[4]), v.g, Mul(Splat(m.m[5]), v.b))),
        Fma(Splat(m.m[6]), v.r, Fma(Splat(m.m[7]), v.g, Mul(Splat(m.m[8]), v.b)))
    };
}

LUT_FORCEINLINE SimdFloat SmoothstepAscSoA(float edge0, float edge1, SimdFloat x) noexcept {
    const SimdFloat u = Clamp01(Mul(Sub(x, Splat(edge0)), Splat(1.0f / (edge1 - edge0))));
    return Mul(Mul(u, u), Fnma(Splat(2.0f), u, Splat(3.0f)));
}

LUT_FORCEINLINE SimdVec3 ApplyPathBHighlightKneeSoA(SimdVec3 flat, const PathBKneeContext& ctx) noexcept {
    const SimdFloat zero = Splat(0.0f);
    const SimdFloat r = Max(flat.r, zero);
    const SimdFloat g = Max(flat.g, zero);
    const SimdFloat b = Max(flat.b, zero);
    if (!ctx.knee_active) return {r, g, b};

    const SimdFloat luma = Fma(Splat(0.2126f), r, Fma(Splat(0.7152f), g, Mul(Splat(0.0722f), b)));
    const SimdMask over = CmpGt(luma, Splat(ctx.tk_eff));
    if (!Any(over)) return {r, g, b};

    alignas(32) float r_arr[kSimdWidth], g_arr[kSimdWidth], b_arr[kSimdWidth];
    Store(r_arr, r);
    Store(g_arr, g);
    Store(b_arr, b);
    int mask = Movemask(over);
    while (mask != 0) {
        const uint32_t k = static_cast<uint32_t>(mask & -mask);
        uint32_t idx = 0u;
        for (uint32_t bit = k; bit > 1u; bit >>= 1u) ++idx;
        const Vec3f out = ApplyIdtPathBHighlightKnee({r_arr[idx], g_arr[idx], b_arr[idx]}, ctx);
        r_arr[idx] = out.r;
        g_arr[idx] = out.g;
        b_arr[idx] = out.b;
        mask &= (mask - 1);
    }
    return {Load(r_arr), Load(g_arr), Load(b_arr)};
}

LUT_FORCEINLINE SimdFloat GamutRayTSoA(SimdFloat c, SimdFloat y) noexcept {
    const SimdFloat zero = Splat(0.0f);
    const SimdFloat one = Splat(1.0f);
    const SimdFloat eps = Splat(1e-7f);
    const SimdMask neg = CmpLt(c, zero);
    const SimdMask hi = CmpGt(c, one);
    const SimdFloat num = Select(neg, y, Sub(one, y));
    const SimdFloat den = Select(neg, Sub(y, c), Sub(c, y));
    const SimdMask ok = CmpGt(den, eps);
    const SimdFloat ratio = Select(ok, Div(num, Select(ok, den, one)), zero);
    return Select(MaskOr(neg, hi), Min(one, ratio), one);
}

LUT_FORCEINLINE SimdVec3 GamutCompress709SoA(SimdVec3 lin) noexcept {
    const SimdFloat zero = Splat(0.0f);
    const SimdFloat one = Splat(1.0f);
    const SimdMask oob = MaskOr(
        MaskOr(CmpLt(lin.r, zero), CmpGt(lin.r, one)),
        MaskOr(MaskOr(CmpLt(lin.g, zero), CmpGt(lin.g, one)),
               MaskOr(CmpLt(lin.b, zero), CmpGt(lin.b, one))));
    if (!Any(oob)) return lin;

    const SimdFloat y = Fma(Splat(kLuma709R), lin.r,
        Fma(Splat(kLuma709G), lin.g, Mul(Splat(kLuma709B), lin.b)));

    const SimdFloat minimum = Min(lin.r, Min(lin.g, lin.b));
    const SimdFloat maximum = Max(lin.r, Max(lin.g, lin.b));
    const SimdFloat lower_t = GamutRayTSoA(minimum, y);
    const SimdFloat upper_t = GamutRayTSoA(maximum, y);
    const SimdFloat t = Max(Min(lower_t, upper_t), zero);
    const SimdMask at_black = MaskAnd(CmpLt(minimum, zero),
        MaskAnd(CmpLe(lower_t, upper_t), CmpGt(Sub(y, minimum), Splat(1e-7f))));
    const SimdFloat anchor = Select(at_black, minimum, y);
    const SimdFloat offset = Select(at_black, zero, y);
    const SimdVec3 compressed = Clamp01Vec3({
        Fma(t, Sub(lin.r, anchor), offset),
        Fma(t, Sub(lin.g, anchor), offset),
        Fma(t, Sub(lin.b, anchor), offset)
    });
    const SimdMask y_le0 = CmpLe(y, zero);
    const SimdMask y_ge1 = CmpGe(y, one);
    const SimdVec3 clamped_y{
        Select(y_ge1, one, Select(y_le0, zero, compressed.r)),
        Select(y_ge1, one, Select(y_le0, zero, compressed.g)),
        Select(y_ge1, one, Select(y_le0, zero, compressed.b))
    };
    return {
        Select(oob, clamped_y.r, lin.r),
        Select(oob, clamped_y.g, lin.g),
        Select(oob, clamped_y.b, lin.b)
    };
}

LUT_FORCEINLINE SimdVec3 ApplyGentleShoulder709SoA(SimdVec3 lin) noexcept {
    const SimdFloat zero = Splat(0.0f);
    SimdFloat r = lin.r;
    SimdFloat g = lin.g;
    SimdFloat b = lin.b;

    const SimdFloat min_c = Min(r, Min(g, b));
    const SimdMask has_neg = CmpLt(min_c, zero);
    if (Any(has_neg)) {
        const SimdFloat y = Fma(Splat(kLuma709R), r,
            Fma(Splat(kLuma709G), g, Mul(Splat(kLuma709B), b)));
        const SimdFloat denom = Sub(y, min_c);
        const SimdMask y_gt0 = CmpGt(y, zero);
        const SimdMask d_gt = CmpGt(denom, Splat(1e-7f));
        const SimdFloat safe_d = Select(d_gt, denom, Splat(1.0f));
        const SimdFloat t = Select(MaskAnd(y_gt0, d_gt), Clamp01(Mul(y, FastRcp(safe_d))), zero);
        const SimdFloat gray = Select(d_gt, zero, y);
        const SimdFloat rn = Fma(t, Sub(r, min_c), gray);
        const SimdFloat gn = Fma(t, Sub(g, min_c), gray);
        const SimdFloat bn = Fma(t, Sub(b, min_c), gray);
        r = Select(has_neg, Select(y_gt0, rn, zero), r);
        g = Select(has_neg, Select(y_gt0, gn, zero), g);
        b = Select(has_neg, Select(y_gt0, bn, zero), b);
    }

    const SimdFloat peak = Max(r, Max(g, b));
    const SimdMask over = CmpGt(peak, Splat(0.75f));
    if (!Any(over)) return {r, g, b};

    const SimdFloat excess = Sub(peak, Splat(0.75f));
    const SimdFloat denom = Add(Splat(0.25f), excess);
    const SimdFloat t_mild = Mul(excess, FastRcp(denom));
    const SimdFloat compressed = Fma(Splat(0.25f), t_mild, Splat(0.75f));
    const SimdFloat scale = Mul(compressed, FastRcp(peak));
    const SimdFloat rs = Mul(r, scale);
    const SimdFloat gs = Mul(g, scale);
    const SimdFloat bs = Mul(b, scale);
    const SimdFloat y_s = Fma(Splat(kLuma709R), rs, Fma(Splat(kLuma709G), gs, Mul(Splat(kLuma709B), bs)));
    const SimdFloat desat = Mul(Splat(0.16f), Mul(t_mild, t_mild));
    return {
        Select(over, Fma(desat, Sub(y_s, rs), rs), r),
        Select(over, Fma(desat, Sub(y_s, gs), gs), g),
        Select(over, Fma(desat, Sub(y_s, bs), bs), b)
    };
}

struct AffineLogParams {
    float x_cut = kVlogXCut;
    float lin_x_floor = -1e30f;
    float lin_slope = 0.0f;
    float lin_offset = 0.0f;
    float log_a = 1.0f;
    float log_b = 0.0f;
    float log_c = 1.0f;
    float log_d = 0.0f;
    float sing_x = 0.0f;
    float sing_tol = 0.0f;
    bool is_affine = false;
};

constexpr AffineLogParams kVLogAffineParams{
    kVlogXCut, 0.0f, 5.6f, 0.125f, 1.0f, kVlogB, kVlogC * 0.3010299956639812f, kVlogD, 0.0f, 0.0f, true};

AffineLogParams BuildAffineLogParams(KnownLogCurveId curve_id) noexcept {
    constexpr float kLog10ToLog2 = 0.3010299956639812f;
    switch (curve_id) {
        case KnownLogCurveId::kPanasonicVLog:
            return kVLogAffineParams;
        case KnownLogCurveId::kSonySLog3:
            return {
                0.01125f, -1e30f,
                (171.2102946929f - 95.0f) / (0.01125f * 1023.0f), 95.0f / 1023.0f,
                1.0f / 0.19f, 0.01f / 0.19f,
                (261.5f * kLog10ToLog2) / 1023.0f, 420.0f / 1023.0f,
                0.0f, 0.0f, true};
        case KnownLogCurveId::kSonySLog2: {
            constexpr float kS2Scale = 876.0f / 1023.0f;
            constexpr float kS2Offset = 64.0f / 1023.0f;
            return {
                0.0f, -1e30f,
                kS2Scale * (3.53881278538813f / 0.9f), kS2Scale * 0.030001222851889303f + kS2Offset,
                155.0f / (0.9f * 219.0f), 0.037584f,
                kS2Scale * 0.432699f * kLog10ToLog2, kS2Scale * 0.646596f + kS2Offset,
                0.0f, 1e-5f, true};
        }
        case KnownLogCurveId::kFujiFLog2:
            return {
                0.000889f, -1e30f, 8.799461f, 0.092864f,
                5.555556f, 0.064829f, 0.245281f * kLog10ToLog2, 0.384316f,
                0.0f, 0.0f, true};
        case KnownLogCurveId::kFujiFLog:
            return {
                0.00089f, -1e30f, 8.735631f, 0.092864f,
                0.555556f, 0.009468f, 0.344676f * kLog10ToLog2, 0.790453f,
                0.0f, 0.0f, true};
        case KnownLogCurveId::kArriLogC4: {
            constexpr float kA = static_cast<float>((262144.0 - 16.0) / 117.45);
            constexpr float kB = static_cast<float>((1023.0 - 95.0) / 1023.0);
            constexpr float kC = static_cast<float>(95.0 / 1023.0);
            constexpr float kT = -0.01805699611991131f;
            constexpr float kLogC = kB / 14.0f;
            return {
                kT, -1e30f, 0.0f, 0.0f,
                kA, 64.0f, kLogC, kC - 6.0f * kLogC,
                kT, 1e-4f, true};
        }
        case KnownLogCurveId::kArriLogC3:
            return {
                0.010591f, -1e30f, 5.367655f, 0.092809f,
                5.555556f, 0.052272f, 0.247190f * kLog10ToLog2, 0.385537f,
                0.0f, 0.0f, true};
        case KnownLogCurveId::kDjiDLog:
            return {
                0.0078f, -1e30f, 6.025f, 0.0929f,
                0.9892f, 0.0108f, 0.256663f * kLog10ToLog2, 0.584555f,
                0.0f, 0.0f, true};
        default:
            return AffineLogParams{};
    }
}

LUT_FORCEINLINE SimdFloat EncodeAffineLogChannelSoA(
    SimdFloat x, const AffineLogParams& p, SimdMask& out_fallback) noexcept {
    if (p.sing_tol > 0.0f) {
        out_fallback = MaskOr(out_fallback, CmpLt(Abs(Sub(x, Splat(p.sing_x))), Splat(p.sing_tol)));
    }
    const SimdFloat lin_seg = Fma(Splat(p.lin_slope), Max(x, Splat(p.lin_x_floor)), Splat(p.lin_offset));
    const SimdFloat arg = Max(Fma(Splat(p.log_a), x, Splat(p.log_b)), Splat(1e-30f));
    const SimdFloat log_seg = Fma(Splat(p.log_c), FastLog2(arg), Splat(p.log_d));
    return Clamp01(Select(CmpLt(x, Splat(p.x_cut)), lin_seg, log_seg));
}

LUT_FORCEINLINE SimdFloat EncodeSpecialCameraLogChannelSoA(
    SimdFloat x, KnownLogCurveId curve_id, float fallback_pivot, SimdMask& out_fallback) noexcept {
    const SimdFloat zero = Splat(0.0f);
    switch (curve_id) {
        case KnownLogCurveId::kAppleLog: {
            out_fallback = MaskOr(out_fallback,
                MaskOr(CmpLt(Abs(Add(x, Splat(0.05641088f))), Splat(1e-4f)),
                       CmpLt(Abs(Sub(x, Splat(0.01f))), Splat(1e-4f))));
            const SimdFloat t = Add(x, Splat(0.05641088f));
            const SimdFloat toe_seg = Mul(Splat(47.28711236f), Mul(t, t));
            const SimdFloat arg = Max(Add(x, Splat(0.00964052f)), Splat(1e-30f));
            const SimdFloat log_seg = Fma(Splat(0.08550479f), FastLog2(arg), Splat(0.69336945f));
            return Clamp01(Select(CmpGe(x, Splat(0.01f)), log_seg,
                Select(CmpGe(x, Splat(-0.05641088f)), toe_seg, zero)));
        }
        case KnownLogCurveId::kNikonNLog: {
            out_fallback = MaskOr(out_fallback,
                MaskOr(CmpLt(Abs(Add(x, Splat(0.0075f))), Splat(1e-4f)),
                       CmpLt(Abs(Sub(x, Splat(0.328f))), Splat(1e-4f))));
            const SimdFloat toe_arg = Max(Add(x, Splat(0.0075f)), zero);
            const SimdFloat toe_seg = Mul(Splat(650.0f / 1023.0f), FastSignedCbrtSoA(toe_arg));
            const SimdFloat log_seg = Fma(Splat((150.0f * 0.6931471805599453f) / 1023.0f),
                FastLog2(Max(x, Splat(1e-30f))), Splat(619.0f / 1023.0f));
            return Clamp01(Select(CmpLt(x, Splat(-0.0075f)), zero,
                Select(CmpLt(x, Splat(0.328f)), toe_seg, log_seg)));
        }
        case KnownLogCurveId::kUnknownWild:
        default: {
            const SimdFloat vlog = EncodeAffineLogChannelSoA(x, kVLogAffineParams, out_fallback);
            if (fallback_pivot > kVlogMidGreyStd - 1e-4f && fallback_pivot < kVlogMidGreyStd + 1e-4f) {
                return vlog;
            }
            const float p = (fallback_pivot <= 0.02f) ? 0.02f : ((fallback_pivot >= 0.98f) ? 0.98f : fallback_pivot);
            const float a = static_cast<float>((static_cast<double>(p) * (1.0 - kVlogMidGreyStd))
                / (static_cast<double>(kVlogMidGreyStd) * (1.0 - p)));
            const SimdFloat num = Mul(Splat(a), vlog);
            const SimdFloat den = Fma(Splat(a - 1.0f), vlog, Splat(1.0f));
            return Clamp01(Div(num, den));
        }
    }
}

LUT_FORCEINLINE SimdFloat FastAcosSoA(SimdFloat x) noexcept {
    const SimdFloat clamped = Max(Splat(-1.0f), Min(Splat(1.0f), x));
    const SimdFloat ax = Abs(clamped);
    SimdFloat poly = Fma(Splat(-0.0187293f), ax, Splat(0.0742610f));
    poly = Fma(poly, ax, Splat(-0.2121144f));
    poly = Fma(poly, ax, Splat(1.5707288f));
    const SimdFloat one_minus_ax = Max(Sub(Splat(1.0f), ax), Splat(0.0f));
    const SimdFloat res = Mul(Sqrt(one_minus_ax), poly);
    return Select(CmpLt(clamped, Splat(0.0f)), Sub(Splat(kPiF), res), res);
}

LUT_FORCEINLINE SimdFloat FastSincFromSqSoA(SimdFloat x_sq) noexcept {
    SimdFloat p = Fma(Splat(-1.0f / 5040.0f), x_sq, Splat(1.0f / 120.0f));
    p = Fnma(x_sq, p, Splat(1.0f / 6.0f));
    return Fnma(x_sq, p, Splat(1.0f));
}

LUT_NOINLINE SimdVec3 ApplySandwichSkinProtectionColdSoA(
    const SimdVec3& lab_base, const SimdVec3& lab_look, float beta) noexcept {
    const SimdFloat dl_norm = Mul(Sub(lab_base.r, Splat(0.68f)), Splat(1.0f / 0.28f));
    const SimdFloat dl_sq = Mul(dl_norm, dl_norm);
    const SimdFloat cb_sq = Fma(lab_base.g, lab_base.g, Mul(lab_base.b, lab_base.b));
    const SimdMask in_box = MaskAnd(
        CmpLt(dl_sq, Splat(1.0f)),
        MaskAnd(CmpGt(cb_sq, Splat(0.000225f)), CmpLt(cb_sq, Splat(0.027225f))));
    const SimdFloat cb = Sqrt(Max(cb_sq, Splat(1e-12f)));
    const SimdFloat dc_norm = Mul(Sub(cb, Splat(0.09f)), Splat(1.0f / 0.075f));
    const SimdFloat dl_dc_sq = Fma(dc_norm, dc_norm, dl_sq);
    const SimdFloat inv_cb = FastRcp(cb);
    const SimdFloat ub_a = Mul(lab_base.g, inv_cb);
    const SimdFloat ub_b = Mul(lab_base.b, inv_cb);
    const SimdFloat cos_skin = Fma(ub_a, Splat(kSkinUnitCos), Mul(ub_b, Splat(kSkinUnitSin)));
    const SimdMask in_cone = MaskAnd(in_box, MaskAnd(CmpLt(dl_dc_sq, Splat(1.0f)), CmpGt(cos_skin, Splat(kCosSkin28))));
    if (!Any(in_cone)) return lab_look;

    const SimdFloat u_skin = Max(Sub(Splat(1.0f), cos_skin), Splat(0.0f));
    SimdFloat dh_poly = Fma(Splat(1.0f / 35.0f), u_skin, Splat(4.0f / 45.0f));
    dh_poly = Fma(dh_poly, u_skin, Splat(1.0f / 3.0f));
    dh_poly = Fma(dh_poly, u_skin, Splat(2.0f));
    const SimdFloat dh_ellip_sq = Mul(u_skin, dh_poly);
    const SimdFloat d_skin_sq = Fma(dh_ellip_sq, Splat(kInvSigmaHRadSq), dl_dc_sq);
    const SimdMask in_skin = MaskAnd(in_cone, CmpLt(d_skin_sq, Splat(1.0f)));
    if (!Any(in_skin)) return lab_look;

    const SimdFloat one_minus_d2 = Sub(Splat(1.0f), d_skin_sq);
    const SimdFloat w_skin = Mul(Splat(beta), Mul(one_minus_d2, one_minus_d2));

    const SimdFloat cart_a = Fma(w_skin, Sub(lab_base.g, lab_look.g), lab_look.g);
    const SimdFloat cart_b = Fma(w_skin, Sub(lab_base.b, lab_look.b), lab_look.b);

    const SimdFloat clook_sq = Fma(lab_look.g, lab_look.g, Mul(lab_look.b, lab_look.b));
    const SimdFloat clook = Sqrt(clook_sq);
    const SimdFloat tau_c = SmoothstepAscSoA(0.002f, 0.015f, clook);
    const SimdFloat safe_clook = Max(clook, Splat(1e-12f));
    const SimdFloat inv_clook = FastRcp(safe_clook);
    const SimdFloat ul_a = Mul(lab_look.g, inv_clook);
    const SimdFloat ul_b = Mul(lab_look.b, inv_clook);
    const SimdFloat cos_blend = Fma(ub_a, ul_a, Mul(ub_b, ul_b));
    const SimdFloat tau_ang = SmoothstepAscSoA(-0.95f, -0.65f, cos_blend);
    const SimdFloat tau = Mul(tau_c, tau_ang);

    const SimdFloat theta = FastAcosSoA(cos_blend);
    const SimdFloat theta_sq = Mul(theta, theta);
    const SimdFloat omw = Sub(Splat(1.0f), w_skin);
    const SimdFloat w_a = Mul(omw, FastSincFromSqSoA(Mul(Mul(omw, omw), theta_sq)));
    const SimdFloat w_b = Mul(w_skin, FastSincFromSqSoA(Mul(Mul(w_skin, w_skin), theta_sq)));
    const SimdFloat dir_a = Fma(w_a, ul_a, Mul(w_b, ub_a));
    const SimdFloat dir_b = Fma(w_a, ul_b, Mul(w_b, ub_b));
    const SimdFloat dir_norm_sq = Fma(dir_a, dir_a, Mul(dir_b, dir_b));
    const SimdMask dir_ok = MaskAnd(CmpGt(tau, Splat(0.0f)), CmpGt(dir_norm_sq, Splat(1e-12f)));
    const SimdFloat inv_dir = FastRsqrt(Max(dir_norm_sq, Splat(1e-12f)));
    const SimdFloat c_prot = Fma(w_skin, Sub(cb, clook), clook);
    const SimdFloat slerp_a = Mul(c_prot, Mul(dir_a, inv_dir));
    const SimdFloat slerp_b = Mul(c_prot, Mul(dir_b, inv_dir));
    const SimdFloat prot_a = Select(dir_ok, Fma(tau, Sub(slerp_a, cart_a), cart_a), cart_a);
    const SimdFloat prot_b = Select(dir_ok, Fma(tau, Sub(slerp_b, cart_b), cart_b), cart_b);
    return {
        lab_look.r,
        Select(in_skin, prot_a, lab_look.g),
        Select(in_skin, prot_b, lab_look.b)
    };
}

LUT_FORCEINLINE SimdVec3 ApplyHkDensitySoA(SimdVec3 lab_prot, float k_density) noexcept {
    if (k_density <= 0.0f) return lab_prot;
    const SimdFloat zero = Splat(0.0f);
    const SimdFloat a = lab_prot.g;
    const SimdFloat b = lab_prot.b;
    const SimdFloat c_sq = Fma(a, a, Mul(b, b));
    const SimdMask active = MaskAnd(CmpGt(lab_prot.r, zero), CmpGt(c_sq, Splat(1e-12f)));
    if (!Any(active)) return lab_prot;

    const SimdFloat inv_c = FastRsqrt(Max(c_sq, Splat(1e-12f)));
    const SimdFloat cos_delta = Mul(Fma(a, Splat(kHkPeakCos), Mul(b, Splat(kHkPeakSin))), inv_c);
    const SimdFloat w_hue = Fma(Splat(0.25f), cos_delta, Splat(1.0f));
    const SimdFloat c_pow_16 = FastPow08FromSqSoA(Max(c_sq, Splat(1e-12f)));
    const SimdFloat x = Mul(Mul(Splat(k_density), c_pow_16), w_hue);
    const SimdFloat l_dense = Select(active, Mul(lab_prot.r, FastExpNegSmallSoA(x)), lab_prot.r);
    return {l_dense, a, b};
}

struct SdrBakeContext {
    Mat3f to_709{};
    Mat3f to_camera{};
    Mat3f to_working{};
    Mat3f white_balance{};
    IdtTargetGamut working_gamut = IdtTargetGamut::kLinearRec709;
    AffineLogParams affine_log{};
    BakeLutSampling base_sampling{};
    BakeLutSampling look_sampling{};
    Vec3f base_constant_lab{};
    Vec3f look_constant_lab{};
    bool has_base = false;
    bool has_look = false;
    bool tech_base = false;
    bool direct_look = false;
    float alpha1 = 1.0f;
    float alpha2 = 1.0f;
    float t_cct = 0.0f;
    float skin_beta = 0.75f;
    float hk_k = 0.25f;
    float t_knee = 0.82f;
    float eta_desat = 0.65f;
};

inline SdrBakeContext BuildSdrBakeContext(
    ColorSpaceId input_space, const DualLutRecipeParams& params) noexcept {
    SdrBakeContext ctx{};
    const IdtTargetGamut gamut = ResolveRecipeIdtTargetGamut(params);
    const ColorSpaceId working_space = (gamut == IdtTargetGamut::kLinearVGamut)
        ? ColorSpaceId::kLinearVGamut : ColorSpaceId::kLinearRec709;
    const BakeMatrices mats = PrepareMatrices(input_space, working_space, params);
    ctx.to_709 = mats.to_output;
    const float reference_gain = SanitizeClampF(params.sdr_reference_exposure_gain, 0.25f, 4.0f, 1.0f);
    if (reference_gain != 1.0f) {
        for (float& coefficient : ctx.to_709.m) coefficient *= reference_gain;
    }
    ctx.to_camera = mats.to_camera;
    ctx.to_working = mats.to_working;
    ctx.white_balance = mats.white_balance;
    ctx.working_gamut = gamut;

    ctx.alpha1 = SanitizeClampF(params.base_opacity, 0.0f, 1.0f, 1.0f);
    ctx.alpha2 = SanitizeClampF(params.look_opacity, 0.0f, 1.0f, 1.0f);
    ctx.has_base = (params.base_lut != nullptr && params.base_lut->dimension >= 2u && ctx.alpha1 > 0.0f);
    ctx.has_look = (params.look_lut != nullptr && params.look_lut->dimension >= 2u && ctx.alpha2 > 0.0f);
    ctx.tech_base = ctx.has_base && params.base_lut->detected_role == LutRoleType::kTechnicalBaseLog;
    ctx.direct_look = ctx.has_base && ctx.has_look && (ctx.alpha1 >= 1.0f);
    if (ctx.tech_base) {
        ctx.affine_log = BuildAffineLogParams(params.base_lut->detected_curve_id);
    }

    if (ctx.has_base) {
        ctx.base_sampling = params.base_lut->bake_sampling.valid
            ? params.base_lut->bake_sampling : PrepareBakeLutSampling(*params.base_lut, false);
        if (ctx.base_sampling.constant) {
            const Vec3f code = params.base_lut->grid.front();
            ctx.base_constant_lab = Linear709ToOklab(
                Vec3f(Bt1886ToLinear(code.r), Bt1886ToLinear(code.g), Bt1886ToLinear(code.b)));
        }
    }
    if (ctx.has_look) {
        ctx.look_sampling = params.look_lut->bake_sampling.valid
            ? params.look_lut->bake_sampling : PrepareBakeLutSampling(*params.look_lut, false);
        if (ctx.look_sampling.constant) {
            const Vec3f code = params.look_lut->grid.front();
            ctx.look_constant_lab = Linear709ToOklab(
                Vec3f(Bt1886ToLinear(code.r), Bt1886ToLinear(code.g), Bt1886ToLinear(code.b)));
        }
    }

    const float cct = SanitizeClampF(params.ambient_cct_kelvin, 1500.0f, 20000.0f, 5500.0f);
    ctx.t_cct = (cct < 4200.0f)
        ? (1.0f - SanitizeClampF((cct - 2700.0f) / 1500.0f, 0.0f, 1.0f, 0.0f))
        : 0.0f;
    if (ctx.t_cct > 0.0f) {
        ctx.t_cct = ctx.t_cct * ctx.t_cct * (3.0f - 2.0f * ctx.t_cct);
    }
    ctx.skin_beta = SanitizeClampF(params.skin_protect_strength, 0.0f, 1.0f, 0.75f);
    ctx.hk_k = SanitizeClampF(params.hk_density_strength, 0.0f, 2.0f, 0.25f);
    ctx.t_knee = SanitizeClampF(params.highlight_knee_t, 0.50f, 0.99f, 0.82f);
    ctx.eta_desat = SanitizeClampF(params.highlight_desat_eta, 0.0f, 1.0f, 0.65f);
    return ctx;
}

LUT_FORCEINLINE void StoreScalarNode(uint16_t* out, const Vec3f& value) noexcept {
    out[0] = Float32ToFloat16(value.r);
    out[1] = Float32ToFloat16(value.g);
    out[2] = Float32ToFloat16(value.b);
    out[3] = 0x3c00u;
}

constexpr uint32_t kTile = 256u;
constexpr uint32_t kTileVecs = kTile / kSimdWidth;

struct TileRgb {
    alignas(32) float r[kTile];
    alignas(32) float g[kTile];
    alignas(32) float b[kTile];
};

LUT_FORCEINLINE SimdVec3 LoadTileVec(const TileRgb& t, uint32_t offset) noexcept {
    return {Load(t.r + offset), Load(t.g + offset), Load(t.b + offset)};
}

LUT_FORCEINLINE void StoreTileVec(TileRgb& t, uint32_t offset, SimdVec3 v) noexcept {
    Store(t.r + offset, v.r);
    Store(t.g + offset, v.g);
    Store(t.b + offset, v.b);
}

LUT_NOINLINE void FillConstantTile(const Vec3f& c, TileRgb& out, uint32_t vec_count) noexcept {
    const SimdVec3 v{Splat(c.r), Splat(c.g), Splat(c.b)};
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        StoreTileVec(out, off, v);
    }
}

LUT_NOINLINE void ApplyPathBHighlightKneeTile(
    TileRgb& in_lin, uint32_t vec_count, const PathBKneeContext& knee) noexcept {
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        StoreTileVec(in_lin, off, ApplyPathBHighlightKneeSoA(LoadTileVec(in_lin, off), knee));
    }
}

LUT_NOINLINE void ApplyMat3Tile(
    const Mat3f& m, const TileRgb& in, TileRgb& out, uint32_t vec_count) noexcept {
    const SimdFloat m0 = Splat(m.m[0]), m1 = Splat(m.m[1]), m2 = Splat(m.m[2]);
    const SimdFloat m3 = Splat(m.m[3]), m4 = Splat(m.m[4]), m5 = Splat(m.m[5]);
    const SimdFloat m6 = Splat(m.m[6]), m7 = Splat(m.m[7]), m8 = Splat(m.m[8]);
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        const SimdVec3 v = LoadTileVec(in, off);
        StoreTileVec(out, off, {
            Fma(m0, v.r, Fma(m1, v.g, Mul(m2, v.b))),
            Fma(m3, v.r, Fma(m4, v.g, Mul(m5, v.b))),
            Fma(m6, v.r, Fma(m7, v.g, Mul(m8, v.b)))
        });
    }
}

LUT_NOINLINE void ApplyGentleShoulder709Tile(
    const TileRgb& in, TileRgb& out, uint32_t vec_count) noexcept {
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        StoreTileVec(out, off, ApplyGentleShoulder709SoA(LoadTileVec(in, off)));
    }
}

LUT_NOINLINE void EncodeAffineLogTile(
    const TileRgb& cam, const AffineLogParams& p, TileRgb& out,
    uint32_t* fb_bits, uint32_t vec_count) noexcept {
    const bool check_sing = p.sing_tol > 0.0f;
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        const SimdVec3 v = LoadTileVec(cam, off);
        SimdMask fb = CmpLt(Splat(1.0f), Splat(0.0f));
        const SimdVec3 code{
            EncodeAffineLogChannelSoA(v.r, p, fb),
            EncodeAffineLogChannelSoA(v.g, p, fb),
            EncodeAffineLogChannelSoA(v.b, p, fb)};
        StoreTileVec(out, off, code);
        if (check_sing) {
            fb_bits[i] |= static_cast<uint32_t>(Movemask(fb));
        }
    }
}

LUT_NOINLINE void EncodeSpecialCameraLogTile(
    const TileRgb& cam, KnownLogCurveId curve_id, float fallback_pivot,
    TileRgb& out, uint32_t* fb_bits, uint32_t vec_count) noexcept {
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        const SimdVec3 v = LoadTileVec(cam, off);
        SimdMask fb = CmpLt(Splat(1.0f), Splat(0.0f));
        const SimdVec3 code{
            EncodeSpecialCameraLogChannelSoA(v.r, curve_id, fallback_pivot, fb),
            EncodeSpecialCameraLogChannelSoA(v.g, curve_id, fallback_pivot, fb),
            EncodeSpecialCameraLogChannelSoA(v.b, curve_id, fallback_pivot, fb)};
        StoreTileVec(out, off, code);
        fb_bits[i] |= static_cast<uint32_t>(Movemask(fb));
    }
}

LUT_NOINLINE void EncodeRec709WithJoinCheckTile(
    const TileRgb& lin, TileRgb& code_out, uint32_t* fb_bits, uint32_t vec_count) noexcept {
    const SimdFloat cut = Splat(k709LinearCut);
    const SimdFloat tol = Splat(1e-5f);
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        const SimdVec3 v = LoadTileVec(lin, off);
        const SimdMask fb = MaskOr(
            CmpLt(Abs(Sub(v.r, cut)), tol),
            MaskOr(CmpLt(Abs(Sub(v.g, cut)), tol), CmpLt(Abs(Sub(v.b, cut)), tol)));
        fb_bits[i] |= static_cast<uint32_t>(Movemask(fb));
        StoreTileVec(code_out, off, EncodeRec709Vec3SoA(v));
    }
}

#if defined(LUT_SIMD_AVX2)
LUT_FORCEINLINE void EvalTetHalfAvx2(
    const Vec3f* grid, const int32_t* t_i0, const int32_t* t_i1,
    const int32_t* t_i2, const int32_t* t_i3,
    const float* t_f0, const float* t_f1, const float* t_f2,
    uint32_t k0, __m128& r4, __m128& g4, __m128& b4) noexcept {
    const __m128 zero128 = _mm_setzero_ps();
    const __m128 one128 = _mm_set1_ps(1.0f);
    __m128 l[4];
    for (uint32_t lane = 0u; lane < 4u; ++lane) {
        const uint32_t k = k0 + lane;
        const __m128 c0 = _mm_load_ps(&grid[t_i0[k]].r);
        const __m128 c1 = _mm_load_ps(&grid[t_i1[k]].r);
        const __m128 c2 = _mm_load_ps(&grid[t_i2[k]].r);
        const __m128 c3 = _mm_load_ps(&grid[t_i3[k]].r);
        __m128 res = _mm_fmadd_ps(_mm_broadcast_ss(&t_f0[k]), _mm_sub_ps(c1, c0), c0);
        res = _mm_fmadd_ps(_mm_broadcast_ss(&t_f1[k]), _mm_sub_ps(c2, c1), res);
        l[lane] = _mm_fmadd_ps(_mm_broadcast_ss(&t_f2[k]), _mm_sub_ps(c3, c2), res);
    }
    _MM_TRANSPOSE4_PS(l[0], l[1], l[2], l[3]);
    r4 = _mm_min_ps(_mm_blendv_ps(zero128, l[0], _mm_cmpgt_ps(l[0], zero128)), one128);
    g4 = _mm_min_ps(_mm_blendv_ps(zero128, l[1], _mm_cmpgt_ps(l[1], zero128)), one128);
    b4 = _mm_min_ps(_mm_blendv_ps(zero128, l[2], _mm_cmpgt_ps(l[2], zero128)), one128);

}
#endif

LUT_NOINLINE void SampleLutTetrahedralTile(
    const ParsedCubeLut& lut, const TileRgb& in, TileRgb& out,
    uint32_t vec_count) noexcept {
    const int32_t N = static_cast<int32_t>(lut.dimension);
    const Vec3f* grid = lut.grid.data();
    const bool is_default_domain = !lut.has_custom_domain ||
        (lut.domain_min.r == 0.0f && lut.domain_max.r == 1.0f &&
         lut.domain_min.g == 0.0f && lut.domain_max.g == 1.0f &&
         lut.domain_min.b == 0.0f && lut.domain_max.b == 1.0f);

#if defined(LUT_SIMD_AVX2)
    constexpr uint32_t kSubVecs = 4u;
    constexpr uint32_t kSubNodes = kSubVecs * kSimdWidth;
    alignas(32) int32_t t_i0[kSubNodes], t_i1[kSubNodes], t_i2[kSubNodes], t_i3[kSubNodes];
    alignas(32) float t_f0[kSubNodes], t_f1[kSubNodes], t_f2[kSubNodes];

    const int32_t max_u = N - 1;
    const SimdFloat max_idx_f = Splat(static_cast<float>(max_u));
    const SimdInt max_idx_i = SplatI(max_u);
    const SimdInt one_i = SplatI(1);
    const SimdInt n_i = SplatI(N);
    const SimdInt n2_i = SplatI(N * N);

    for (uint32_t sub_start = 0u; sub_start < vec_count; sub_start += kSubVecs) {
        const uint32_t sub_vecs = (vec_count - sub_start < kSubVecs) ? (vec_count - sub_start) : kSubVecs;
        const uint32_t sub_off = sub_start * kSimdWidth;

        // Pass A: vectorized index and barycentric weight generation (reads `in` completely before `out` writes)
        if (is_default_domain) {
            for (uint32_t v = 0u, loff = 0u; v < sub_vecs; ++v, loff += kSimdWidth) {
                const SimdVec3 in_v = LoadTileVec(in, sub_off + loff);
                const SimdFloat pr = Mul(Clamp01(in_v.r), max_idx_f);
                const SimdFloat pg = Mul(Clamp01(in_v.g), max_idx_f);
                const SimdFloat pb = Mul(Clamp01(in_v.b), max_idx_f);

                const SimdInt i0r = MinI(ToInt(pr), max_idx_i);
                const SimdInt i0g = MinI(ToInt(pg), max_idx_i);
                const SimdInt i0b = MinI(ToInt(pb), max_idx_i);
                const SimdInt i1r = MinI(AddI(i0r, one_i), max_idx_i);
                const SimdInt i1g = MinI(AddI(i0g, one_i), max_idx_i);
                const SimdInt i1b = MinI(AddI(i0b, one_i), max_idx_i);

                SimdFloat f0 = Sub(pr, ToFloat(i0r));
                SimdFloat f1 = Sub(pg, ToFloat(i0g));
                SimdFloat f2 = Sub(pb, ToFloat(i0b));

                const SimdInt base_idx = AddI(MulI(AddI(MulI(i0b, n_i), i0g), n_i), i0r);
                SimdInt d0 = SubI(i1r, i0r);
                SimdInt d1 = MulI(SubI(i1g, i0g), n_i);
                SimdInt d2 = MulI(SubI(i1b, i0b), n2_i);

                simd::detail::SwapTetEdge(f0, d0, f1, d1);
                simd::detail::SwapTetEdge(f1, d1, f2, d2);
                simd::detail::SwapTetEdge(f0, d0, f1, d1);

                const SimdInt idx1 = AddI(base_idx, d0);
                const SimdInt idx2 = AddI(idx1, d1);
                const SimdInt idx3 = AddI(idx2, d2);

                StoreI(t_i0 + loff, base_idx);
                StoreI(t_i1 + loff, idx1);
                StoreI(t_i2 + loff, idx2);
                StoreI(t_i3 + loff, idx3);
                Store(t_f0 + loff, f0);
                Store(t_f1 + loff, f1);
                Store(t_f2 + loff, f2);
            }
        } else {
            for (uint32_t v = 0u, loff = 0u; v < sub_vecs; ++v, loff += kSimdWidth) {
                const SimdVec3 in_v = LoadTileVec(in, sub_off + loff);
                const SimdFloat u = NormalizeLutCoordSoA(
                    in_v.r, lut.domain_min.r, lut.domain_max.r, lut.domain_inv_span.r, lut.has_custom_domain);
                const SimdFloat g_u = NormalizeLutCoordSoA(
                    in_v.g, lut.domain_min.g, lut.domain_max.g, lut.domain_inv_span.g, lut.has_custom_domain);
                const SimdFloat b_u = NormalizeLutCoordSoA(
                    in_v.b, lut.domain_min.b, lut.domain_max.b, lut.domain_inv_span.b, lut.has_custom_domain);

                const SimdFloat pr = Mul(u, max_idx_f);
                const SimdFloat pg = Mul(g_u, max_idx_f);
                const SimdFloat pb = Mul(b_u, max_idx_f);

                const SimdInt i0r = MinI(ToInt(pr), max_idx_i);
                const SimdInt i0g = MinI(ToInt(pg), max_idx_i);
                const SimdInt i0b = MinI(ToInt(pb), max_idx_i);
                const SimdInt i1r = MinI(AddI(i0r, one_i), max_idx_i);
                const SimdInt i1g = MinI(AddI(i0g, one_i), max_idx_i);
                const SimdInt i1b = MinI(AddI(i0b, one_i), max_idx_i);

                SimdFloat f0 = Sub(pr, ToFloat(i0r));
                SimdFloat f1 = Sub(pg, ToFloat(i0g));
                SimdFloat f2 = Sub(pb, ToFloat(i0b));

                const SimdInt base_idx = AddI(MulI(AddI(MulI(i0b, n_i), i0g), n_i), i0r);
                SimdInt d0 = SubI(i1r, i0r);
                SimdInt d1 = MulI(SubI(i1g, i0g), n_i);
                SimdInt d2 = MulI(SubI(i1b, i0b), n2_i);

                simd::detail::SwapTetEdge(f0, d0, f1, d1);
                simd::detail::SwapTetEdge(f1, d1, f2, d2);
                simd::detail::SwapTetEdge(f0, d0, f1, d1);

                const SimdInt idx1 = AddI(base_idx, d0);
                const SimdInt idx2 = AddI(idx1, d1);
                const SimdInt idx3 = AddI(idx2, d2);

                StoreI(t_i0 + loff, base_idx);
                StoreI(t_i1 + loff, idx1);
                StoreI(t_i2 + loff, idx2);
                StoreI(t_i3 + loff, idx3);
                Store(t_f0 + loff, f0);
                Store(t_f1 + loff, f1);
                Store(t_f2 + loff, f2);
            }
        }

        // Pass B: 128-bit vertex interpolation + transpose
        for (uint32_t v = 0u, loff = 0u; v < sub_vecs; ++v, loff += kSimdWidth) {
            __m128 r_lo, g_lo, b_lo, r_hi, g_hi, b_hi;
            EvalTetHalfAvx2(grid, t_i0, t_i1, t_i2, t_i3, t_f0, t_f1, t_f2,
                            loff, r_lo, g_lo, b_lo);
            EvalTetHalfAvx2(grid, t_i0, t_i1, t_i2, t_i3, t_f0, t_f1, t_f2,
                            loff + 4u, r_hi, g_hi, b_hi);
            const uint32_t goff = sub_off + loff;
            _mm_store_ps(out.r + goff, r_lo);
            _mm_store_ps(out.r + goff + 4u, r_hi);
            _mm_store_ps(out.g + goff, g_lo);
            _mm_store_ps(out.g + goff + 4u, g_hi);
            _mm_store_ps(out.b + goff, b_lo);
            _mm_store_ps(out.b + goff + 4u, b_hi);
        }
    }
#else
    if (is_default_domain) {
        for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
            const SimdVec3 v = LoadTileVec(in, off);
            const SimdVec3 sampled = SampleLutTetrahedralNormalizedCoreSoA(
                grid, N, Clamp01(v.r), Clamp01(v.g), Clamp01(v.b));
            StoreTileVec(out, off, {Clamp01(sampled.r), Clamp01(sampled.g), Clamp01(sampled.b)});
        }
    } else {
        for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
            const SimdVec3 v = LoadTileVec(in, off);
            const SimdFloat u = NormalizeLutCoordSoA(
                v.r, lut.domain_min.r, lut.domain_max.r, lut.domain_inv_span.r, lut.has_custom_domain);
            const SimdFloat g_u = NormalizeLutCoordSoA(
                v.g, lut.domain_min.g, lut.domain_max.g, lut.domain_inv_span.g, lut.has_custom_domain);
            const SimdFloat b_u = NormalizeLutCoordSoA(
                v.b, lut.domain_min.b, lut.domain_max.b, lut.domain_inv_span.b, lut.has_custom_domain);
            const SimdVec3 sampled = SampleLutTetrahedralNormalizedCoreSoA(grid, N, u, g_u, b_u);
            StoreTileVec(out, off, {Clamp01(sampled.r), Clamp01(sampled.g), Clamp01(sampled.b)});
        }
    }
#endif
}

LUT_NOINLINE void DecodeDisplayToOklabTile(
    const TileRgb& code_in, TileRgb& lab_out, uint32_t vec_count) noexcept {
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        const SimdVec3 lin = DecodeBt1886Clamped01RgbSoA(LoadTileVec(code_in, off));
        StoreTileVec(lab_out, off, Linear709PosToOklabSoA(lin));
    }
}

LUT_NOINLINE void BlendRefToBaseOklabTile(
    const TileRgb& ref_code, TileRgb& lab_base, float alpha1, uint32_t vec_count) noexcept {
    const SimdFloat a1 = Splat(alpha1);
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        const SimdVec3 lab_ref = Linear709PosToOklabSoA(
            DecodeBt1886Clamped01RgbSoA(LoadTileVec(ref_code, off)));
        const SimdVec3 lb = LoadTileVec(lab_base, off);
        StoreTileVec(lab_base, off, {
            Fma(a1, Sub(lb.r, lab_ref.r), lab_ref.r),
            Fma(a1, Sub(lb.g, lab_ref.g), lab_ref.g),
            Fma(a1, Sub(lb.b, lab_ref.b), lab_ref.b)});
    }
}

LUT_NOINLINE void OklabToLegal709FloatTile(
    const TileRgb& lab_in, TileRgb& lin_out, uint32_t vec_count) noexcept {
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        StoreTileVec(lin_out, off, GamutCompress709SoA(OklabToLinear709SoA(LoadTileVec(lab_in, off))));
    }
}

LUT_NOINLINE void EncodeBt1886Tile(
    const TileRgb& lin_in, TileRgb& code_out, uint32_t vec_count) noexcept {
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        StoreTileVec(code_out, off, EncodeBt1886Clamped01RgbSoA(LoadTileVec(lin_in, off)));
    }
}

LUT_NOINLINE void ApplySkinPostPassTile(
    const TileRgb& lab_base, TileRgb& lab_look, float skin_beta,
    const uint16_t* skin_offsets, uint32_t skin_count) noexcept {
    for (uint32_t s = 0u; s < skin_count; ++s) {
        const uint32_t off = skin_offsets[s];
        const SimdVec3 lb = LoadTileVec(lab_base, off);
        const SimdVec3 ll = LoadTileVec(lab_look, off);
        StoreTileVec(lab_look, off, ApplySandwichSkinProtectionColdSoA(lb, ll, skin_beta));
    }
}

LUT_NOINLINE void ApplyLookBlendDampSkinTile(
    const TileRgb& lab_base, TileRgb& lab_look,
    float alpha2, float t_cct, float skin_beta, uint32_t vec_count) noexcept {
    uint16_t skin_offsets[kTileVecs]{};
    uint32_t skin_count = 0u;
    const bool blend_look = alpha2 < 1.0f;
    const bool warm_damp = t_cct > 0.0f;
    const bool protect_skin = skin_beta > 0.0f;
    const SimdFloat a2 = Splat(alpha2);
    const SimdFloat damp_k = Splat(0.55f * t_cct);
    const SimdFloat one = Splat(1.0f);
    const SimdFloat zero = Splat(0.0f);

    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        const SimdVec3 lb = LoadTileVec(lab_base, off);
        const SimdVec3 ll_raw = LoadTileVec(lab_look, off);
        SimdVec3 ll = ll_raw;
        if (blend_look) {
            ll = {
                Fma(a2, Sub(ll_raw.r, lb.r), lb.r),
                Fma(a2, Sub(ll_raw.g, lb.g), lb.g),
                Fma(a2, Sub(ll_raw.b, lb.b), lb.b)};
        }
        if (warm_damp) {
            const SimdFloat da = Sub(ll.g, lb.g);
            const SimdFloat db = Sub(ll.b, lb.b);
            const SimdFloat sw = Sub(one, Clamp01(lb.r));
            const SimdFloat lam = Fnma(damp_k, Mul(sw, sw), one);
            ll = {
                ll.r,
                Add(lb.g, Select(CmpGt(da, zero), Mul(da, lam), da)),
                Add(lb.b, Select(CmpGt(db, zero), Mul(db, lam), db))};
        }
        StoreTileVec(lab_look, off, ll);

        if (protect_skin) {
            const SimdFloat dl_norm = Mul(Sub(lb.r, Splat(0.68f)), Splat(1.0f / 0.28f));
            const SimdFloat dl_sq = Mul(dl_norm, dl_norm);
            const SimdFloat cb_sq = Fma(lb.g, lb.g, Mul(lb.b, lb.b));
            const SimdMask in_hue = MaskAnd(
                MaskAnd(CmpGt(lb.g, zero), CmpGt(lb.b, zero)),
                MaskAnd(CmpGt(lb.b, Mul(Splat(0.245f), lb.g)), CmpLt(lb.b, Mul(Splat(2.76f), lb.g))));
            const SimdMask in_box = MaskAnd(
                in_hue,
                MaskAnd(CmpLt(dl_sq, one),
                        MaskAnd(CmpGt(cb_sq, Splat(0.000225f)), CmpLt(cb_sq, Splat(0.027225f)))));
            if (Any(in_box)) {
                skin_offsets[skin_count++] = static_cast<uint16_t>(off);
            }
        }
    }

    if (skin_count > 0u) {
        ApplySkinPostPassTile(lab_base, lab_look, skin_beta, skin_offsets, skin_count);
    }
}

LUT_NOINLINE void ApplyHkDesatTile(
    const TileRgb& lab_prot, TileRgb& lab_final,
    float hk_k, float t_knee, float eta_desat, uint32_t vec_count) noexcept {
    const SimdFloat eta = Splat(eta_desat);
    const SimdFloat one = Splat(1.0f);
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        const SimdVec3 lab_dense = ApplyHkDensitySoA(LoadTileVec(lab_prot, off), hk_k);
        const SimdFloat s_hi = SmoothstepAscSoA(t_knee, 1.0f, lab_dense.r);
        const SimdFloat chroma_scale = Fnma(eta, Mul(s_hi, s_hi), one);
        StoreTileVec(lab_final, off, {
            Clamp01(lab_dense.r),
            Mul(lab_dense.g, chroma_scale),
            Mul(lab_dense.b, chroma_scale)});
    }
}

template<bool CheckNegZero>
LUT_NOINLINE void OklabToLegalLinear709Tile(
    const TileRgb& lab_final, TileRgb& lin_out, uint32_t* fb_bits, uint32_t vec_count,
    float dark_limit) noexcept {
    const SimdFloat zero = Splat(0.0f);
    const SimdFloat dark_hi = Splat(dark_limit);
    for (uint32_t i = 0u, off = 0u; i < vec_count; ++i, off += kSimdWidth) {
        const SimdVec3 raw = OklabToLinear709DoubleSoA(LoadTileVec(lab_final, off));
        const SimdVec3 legal_lin709 = GamutCompress709SoA(raw);
        SimdMask dr = MaskAnd(CmpGt(legal_lin709.r, zero), CmpLt(legal_lin709.r, dark_hi));
        SimdMask dg = MaskAnd(CmpGt(legal_lin709.g, zero), CmpLt(legal_lin709.g, dark_hi));
        SimdMask db = MaskAnd(CmpGt(legal_lin709.b, zero), CmpLt(legal_lin709.b, dark_hi));
        if constexpr (CheckNegZero) {
            const SimdFloat neg_tol = Splat(-2.0e-6f);
            dr = MaskOr(dr, MaskAnd(CmpGt(raw.r, neg_tol), CmpLt(raw.r, zero)));
            dg = MaskOr(dg, MaskAnd(CmpGt(raw.g, neg_tol), CmpLt(raw.g, zero)));
            db = MaskOr(db, MaskAnd(CmpGt(raw.b, neg_tol), CmpLt(raw.b, zero)));
        }
        fb_bits[i] |= static_cast<uint32_t>(Movemask(MaskOr(dr, MaskOr(dg, db))));
        StoreTileVec(lin_out, off, legal_lin709);
    }
}

template<bool Srgb>
LUT_NOINLINE void EncodeDisplayStoreTile(
    const TileRgb& lin_in, uint16_t* out, uint32_t* fb_bits, uint32_t count) noexcept {
    const uint32_t full_vecs = count / kSimdWidth;
    const uint32_t rem = count - full_vecs * kSimdWidth;
    const SimdFloat cut = Splat(kSrgbLinearCut);
    const SimdFloat tolerance = Splat(1e-6f);

    for (uint32_t i = 0u, off = 0u; i < full_vecs; ++i, off += kSimdWidth) {
        const SimdVec3 linear = LoadTileVec(lin_in, off);
        SimdVec3 code;
        if constexpr (Srgb) {
            code = {EncodeSrgbChannelSoA(linear.r), EncodeSrgbChannelSoA(linear.g),
                    EncodeSrgbChannelSoA(linear.b)};
            const SimdMask near_cut = MaskOr(CmpLt(Abs(Sub(linear.r, cut)), tolerance),
                MaskOr(CmpLt(Abs(Sub(linear.g, cut)), tolerance),
                       CmpLt(Abs(Sub(linear.b, cut)), tolerance)));
            fb_bits[i] |= static_cast<uint32_t>(Movemask(near_cut));
        } else {
            code = EncodeBt1886Clamped01RgbSoA(linear);
        }
        StoreRgba16fBatch(out + 4u * off, code);
    }

    if (rem > 0u) {
        const uint32_t off = full_vecs * kSimdWidth;
        const SimdVec3 linear = LoadTileVec(lin_in, off);
        SimdVec3 code;
        if constexpr (Srgb) {
            code = {EncodeSrgbChannelSoA(linear.r), EncodeSrgbChannelSoA(linear.g),
                    EncodeSrgbChannelSoA(linear.b)};
            const SimdMask near_cut = MaskOr(CmpLt(Abs(Sub(linear.r, cut)), tolerance),
                MaskOr(CmpLt(Abs(Sub(linear.g, cut)), tolerance),
                       CmpLt(Abs(Sub(linear.b, cut)), tolerance)));
            fb_bits[full_vecs] |= static_cast<uint32_t>(Movemask(near_cut));
        } else {
            code = EncodeBt1886Clamped01RgbSoA(linear);
        }
        alignas(32) float r[kSimdWidth], g[kSimdWidth], b[kSimdWidth];
        Store(r, code.r);
        Store(g, code.g);
        Store(b, code.b);
        for (uint32_t lane = 0u; lane < rem; ++lane) {
            StoreScalarNode(out + 4u * (off + lane), Vec3f(r[lane], g[lane], b[lane]));
        }
    }
}

LUT_NOINLINE void ApplyTileFallbacks(
    const TileRgb& in_lin, const uint32_t* fb_bits, uint32_t count,
    const DualLutRecipeParams& params, const SdrBakeContext& ctx,
    uint16_t* out_rgba16f) noexcept {
    const uint32_t vec_count = (count + kSimdWidth - 1u) / kSimdWidth;
    uint32_t any_fb = 0u;
    for (uint32_t v = 0u; v < vec_count; ++v) {
        any_fb |= fb_bits[v];
    }
    if (any_fb == 0u) return;

    for (uint32_t v = 0u, off = 0u; v < vec_count; ++v, off += kSimdWidth) {
        const uint32_t rem = count - off;
        const uint32_t valid_mask = (rem >= kSimdWidth)
            ? ((1u << kSimdWidth) - 1u)
            : ((1u << rem) - 1u);
        uint32_t mask = fb_bits[v] & valid_mask;
        while (mask != 0u) {
            const uint32_t bit = mask & (0u - mask);
            uint32_t idx = 0u;
            for (uint32_t t = bit; t > 1u; t >>= 1u) ++idx;
            const uint32_t node_in_tile = off + idx;
            const Vec3f working = ctx.white_balance.Apply(ctx.to_working.Apply(
                Vec3f(in_lin.r[node_in_tile], in_lin.g[node_in_tile], in_lin.b[node_in_tile])));
            const Vec3f exact = EvaluateLmtAndOdtFromSceneLinear(working, ctx.working_gamut, params);
            StoreScalarNode(out_rgba16f + 4u * node_in_tile, exact);
            mask &= (mask - 1u);
        }
    }
}

void BakeSdrTiled(
    bool path_b, const float* curve, const PathBKneeContext& knee,
    const DualLutRecipeParams& params, const SdrBakeContext& ctx,
    uint16_t* main_out) noexcept {
    const Vec3f c_first = ctx.has_base ? Vec3f{
        std::clamp(params.base_lut->grid.front().r, 0.0f, 1.0f),
        std::clamp(params.base_lut->grid.front().g, 0.0f, 1.0f),
        std::clamp(params.base_lut->grid.front().b, 0.0f, 1.0f)} : Vec3f{};
    if ((ctx.has_base && ctx.base_sampling.exact_coordinates) ||
        (ctx.has_look && ctx.look_sampling.exact_coordinates)) {
        uint16_t* dst = main_out;
        for (uint32_t b = 0u; b < kDim; ++b) {
            const float cb = curve[b];
            for (uint32_t g = 0u; g < kDim; ++g) {
                const float cg = curve[g];
                for (uint32_t r = 0u; r < kDim; ++r) {
                    const Vec3f in_pt(curve[r], cg, cb);
                    const Vec3f linear = path_b ? ApplyIdtPathBHighlightKnee(in_pt, knee) : in_pt;
                    const Vec3f working = ctx.white_balance.Apply(ctx.to_working.Apply(linear));
                    StoreScalarNode(dst, EvaluateLmtAndOdtFromSceneLinear(working, ctx.working_gamut, params));
                    dst += 4u;
                }
            }
        }
        return;
    }

    TileRgb in_lin{};
    TileRgb buf_a{};
    TileRgb buf_b{};
    TileRgb buf_c{};
    TileRgb buf_d{};
    uint32_t fb_bits[kTileVecs]{};

    uint32_t r = 0u, g = 0u, b = 0u;
    constexpr uint32_t kTotal = BakedLut33::kTotalNodes;
    const bool srgb = params.odt_mode == OdtOutputMode::kSdrSrgbFilmic;
    for (uint32_t tile_start = 0u; tile_start < kTotal; tile_start += kTile) {
        const uint32_t count = (kTotal - tile_start < kTile) ? (kTotal - tile_start) : kTile;
        const uint32_t vec_count = (count + kSimdWidth - 1u) / kSimdWidth;
        for (uint32_t i = 0u; i < count; ++i) {
            in_lin.r[i] = curve[r];
            in_lin.g[i] = curve[g];
            in_lin.b[i] = curve[b];
            if (++r == kDim) {
                r = 0u;
                if (++g == kDim) {
                    g = 0u;
                    ++b;
                }
            }
        }
        const uint32_t padded = vec_count * kSimdWidth;
        for (uint32_t i = count; i < padded; ++i) {
            in_lin.r[i] = in_lin.r[count - 1u];
            in_lin.g[i] = in_lin.g[count - 1u];
            in_lin.b[i] = in_lin.b[count - 1u];
        }

        if (path_b) {
            ApplyPathBHighlightKneeTile(in_lin, vec_count, knee);
        }
        std::memset(fb_bits, 0, vec_count * sizeof(uint32_t));
        if (!ctx.has_base || !ctx.tech_base || ctx.alpha1 < 1.0f) {
            ApplyMat3Tile(ctx.to_709, in_lin, buf_a, vec_count);
        }

        if (!ctx.has_base) {
            ApplyGentleShoulder709Tile(buf_a, buf_b, vec_count);
            EncodeRec709WithJoinCheckTile(buf_b, buf_b, fb_bits, vec_count);
            DecodeDisplayToOklabTile(buf_b, buf_c, vec_count);
        } else {
            if (!ctx.tech_base || ctx.alpha1 < 1.0f) {
                ApplyGentleShoulder709Tile(buf_a, buf_d, vec_count);
                EncodeRec709WithJoinCheckTile(buf_d, buf_d, fb_bits, vec_count);
            }
            if (ctx.base_sampling.constant) {
                FillConstantTile(ctx.base_constant_lab, buf_c, vec_count);
                if (ctx.alpha1 < 1.0f) {
                    BlendRefToBaseOklabTile(buf_d, buf_c, ctx.alpha1, vec_count);
                }
                if (ctx.direct_look) {
                    FillConstantTile(c_first, buf_b, vec_count);
                }
            } else {
                if (ctx.tech_base) {
                    ApplyMat3Tile(ctx.to_camera, in_lin, buf_b, vec_count);
                    if (ctx.affine_log.is_affine) {
                        EncodeAffineLogTile(buf_b, ctx.affine_log, buf_b, fb_bits, vec_count);
                    } else {
                        EncodeSpecialCameraLogTile(
                            buf_b, params.base_lut->detected_curve_id,
                            params.base_lut->detected_mid_grey_pivot, buf_b, fb_bits, vec_count);
                    }
                }
                SampleLutTetrahedralTile(
                    *params.base_lut, ctx.tech_base ? buf_b : buf_d, buf_b, vec_count);
                DecodeDisplayToOklabTile(buf_b, buf_c, vec_count);
                if (ctx.alpha1 < 1.0f) {
                    BlendRefToBaseOklabTile(buf_d, buf_c, ctx.alpha1, vec_count);
                }
            }
        }

        if (ctx.has_look) {
            if (ctx.look_sampling.constant) {
                FillConstantTile(ctx.look_constant_lab, buf_a, vec_count);
            } else {
                if (!ctx.direct_look) {
                    OklabToLegal709FloatTile(buf_c, buf_a, vec_count);
                    EncodeBt1886Tile(buf_a, buf_b, vec_count);
                }
                SampleLutTetrahedralTile(*params.look_lut, buf_b, buf_d, vec_count);
                DecodeDisplayToOklabTile(buf_d, buf_a, vec_count);
            }
            if (ctx.alpha2 < 1.0f || ctx.t_cct > 0.0f || ctx.skin_beta > 0.0f) {
                ApplyLookBlendDampSkinTile(buf_c, buf_a, ctx.alpha2, ctx.t_cct, ctx.skin_beta, vec_count);
            }
        }

        const TileRgb& lab_prot = ctx.has_look ? buf_a : buf_c;
        uint16_t* const tile_out = main_out + 4u * tile_start;
        ApplyHkDesatTile(lab_prot, buf_b, ctx.hk_k, ctx.t_knee, ctx.eta_desat, vec_count);
        const float dark_limit = srgb ? 7.5e-4f : 3.0e-4f;
        if (ctx.hk_k == 0.0f && ctx.eta_desat == 0.0f) {
            OklabToLegalLinear709Tile<true>(buf_b, buf_c, fb_bits, vec_count, dark_limit);
        } else {
            OklabToLegalLinear709Tile<false>(buf_b, buf_c, fb_bits, vec_count, dark_limit);
        }
        if (srgb) {
            EncodeDisplayStoreTile<true>(buf_c, tile_out, fb_bits, count);
        } else {
            EncodeDisplayStoreTile<false>(buf_c, tile_out, fb_bits, count);
        }
        ApplyTileFallbacks(in_lin, fb_bits, count, params, ctx, tile_out);
    }
}

} // namespace

BakeStatus LutBaker33::Bake(const DualLutRecipeParams& params, BakedLut33& out_main_lut,
                            BakedLut33* out_optional_assist_lut) noexcept {
    const bool pure_vlog = params.odt_mode == OdtOutputMode::kPureVLog10Bit;
    if (out_optional_assist_lut && (!pure_vlog || out_optional_assist_lut == &out_main_lut)) {
        return BakeStatus::kErrUnsupportedAssistLut;
    }
    if (!IsValidLut(params.base_lut) || !IsValidLut(params.look_lut)) {
        return BakeStatus::kErrInvalidLut;
    }
    if (!IsRecipeCombinationSupported(params)) {
        return BakeStatus::kErrUnsupportedCombination;
    }

    const bool path_b = params.idt_mode == IdtBaseplateMode::kArctic8Bit709;
    const ColorSpaceId input_space = path_b ? ColorSpaceId::kLinearRec709 : ColorSpaceId::kLinearBt2020;
    const PathBKneeContext knee = path_b ? PreparePathBKneeContext(params.calib) : PathBKneeContext{};

    alignas(32) float curve[40]{};
    for (uint32_t i = 0u; i < kDim; ++i) {
        const float input = static_cast<float>(i) * kGridStep;
        switch (params.idt_mode) {
            case IdtBaseplateMode::kMaster10BitHlg:
                curve[i] = EvalIdtPathACurve1D(input, params.calib);
                break;
            case IdtBaseplateMode::kMaster10BitAppleLog:
                curve[i] = AppleLogToLinear(input);
                break;
            case IdtBaseplateMode::kArctic8Bit709:
                curve[i] = EvalIdtPathBFlatten1D(input, knee);
                break;
        }
    }
    for (uint32_t i = kDim; i < 40u; ++i) {
        curve[i] = curve[kDim - 1u];
    }

    if (IsFilmicSdrOutput(params.odt_mode)) {
        const SdrBakeContext sdr_ctx = BuildSdrBakeContext(input_space, params);
        BakeSdrTiled(path_b, curve, knee, params, sdr_ctx, out_main_lut.rgba16f);
        return BakeStatus::kOk;
    }

    const IdtTargetGamut gamut = pure_vlog ? IdtTargetGamut::kLinearVGamut : ResolveRecipeIdtTargetGamut(params);
    const ColorSpaceId working_space = (gamut == IdtTargetGamut::kLinearVGamut)
        ? ColorSpaceId::kLinearVGamut : ColorSpaceId::kLinearRec709;
    const BakeMatrices main_mats = PrepareMatrices(input_space, working_space, params);

    uint16_t* main_out = out_main_lut.rgba16f;
    for (uint32_t b = 0u; b < kDim; ++b) {
        const float cb = curve[b];
        for (uint32_t g = 0u; g < kDim; ++g) {
            const float cg = curve[g];
            if (pure_vlog) {
                uint32_t r = 0u;
                for (; r + kSimdWidth <= kDim - 1u; r += kSimdWidth) {
                    const SimdFloat cr = Load(curve + r);
                    const SimdVec3 in_raw{cr, Splat(cg), Splat(cb)};
                    const SimdVec3 linear = path_b ? ApplyPathBHighlightKneeSoA(in_raw, knee) : in_raw;
                    const SimdVec3 vg = ApplyMat3SoA(main_mats.to_output, linear);
                    SimdMask fb = CmpLt(Splat(1.0f), Splat(0.0f));
                    SimdVec3 vlog_out{
                        EncodeAffineLogChannelSoA(vg.r, kVLogAffineParams, fb),
                        EncodeAffineLogChannelSoA(vg.g, kVLogAffineParams, fb),
                        EncodeAffineLogChannelSoA(vg.b, kVLogAffineParams, fb)};
                    const SimdFloat cut = Splat(kVlogXCut);
                    const SimdFloat tol = Splat(1e-4f);
                    fb = MaskOr(
                        CmpLt(Abs(Sub(vg.r, cut)), tol),
                        MaskOr(CmpLt(Abs(Sub(vg.g, cut)), tol), CmpLt(Abs(Sub(vg.b, cut)), tol)));
                    int mask = Movemask(fb);
                    if (mask != 0) {
                        alignas(32) float ir[kSimdWidth], ig[kSimdWidth], ib[kSimdWidth];
                        alignas(32) float vr[kSimdWidth], vg_a[kSimdWidth], vb[kSimdWidth];
                        Store(ir, linear.r); Store(ig, linear.g); Store(ib, linear.b);
                        Store(vr, vlog_out.r); Store(vg_a, vlog_out.g); Store(vb, vlog_out.b);
                        while (mask != 0) {
                            const uint32_t bit = static_cast<uint32_t>(mask & -mask);
                            uint32_t idx = 0u;
                            for (uint32_t t = bit; t > 1u; t >>= 1u) ++idx;
                            const Vec3f wk = main_mats.white_balance.Apply(
                                main_mats.to_working.Apply({ir[idx], ig[idx], ib[idx]}));
                            const Vec3f exact = EvaluateLmtAndOdtFromSceneLinear(wk, gamut, params);
                            vr[idx] = exact.r; vg_a[idx] = exact.g; vb[idx] = exact.b;
                            mask &= (mask - 1);
                        }
                        vlog_out = {Load(vr), Load(vg_a), Load(vb)};
                    }
                    StoreRgba16fBatch(main_out, vlog_out);
                    main_out += 4u * kSimdWidth;
                }
                for (; r < kDim; ++r) {
                    const Vec3f in_pt(curve[r], cg, cb);
                    const Vec3f linear = path_b ? ApplyIdtPathBHighlightKnee(in_pt, knee) : in_pt;
                    const Vec3f wk = main_mats.white_balance.Apply(main_mats.to_working.Apply(linear));
                    StoreScalarNode(main_out, EvaluateLmtAndOdtFromSceneLinear(wk, gamut, params));
                    main_out += 4u;
                }
            } else {
                for (uint32_t r = 0u; r < kDim; ++r) {
                    const Vec3f in_pt(curve[r], cg, cb);
                    const Vec3f linear = path_b ? ApplyIdtPathBHighlightKnee(in_pt, knee) : in_pt;
                    const Vec3f working = main_mats.white_balance.Apply(main_mats.to_working.Apply(linear));
                    StoreScalarNode(main_out, EvaluateLmtAndOdtFromSceneLinear(working, gamut, params));
                    main_out += 4u;
                }
            }
        }
    }

    if (out_optional_assist_lut != nullptr) {
        DualLutRecipeParams assist_params = params;
        assist_params.odt_mode = OdtOutputMode::kSdrRec709Filmic;
        const SdrBakeContext assist_ctx = BuildSdrBakeContext(input_space, assist_params);
        BakeSdrTiled(path_b, curve, knee, assist_params, assist_ctx, out_optional_assist_lut->rgba16f);
    }
    return BakeStatus::kOk;
}

} // namespace lut_engine::color
