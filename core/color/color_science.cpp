#include "color_science.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <limits>

#include "mobius_align.h"
#include "tetrahedral_ref.h"

namespace lut_engine::color {

namespace {

inline constexpr float kPiF = 3.14159265358979323846f;

// CIE CAT16 锥体响应矩阵（D65 标准）
inline constexpr double kMatCat16[9] = {
    0.401288,  0.650173, -0.051461,
   -0.250268,  1.204414,  0.045854,
   -0.002079,  0.048952,  0.953127
};

// Rec.709 与 BT.2020 精确亮度权重（与 cst_transform.cpp kMat*ToXyz 第二行一致）
inline constexpr float kLuma709R = 0.2126390059f;
inline constexpr float kLuma709G = 0.7151686788f;
inline constexpr float kLuma709B = 0.0721923154f;

inline constexpr float kLuma2020R = 0.2627002120f;
inline constexpr float kLuma2020G = 0.6779980715f;
inline constexpr float kLuma2020B = 0.0593017165f;

// H-K 减色法色相峰角：275°（蓝天 ~264° / 紫红 ~328° 高沉稳度，肤色 42° 附近自动收敛 < 1.0）
// 预计算 cos(275°) 与 sin(275°)，彻底消除函数内 static 线程安全锁与运行时三角开销
inline constexpr float kHkPeakCos = 0.0871557427f;  // cos(275 deg)
inline constexpr float kHkPeakSin = -0.9961946981f; // sin(275 deg)

// 夹心肤色椭球常数 (OKLCh 空间, h_skin = 42 deg, sigma_h = 28 deg)
inline constexpr float kSkinUnitCos = 0.7431448255f;  // cos(42 deg)
inline constexpr float kSkinUnitSin = 0.6691306064f;  // sin(42 deg)
inline constexpr float kCosSkin28   = 0.8829475929f;  // cos(28 deg)
inline constexpr float kSigmaHRad   = 28.0f * (kPiF / 180.0f);
inline constexpr float kInvSigmaHRadSq = 1.0f / (kSigmaHRad * kSigmaHRad);

/// Abramowitz & Stegun 4.4.45 无分支高速 arccos，全区间 [-1, 1] 误差 < 6e-5 rad
inline float FastAcos(float x) noexcept {
    const float clamped = (x < -1.0f) ? -1.0f : ((x > 1.0f) ? 1.0f : x);
    const float ax = std::fabs(clamped);
    const float poly = 1.5707288f + ax * (-0.2121144f + ax * (0.0742610f - 0.0187293f * ax));
    const float one_minus_ax = (1.0f - ax > 0.0f) ? (1.0f - ax) : 0.0f;
    const float res = std::sqrt(one_minus_ax) * poly;
    return (clamped < 0.0f) ? (kPiF - res) : res;
}

/// 三阶 sinc(x) = sin(x)/x 泰勒展开（以 x^2 为自变量；|x|<=1.25 rad 函数误差 <1e-4，165° 处约 -0.0121；
/// 在 Sinc-SLERP 中仅作用于 w*theta 与 (1-w)*theta 且经 tau_ang 门控与向量归一化，|Δh|<=130° 全域色相误差 <0.03°）
inline float FastSincFromSq(float x_sq) noexcept {
    return 1.0f - x_sq * ((1.0f / 6.0f) - x_sq * ((1.0f / 120.0f) - x_sq * (1.0f / 5040.0f)));
}

/// 无查表寄存器级 C^1.6 = c_sq * (c_sq)^(-1/5)（0x4c2e9800 魔数 + 2 步三阶 Halley，误差 < 5e-8）
inline float FastPow08FromSq(float c_sq) noexcept {
    uint32_t bits = 0u;
    std::memcpy(&bits, &c_sq, sizeof(uint32_t));
    // 0xCCCCCCCDull >> 34 精确实现无符号 bits / 5
    const uint32_t div5 = static_cast<uint32_t>((static_cast<uint64_t>(bits) * 0xCCCCCCCDull) >> 34u);
    const uint32_t seed_bits = 0x4c2e9800u - div5;
    float r = 0.0f;
    std::memcpy(&r, &seed_bits, sizeof(float));
    for (int iter = 0; iter < 2; ++iter) {
        const float r2 = r * r;
        const float h = 1.0f - c_sq * (r2 * r2 * r);
        r = r * (1.0f + h * (0.2f + 0.12f * h));
    }
    return c_sq * r;
}

/// 对称 Padé [3/3] 逼近 exp(-x)（x ∈ [0, 0.75] 误差 < 6e-7，零 libm 调用）
inline float FastExpNegSmall(float x) noexcept {
    if (x <= 0.0f) {
        return 1.0f;
    }
    if (x <= 0.75f) {
        const float x2 = x * x;
        const float x3 = x2 * x;
        const float num = 120.0f - 60.0f * x + 12.0f * x2 - x3;
        const float den = 120.0f + 60.0f * x + 12.0f * x2 + x3;
        return num / den;
    }
    return std::exp(-x);
}

inline Vec3f SanitizeFiniteVec3(const Vec3f& v) noexcept {
    if (std::isfinite(v.r + v.g + v.b)) {
        return v;
    }
    return Vec3f(
        std::isfinite(v.r) ? v.r : 0.0f,
        std::isfinite(v.g) ? v.g : 0.0f,
        std::isfinite(v.b) ? v.b : 0.0f);
}

inline float SanitizeClamp(float val, float lo, float hi, float fallback) noexcept {
    if (!std::isfinite(val)) {
        return fallback;
    }
    if (val < lo) return lo;
    if (val > hi) return hi;
    return val;
}

inline float Clamp01F(float v) noexcept {
    if (!(v > 0.0f)) {
        return 0.0f;
    }
    return (v < 1.0f) ? v : 1.0f;
}

inline float SmoothstepAscending(float edge0, float edge1, float x) noexcept {
    if (!(edge1 > edge0)) {
        return (x >= edge1) ? 1.0f : 0.0f;
    }
    const float u = Clamp01F((x - edge0) / (edge1 - edge0));
    return u * u * (3.0f - 2.0f * u);
}

inline float SmoothstepDescending(float edge_high, float edge_low, float x) noexcept {
    if (!(edge_high > edge_low)) {
        return (x <= edge_low) ? 1.0f : 0.0f;
    }
    const float u = Clamp01F((edge_high - x) / (edge_high - edge_low));
    return u * u * (3.0f - 2.0f * u);
}

struct DoubleMat3 {
    double m[9];

    DoubleMat3 Multiply(const DoubleMat3& o) const noexcept {
        DoubleMat3 out{};
        for (int r = 0; r < 3; ++r) {
            for (int c = 0; c < 3; ++c) {
                out.m[r * 3 + c] = m[r * 3 + 0] * o.m[0 * 3 + c]
                                 + m[r * 3 + 1] * o.m[1 * 3 + c]
                                 + m[r * 3 + 2] * o.m[2 * 3 + c];
            }
        }
        return out;
    }

    bool Invert(DoubleMat3& out) const noexcept {
        const double a = m[0], b = m[1], c = m[2];
        const double d = m[3], e = m[4], f = m[5];
        const double g = m[6], h = m[7], k = m[8];

        const double A = e * k - f * h;
        const double B = -(d * k - f * g);
        const double C = d * h - e * g;
        const double D = -(b * k - c * h);
        const double E = a * k - c * g;
        const double F = -(a * h - b * g);
        const double G = b * f - c * e;
        const double H = -(a * f - c * d);
        const double K = a * e - b * d;

        const double det = a * A + b * B + c * C;
        if (std::fabs(det) < 1e-12) {
            return false;
        }
        const double inv_det = 1.0 / det;
        out.m[0] = A * inv_det; out.m[1] = D * inv_det; out.m[2] = G * inv_det;
        out.m[3] = B * inv_det; out.m[4] = E * inv_det; out.m[5] = H * inv_det;
        out.m[6] = C * inv_det; out.m[7] = F * inv_det; out.m[8] = K * inv_det;
        return true;
    }
};

inline DoubleMat3 ToDoubleMat3(const Mat3f& src) noexcept {
    DoubleMat3 out{};
    for (int i = 0; i < 9; ++i) {
        out.m[i] = static_cast<double>(src.m[i]);
    }
    return out;
}

inline Vec3f EncodeRec709Vec3(const Vec3f& lin709) noexcept {
    return Vec3f(
        Rec709Oetf(Clamp01F(lin709.r)),
        Rec709Oetf(Clamp01F(lin709.g)),
        Rec709Oetf(Clamp01F(lin709.b)));
}

inline Vec3f DecodeRec709Vec3(const Vec3f& code709) noexcept {
    return Vec3f(
        Rec709InverseOetf(code709.r),
        Rec709InverseOetf(code709.g),
        Rec709InverseOetf(code709.b));
}

inline Vec3f Clamp01Vec3(const Vec3f& v) noexcept {
    return Vec3f(Clamp01F(v.r), Clamp01F(v.g), Clamp01F(v.b));
}

constexpr float k709CodeCut = 4.5f * k709LinearCut;

struct Rec709BakeTables {
    std::array<float, 257> forward{};
    std::array<float, 513> inverse{};
    const float root_cut = std::sqrt(k709LinearCut);

    Rec709BakeTables() noexcept {
        for (size_t i = 0; i < forward.size(); ++i) {
            const float root = root_cut + (1.0f - root_cut) * static_cast<float>(i) / 256.0f;
            forward[i] = Rec709Oetf((std::max)(root * root, k709LinearCut));
        }
        for (size_t i = 0; i < inverse.size(); ++i) {
            const float code = k709CodeCut + (1.0f - k709CodeCut) * static_cast<float>(i) / 512.0f;
            // 第一个节点取非线性分段的右极限，保留标准常数造成的接缝。
            inverse[i] = std::pow((code + k709Beta) / k709Alpha, 1.0f / k709Gamma);
        }
    }
};

const Rec709BakeTables kRec709BakeTables;

template<size_t N>
float Interpolate709(const std::array<float, N>& table, float position) noexcept {
    constexpr size_t last_interval = N - 2;
    const size_t index = (std::min)(static_cast<size_t>(position), last_interval);
    const float fraction = position - static_cast<float>(index);
    return table[index] + fraction * (table[index + 1] - table[index]);
}

template<bool Baked>
Vec3f EncodeSdr709(const Vec3f& lin) noexcept {
    if constexpr (!Baked) {
        return EncodeRec709Vec3(lin);
    } else {
        const auto encode = [](float input) noexcept {
            const float linear = Clamp01F(input);
            if (linear < k709LinearCut) return 4.5f * linear;
            const float root_cut = kRec709BakeTables.root_cut;
            return Interpolate709(kRec709BakeTables.forward,
                (std::sqrt(linear) - root_cut) * (256.0f / (1.0f - root_cut)));
        };
        return {encode(lin.r), encode(lin.g), encode(lin.b)};
    }
}

template<bool Baked>
Vec3f DecodeSdr709(const Vec3f& code) noexcept {
    if constexpr (!Baked) {
        return DecodeRec709Vec3(code);
    } else {
        const auto decode = [](float value) noexcept {
            if (value <= k709CodeCut) return value / 4.5f;
            return Interpolate709(kRec709BakeTables.inverse,
                (value - k709CodeCut) * (512.0f / (1.0f - k709CodeCut)));
        };
        return {decode(code.r), decode(code.g), decode(code.b)};
    }
}

template<class Encode>
Vec3f SampleBakeLut(const ParsedCubeLut& lut, const BakeLutSampling& sampling,
                    Encode encode) noexcept {
    if (sampling.constant) return Clamp01Vec3(lut.grid.front());
    if (!sampling.exact_coordinates) {
        const Vec3f code = Clamp01Vec3(SampleLutTetrahedral(lut, encode(true)));
        const Vec3f radius = sampling.code_radius;
        if (std::abs(code.r - k709CodeCut) > radius.r &&
            std::abs(code.g - k709CodeCut) > radius.g &&
            std::abs(code.b - k709CodeCut) > radius.b) {
            return code;
        }
    }
    return Clamp01Vec3(SampleLutTetrahedral(lut, encode(false)));
}

inline Vec3f GamutCompressConstantHueWithLuma(
    const Vec3f& lin, float wr, float wg, float wb) noexcept {
    const float r = std::isfinite(lin.r) ? lin.r : 0.0f;
    const float g = std::isfinite(lin.g) ? lin.g : 0.0f;
    const float b = std::isfinite(lin.b) ? lin.b : 0.0f;

    // 合法色域内部像素快速通道：零分支算术直通
    if (r >= 0.0f && r <= 1.0f &&
        g >= 0.0f && g <= 1.0f &&
        b >= 0.0f && b <= 1.0f) {
        return Vec3f(r, g, b);
    }

    const float y = wr * r + wg * g + wb * b;
    if (y <= 0.0f) {
        return Vec3f(0.0f, 0.0f, 0.0f);
    }
    if (y >= 1.0f) {
        return Vec3f(1.0f, 1.0f, 1.0f);
    }

    // 沿线性空间等亮度射线朝中性灰轴 (y, y, y) 收缩至 [0, 1]^3 边界
    float t = 1.0f;
    const float channels[3] = {r, g, b};
    for (float c : channels) {
        if (c < 0.0f) {
            const float denom = y - c;
            if (denom > 1e-7f) {
                const float ratio = y / denom;
                if (ratio < t) t = ratio;
            } else {
                t = 0.0f;
            }
        } else if (c > 1.0f) {
            const float denom = c - y;
            if (denom > 1e-7f) {
                const float ratio = (1.0f - y) / denom;
                if (ratio < t) t = ratio;
            } else {
                t = 0.0f;
            }
        }
    }
    if (t < 0.0f) t = 0.0f;

    return Vec3f(
        Clamp01F(y + t * (r - y)),
        Clamp01F(y + t * (g - y)),
        Clamp01F(y + t * (b - y)));
}

} // namespace

Mat3f PrecomputeCat16WbMatrix(
    float wb_ab_offset, float wb_gm_offset, ColorSpaceId working_space) noexcept {
    const float ab = SanitizeClamp(wb_ab_offset, -1.0f, 1.0f, 0.0f);
    const float gm = SanitizeClamp(wb_gm_offset, -1.0f, 1.0f, 0.0f);

    if (ab == 0.0f && gm == 0.0f) {
        return Mat3f{};
    }

    const DoubleMat3 rgb_to_xyz = ToDoubleMat3(
        GetColorSpaceMatrix(working_space, ColorSpaceId::kCieXyzD65));
    const DoubleMat3 cat16{{
        kMatCat16[0], kMatCat16[1], kMatCat16[2],
        kMatCat16[3], kMatCat16[4], kMatCat16[5],
        kMatCat16[6], kMatCat16[7], kMatCat16[8]
    }};

    // M_LMS = M_CAT16 * M_RGB->XYZ
    const DoubleMat3 rgb_to_lms = cat16.Multiply(rgb_to_xyz);
    DoubleMat3 lms_to_rgb{};
    if (!rgb_to_lms.Invert(lms_to_rgb)) {
        return Mat3f{};
    }

    // 由当前矩阵定义的标准 D65 白点 (1, 1, 1) 计算精准 (u'65, v'65)，确保偏移 0 附近无偏置
    const double x65 = rgb_to_xyz.m[0] + rgb_to_xyz.m[1] + rgb_to_xyz.m[2];
    const double y65 = rgb_to_xyz.m[3] + rgb_to_xyz.m[4] + rgb_to_xyz.m[5];
    const double z65 = rgb_to_xyz.m[6] + rgb_to_xyz.m[7] + rgb_to_xyz.m[8];
    const double denom65 = x65 + 15.0 * y65 + 3.0 * z65;
    const double u65 = (4.0 * x65) / denom65;
    const double v65 = (9.0 * y65) / denom65; // CIE 1976 UCS v' = 0.46832

    // 琥珀(+AB)沿普朗克轨迹方向增 u', v'；品红(+GM)垂直普朗克方向减 v' 并微增 u' 保持 R/B 均衡
    const double u_tgt = u65 + 0.035 * static_cast<double>(ab) + 0.018 * static_cast<double>(gm);
    const double v_tgt = v65 + 0.035 * static_cast<double>(ab) - 0.035 * static_cast<double>(gm);

    const double xy_denom = 6.0 * u_tgt - 16.0 * v_tgt + 12.0;
    if (xy_denom <= 1e-6) {
        return Mat3f{};
    }
    const double x_chr = (9.0 * u_tgt) / xy_denom;
    const double y_chr = (4.0 * v_tgt) / xy_denom;
    if (y_chr <= 1e-6) {
        return Mat3f{};
    }

    // 目标白点三刺激值 XYZ_target (固定 Y = 1.0)
    const double x_tgt = x_chr / y_chr;
    const double y_tgt = 1.0;
    const double z_tgt = (1.0 - x_chr - y_chr) / y_chr;

    // 基准与目标锥体响应 (L_cone, M_cone, S_cone)
    const double l_65 = kMatCat16[0] * x65 + kMatCat16[1] * y65 + kMatCat16[2] * z65;
    const double m_65 = kMatCat16[3] * x65 + kMatCat16[4] * y65 + kMatCat16[5] * z65;
    const double s_65 = kMatCat16[6] * x65 + kMatCat16[7] * y65 + kMatCat16[8] * z65;

    const double l_tgt = kMatCat16[0] * x_tgt + kMatCat16[1] * y_tgt + kMatCat16[2] * z_tgt;
    const double m_tgt = kMatCat16[3] * x_tgt + kMatCat16[4] * y_tgt + kMatCat16[5] * z_tgt;
    const double s_tgt = kMatCat16[6] * x_tgt + kMatCat16[7] * y_tgt + kMatCat16[8] * z_tgt;

    if (l_65 <= 1e-6 || m_65 <= 1e-6 || s_65 <= 1e-6 ||
        l_tgt <= 1e-6 || m_tgt <= 1e-6 || s_tgt <= 1e-6) {
        return Mat3f{};
    }

    const double d_l = l_tgt / l_65;
    const double d_m = m_tgt / m_65;
    const double d_s = s_tgt / s_65;

    const DoubleMat3 diag_d{{
        d_l, 0.0, 0.0,
        0.0, d_m, 0.0,
        0.0, 0.0, d_s
    }};

    DoubleMat3 wb = lms_to_rgb.Multiply(diag_d.Multiply(rgb_to_lms));

    // 亮度归一化：保证中性白 (1,1,1) 变换后 XYZ 亮度 Y 严格保持 1.0
    const double wr = wb.m[0] + wb.m[1] + wb.m[2];
    const double wg = wb.m[3] + wb.m[4] + wb.m[5];
    const double wbb = wb.m[6] + wb.m[7] + wb.m[8];
    const double y_out = rgb_to_xyz.m[3] * wr + rgb_to_xyz.m[4] * wg + rgb_to_xyz.m[5] * wbb;
    const double norm_scale = (y_out > 1e-6) ? (1.0 / y_out) : 1.0;

    Mat3f result{};
    for (int i = 0; i < 9; ++i) {
        result.m[i] = static_cast<float>(wb.m[i] * norm_scale);
    }
    return result;
}

Vec3f BlendOklab(const Vec3f& lab_a, const Vec3f& lab_b, float alpha) noexcept {
    const float a = SanitizeClamp(alpha, 0.0f, 1.0f, 1.0f);
    if (a <= 0.0f) {
        return lab_a;
    }
    if (a >= 1.0f) {
        return lab_b;
    }
    return lab_a + a * (lab_b - lab_a);
}

Vec3f GamutCompressConstantHue709(const Vec3f& lin709) noexcept {
    return GamutCompressConstantHueWithLuma(lin709, kLuma709R, kLuma709G, kLuma709B);
}

Vec3f GamutCompressConstantHue2020(const Vec3f& norm2020) noexcept {
    return GamutCompressConstantHueWithLuma(norm2020, kLuma2020R, kLuma2020G, kLuma2020B);
}

Vec3f ApplyGentleHighlightShoulder709(const Vec3f& lin709) noexcept {
    float r = std::isfinite(lin709.r) ? lin709.r : 0.0f;
    float g = std::isfinite(lin709.g) ? lin709.g : 0.0f;
    float b = std::isfinite(lin709.b) ? lin709.b : 0.0f;

    // 负通道先沿恒定亮度/色相拉回非负半空间，防止后续高光缩放异常
    const float min_c = (std::min)(r, (std::min)(g, b));
    if (min_c < 0.0f) {
        const float y = kLuma709R * r + kLuma709G * g + kLuma709B * b;
        if (y <= 0.0f) {
            return Vec3f(0.0f, 0.0f, 0.0f);
        }
        const float denom = y - min_c;
        const float t = (denom > 1e-7f) ? Clamp01F(y / denom) : 0.0f;
        r = y + t * (r - y);
        g = y + t * (g - y);
        b = y + t * (b - y);
        if (r < 0.0f) r = 0.0f;
        if (g < 0.0f) g = 0.0f;
        if (b < 0.0f) b = 0.0f;
    }

    const float peak = (std::max)(r, (std::max)(g, b));
    constexpr float kShoulderStart = 0.75f;
    if (peak <= kShoulderStart) {
        return Vec3f(r, g, b);
    }

    // C1 有理软肩: 在 0.75 处斜率严格为 1.0，在高光极限 [0.75, 8.0] 始终严格单调且 < 1.0
    constexpr float kHeadroom = 1.0f - kShoulderStart; // 0.25f
    const float excess = peak - kShoulderStart;
    const float t_mild = excess / (kHeadroom + excess);
    const float compressed = kShoulderStart + kHeadroom * t_mild;
    const float scale = compressed / peak;
    const float rs = r * scale;
    const float gs = g * scale;
    const float bs = b * scale;

    // 极端高光压缩段轻微向亮度轴收敛（t_mild^2 保证 0.75 接缝 C1 光滑，且不与 Step 7 重叠）
    const float y_s = kLuma709R * rs + kLuma709G * gs + kLuma709B * bs;
    const float desat = 0.16f * (t_mild * t_mild);
    return Vec3f(
        rs + desat * (y_s - rs),
        gs + desat * (y_s - gs),
        bs + desat * (y_s - bs));
}

Vec3f ApplyDualIlluminantWarmDamp(
    const Vec3f& lab_base, const Vec3f& lab_look, float ambient_cct_kelvin) noexcept {
    const Vec3f base_safe = SanitizeFiniteVec3(lab_base);
    const Vec3f look_safe = SanitizeFiniteVec3(lab_look);
    const float cct = SanitizeClamp(ambient_cct_kelvin, 1500.0f, 20000.0f, 5500.0f);
    if (cct >= 4200.0f) {
        return look_safe;
    }

    float da = look_safe.g - base_safe.g;
    float db = look_safe.b - base_safe.b;
    if (da <= 0.0f && db <= 0.0f) {
        return look_safe;
    }

    const float t_cct = SmoothstepDescending(4200.0f, 2700.0f, cct);
    const float l_clamped = Clamp01F(base_safe.r);
    const float shadow_w = 1.0f - l_clamped;
    const float lambda = 1.0f - 0.55f * t_cct * (shadow_w * shadow_w);

    // 仅对正向暖色增量施加阻尼，实现 C0 连续平滑过渡且不干扰冷调区
    if (da > 0.0f) {
        da *= lambda;
    }
    if (db > 0.0f) {
        db *= lambda;
    }

    return Vec3f(look_safe.r, base_safe.g + da, base_safe.b + db);
}

Vec3f ApplySandwichSkinProtection(
    const Vec3f& lab_base, const Vec3f& lab_look, float skin_protect_strength) noexcept {
    const Vec3f base_safe = SanitizeFiniteVec3(lab_base);
    const Vec3f look_safe = SanitizeFiniteVec3(lab_look);
    const float beta = SanitizeClamp(skin_protect_strength, 0.0f, 1.0f, 0.75f);
    if (beta <= 0.0f) {
        return look_safe;
    }

    // 肤色椭球锚点与半轴宽容度 (OKLCh 空间)
    constexpr float kLSkin = 0.68f;
    constexpr float kCSkin = 0.09f;
    constexpr float kInvSigmaL = 1.0f / 0.28f;
    constexpr float kInvSigmaC = 1.0f / 0.075f;

    // 1. 快速剔除：明度、色度超出椭球外包盒直接零成本返回
    const float dl_norm = (base_safe.r - kLSkin) * kInvSigmaL;
    const float dl_sq = dl_norm * dl_norm;
    if (!(dl_sq < 1.0f)) {
        return look_safe;
    }

    const float cb_sq = base_safe.g * base_safe.g + base_safe.b * base_safe.b;
    // C_skin ± sigma_C = [0.015, 0.165]，平方区间 [0.000225, 0.027225]
    if (!(cb_sq > 0.000225f && cb_sq < 0.027225f)) {
        return look_safe;
    }

    const float cb = std::sqrt(cb_sq);
    const float dc_norm = (cb - kCSkin) * kInvSigmaC;
    const float dc_sq = dc_norm * dc_norm;
    if (!(dl_sq + dc_sq < 1.0f)) {
        return look_safe;
    }

    // 2. 免 atan2 点积过滤 + 四阶余弦逆级数精确计算椭球色相距离 (Δh/σ_h)^2
    const float inv_cb = 1.0f / cb;
    const float ub_a = base_safe.g * inv_cb;
    const float ub_b = base_safe.b * inv_cb;
    const float cos_skin = ub_a * kSkinUnitCos + ub_b * kSkinUnitSin;
    if (!(cos_skin > kCosSkin28)) {
        return look_safe;
    }

    const float u_skin = (1.0f - cos_skin > 0.0f) ? (1.0f - cos_skin) : 0.0f;
    const float dh_ellip_sq = u_skin * (2.0f + u_skin * ((1.0f / 3.0f)
        + u_skin * ((4.0f / 45.0f) + (1.0f / 35.0f) * u_skin)));
    const float d_skin_sq = dl_sq + dc_sq + dh_ellip_sq * kInvSigmaHRadSq;
    if (!(d_skin_sq < 1.0f)) {
        return look_safe;
    }

    const float one_minus_d2 = 1.0f - d_skin_sq;
    const float w_skin = beta * (one_minus_d2 * one_minus_d2);

    // 明度 100% 保留创意 LUT 赋予的光影反差
    const float l_prot = look_safe.r;

    // 直角坐标混合基元（在低色度与反相退化区平滑接管，彻底消除 C_look=1e-4 硬切换与 ±π 翻转）
    const float cart_a = look_safe.g + w_skin * (base_safe.g - look_safe.g);
    const float cart_b = look_safe.b + w_skin * (base_safe.b - look_safe.b);

    const float clook_sq = look_safe.g * look_safe.g + look_safe.b * look_safe.b;
    const float clook = std::sqrt(clook_sq);
    const float tau_c = SmoothstepAscending(0.002f, 0.015f, clook);
    if (tau_c <= 0.0f) {
        return Vec3f(l_prot, cart_a, cart_b);
    }

    const float inv_clook = 1.0f / clook;
    const float ul_a = look_safe.g * inv_clook;
    const float ul_b = look_safe.b * inv_clook;

    const float cos_blend = ub_a * ul_a + ub_b * ul_b;
    // 反相退化保护：仅在 |Δh_blend| ∈ [130.5°, 161.8°] 平滑过渡至直角坐标，|Δh|<=130° 全程满血保色度
    const float tau_ang = SmoothstepAscending(-0.95f, -0.65f, cos_blend);
    const float tau = tau_c * tau_ang;
    if (tau <= 0.0f) {
        return Vec3f(l_prot, cart_a, cart_b);
    }

    // 3. 无三角 Algebraic Sinc-SLERP：基于 (lab_look, lab_base) 真实夹角 θ_blend 做三项 sinc 权重修正
    const float theta_blend = FastAcos(cos_blend);
    const float theta_sq = theta_blend * theta_blend;
    const float one_minus_w = 1.0f - w_skin;
    const float w_a = one_minus_w * FastSincFromSq(one_minus_w * one_minus_w * theta_sq);
    const float w_b = w_skin * FastSincFromSq(w_skin * w_skin * theta_sq);

    const float dir_a = w_a * ul_a + w_b * ub_a;
    const float dir_b = w_a * ul_b + w_b * ub_b;
    const float dir_norm_sq = dir_a * dir_a + dir_b * dir_b;
    if (!(dir_norm_sq > 1e-12f)) {
        return Vec3f(l_prot, cart_a, cart_b);
    }

    const float inv_dir = 1.0f / std::sqrt(dir_norm_sq);
    const float c_prot = clook + w_skin * (cb - clook);
    const float slerp_a = c_prot * (dir_a * inv_dir);
    const float slerp_b = c_prot * (dir_b * inv_dir);

    return Vec3f(
        l_prot,
        cart_a + tau * (slerp_a - cart_a),
        cart_b + tau * (slerp_b - cart_b));
}

Vec3f ApplyHkSubtractiveDensity(
    const Vec3f& lab_prot, float hk_density_strength) noexcept {
    const Vec3f prot_safe = SanitizeFiniteVec3(lab_prot);
    const float k_density = SanitizeClamp(hk_density_strength, 0.0f, 2.0f, 0.25f);
    if (k_density <= 0.0f || !(prot_safe.r > 0.0f)) {
        return prot_safe;
    }

    const float a = prot_safe.g;
    const float b = prot_safe.b;
    const float c_sq = a * a + b * b;
    if (c_sq <= 1e-12f) {
        return prot_safe;
    }

    const float c_prot = std::sqrt(c_sq);
    // cos(h - h0) = (a/C)*cos(h0) + (b/C)*sin(h0)，彻底消灭 atan2/cos 开销
    const float inv_c = 1.0f / c_prot;
    const float cos_delta = (a * kHkPeakCos + b * kHkPeakSin) * inv_c;
    const float w_hue = 1.0f + 0.25f * cos_delta;

    const float c_pow_16 = FastPow08FromSq(c_sq);
    const float l_dense = prot_safe.r * FastExpNegSmall(k_density * c_pow_16 * w_hue);
    return Vec3f(l_dense, a, b);
}

template<bool Baked>
Vec3f ApplyOdt(
    const Vec3f& lab_dense, const DualLutRecipeParams& params) noexcept {
    const float l_raw = std::isfinite(lab_dense.r) ? lab_dense.r : 0.0f;
    const float a_raw = std::isfinite(lab_dense.g) ? lab_dense.g : 0.0f;
    const float b_raw = std::isfinite(lab_dense.b) ? lab_dense.b : 0.0f;

    if (params.odt_mode == OdtOutputMode::kHdrRec2020Hlg) {
        // V2.0 HDR 直出: OKLab -> Linear 709 -> Linear BT.2020 -> 除 kappa 归一化 -> 2020 等亮度压缩 -> 正向 HLG OETF
        const Vec3f lin709 = OklabToLinear709(Vec3f(l_raw, a_raw, b_raw));
        const Vec3f lin2020 = TransformGamutRec709ToBt2020(lin709);
        const float kappa = ResolvePathAKappa(params.calib);
        const float inv_kappa = (kappa > 1e-6f) ? (1.0f / kappa) : 1.0f;
        const Vec3f legal2020 = GamutCompressConstantHue2020(
            Vec3f(lin2020.r * inv_kappa, lin2020.g * inv_kappa, lin2020.b * inv_kappa));
        return Vec3f(
            HlgOetf(legal2020.r),
            HlgOetf(legal2020.g),
            HlgOetf(legal2020.b));
    }

    if (params.odt_mode == OdtOutputMode::kPureVLog10Bit) {
        // V2.0 纯净 V-Log 模式在管线级短路 Steps 4~7；若直接调用本函数则回退安全 709 编码输出
        const Vec3f lin709 = GamutCompressConstantHue709(
            OklabToLinear709(Vec3f(Clamp01F(l_raw), a_raw, b_raw)));
        return EncodeRec709Vec3(lin709);
    }

    // V1.0 默认 (kSdrRec709Filmic):
    // 高光软肩 [T_knee, 1.0] 二次 smoothstep 归白脱色:
    // C_final = C_prot * (1 - eta_desat * smoothstep(T_knee, 1.0, L_dense)^2)
    // 注意直接同比例缩放 (a, b) 数学等价于极坐标缩放 C_final，且零三角函数开销、零 C=0 奇点
    const float t_knee = SanitizeClamp(params.highlight_knee_t, 0.50f, 0.99f, 0.82f);
    const float eta_desat = SanitizeClamp(params.highlight_desat_eta, 0.0f, 1.0f, 0.65f);
    const float s_hi = SmoothstepAscending(t_knee, 1.0f, l_raw);
    const float chroma_scale = 1.0f - eta_desat * (s_hi * s_hi);

    const Vec3f lab_final(
        Clamp01F(l_raw),
        a_raw * chroma_scale,
        b_raw * chroma_scale);

    const Vec3f lin709 = OklabToLinear709(lab_final);
    const Vec3f legal_lin709 = GamutCompressConstantHue709(lin709);
    return EncodeSdr709<Baked>(legal_lin709);
}

Vec3f ApplyPluggableOdt(const Vec3f& lab_dense, const DualLutRecipeParams& params) noexcept {
    return ApplyOdt<false>(lab_dense, params);
}

Vec3f ApplyBakedSdrOdt(const Vec3f& lab_dense, const DualLutRecipeParams& params) noexcept {
    return ApplyOdt<true>(lab_dense, params);
}

bool IsRecipeCombinationSupported(const DualLutRecipeParams& params) noexcept {
    if (params.odt_mode == OdtOutputMode::kHdrRec2020Hlg) {
        const bool has_active_base =
            (params.base_lut != nullptr && params.base_lut->dimension >= 2u &&
             SanitizeClamp(params.base_opacity, 0.0f, 1.0f, 1.0f) > 0.0f);
        const bool has_active_look =
            (params.look_lut != nullptr && params.look_lut->dimension >= 2u &&
             SanitizeClamp(params.look_opacity, 0.0f, 1.0f, 1.0f) > 0.0f);
        if (has_active_base || has_active_look) {
            return false;
        }
    }
    return true;
}

template<bool Baked>
static Vec3f EncodeBaseLog(const Vec3f& cam_lin, const ParsedCubeLut& base_lut) noexcept {
    if (base_lut.detected_curve_id != KnownLogCurveId::kUnknownWild) {
        const auto encode = Baked ? EncodeKnownLogCurveForBake : EncodeKnownLogCurve;
        return Vec3f(
            encode(cam_lin.r, base_lut.detected_curve_id),
            encode(cam_lin.g, base_lut.detected_curve_id),
            encode(cam_lin.b, base_lut.detected_curve_id));
    }

    // 未知野生 Log LUT：回退 V-Log 编码 + 一维 Möbius 中灰拐点对齐
    return Vec3f(
        Clamp01F(MapVLogToTargetLogPivot(LinearToVLog(cam_lin.r), base_lut.detected_mid_grey_pivot)),
        Clamp01F(MapVLogToTargetLogPivot(LinearToVLog(cam_lin.g), base_lut.detected_mid_grey_pivot)),
        Clamp01F(MapVLogToTargetLogPivot(LinearToVLog(cam_lin.b), base_lut.detected_mid_grey_pivot)));
}

Vec3f ComputeBaseLogLookupCoordinate(
    const Vec3f& c_wb, ColorSpaceId working_space, const ParsedCubeLut& base_lut,
    CameraGamutId gamut_override) noexcept {
    const CameraGamutId target_gamut = ResolveBaseLutInputGamut(base_lut, gamut_override, nullptr);
    return EncodeBaseLog<false>(GetWorkingToCameraGamutMatrix(working_space, target_gamut).Apply(c_wb), base_lut);
}

BakeLutSampling PrepareBakeLutSampling(const ParsedCubeLut& lut, bool exact_prefix) noexcept {
    // Bound preparation work for source grids larger than the baked grid.
    const size_t n = lut.dimension;
    if (n > BakedLut33::kDim) return {};
    const Vec3f first = lut.grid.front();
    if (std::all_of(lut.grid.begin(), lut.grid.end(), [first](const Vec3f& v) {
        return v.r == first.r && v.g == first.g && v.b == first.b;
    })) return {{}, false, true, DecodeSdr709<false>(Clamp01Vec3(first))};
    if (exact_prefix) return {};
    const size_t stride[] = {1, n, n * n};
    float edge[3][3]{};
    float magnitude[3]{};
    for (size_t b = 0, i = 0; b < n; ++b) {
        for (size_t g = 0; g < n; ++g) {
            for (size_t r = 0; r < n; ++r, ++i) {
                const Vec3f v = lut.grid[i];
                const float value[] = {v.r, v.g, v.b};
                const size_t index[] = {r, g, b};
                for (int c = 0; c < 3; ++c)
                    magnitude[c] = (std::max)(magnitude[c], std::abs(value[c]));
                for (int a = 0; a < 3; ++a) {
                    if (index[a] == 0) continue;
                    const Vec3f diff = v - lut.grid[i - stride[a]];
                    const float change[] = {diff.r, diff.g, diff.b};
                    for (int c = 0; c < 3; ++c)
                        edge[a][c] = (std::max)(edge[a][c], std::abs(change[c]));
                }
            }
        }
    }
    // Match NormalizeChannelFast for both parsed and hand-constructed LUTs.
    const auto scale = [&](float lo, float hi, float inverse) {
        if (lo == 0.f && hi == 1.f) return 1.f;
        if (lut.has_custom_domain) return inverse > 0.f ? inverse : 1.f;
        return hi - lo > 1e-6f ? 1.f / (hi - lo) : 1.f;
    };
    const float inv[] = {
        scale(lut.domain_min.r, lut.domain_max.r, lut.domain_inv_span.r),
        scale(lut.domain_min.g, lut.domain_max.g, lut.domain_inv_span.g),
        scale(lut.domain_min.b, lut.domain_max.b, lut.domain_inv_span.b)};
    float radius[3]{};
    constexpr double eps = std::numeric_limits<float>::epsilon();
    for (int c = 0; c < 3; ++c) {
        double sum = 0.0;
        for (int a = 0; a < 3; ++a) {
            sum += edge[a][c] * (3e-6 * inv[a] + 8.0 * eps);
        }
        if (sum > 0.0)
            radius[c] = static_cast<float>(static_cast<double>(n - 1) * sum + 16 * eps * magnitude[c]);
    }
    const bool steep = (std::max)({radius[0], radius[1], radius[2]}) > 1e-5f;
    return {{radius[0], radius[1], radius[2]}, steep};
}

template<bool Baked>
Vec3f EvaluateLmtAndOdt(const Vec3f& c_wb, IdtTargetGamut working_gamut,
                       const Vec3f& camera_linear, const DualLutRecipeParams& params,
                       const BakeSdrSampling& sampling) noexcept {
    // V2.0 纯净 V-Log 模式：直接短路步骤 4~7，输出步骤 1~3 的纯净 V-Log / V-Gamut 信号
    if (params.odt_mode == OdtOutputMode::kPureVLog10Bit) {
        const Vec3f vgamut = (working_gamut == IdtTargetGamut::kLinearVGamut)
            ? c_wb
            : TransformGamutRec709ToVGamut(c_wb);
        return Vec3f(
            Clamp01F(LinearToVLog(vgamut.r)),
            Clamp01F(LinearToVLog(vgamut.g)),
            Clamp01F(LinearToVLog(vgamut.b)));
    }

    const ColorSpaceId working_space = (working_gamut == IdtTargetGamut::kLinearVGamut)
        ? ColorSpaceId::kLinearVGamut
        : ColorSpaceId::kLinearRec709;

    const Vec3f lin709_raw = (working_gamut == IdtTargetGamut::kLinearVGamut)
        ? TransformGamutVGamutToRec709(c_wb)
        : c_wb;

    const bool is_hdr_odt = !Baked && params.odt_mode == OdtOutputMode::kHdrRec2020Hlg;
    const float alpha1 = SanitizeClamp(params.base_opacity, 0.0f, 1.0f, 1.0f);
    const bool has_valid_base = params.base_lut != nullptr && params.base_lut->dimension >= 2u;
    const bool has_valid_look = (params.look_lut != nullptr && params.look_lut->dimension >= 2u &&
                                 SanitizeClamp(params.look_opacity, 0.0f, 1.0f, 1.0f) > 0.0f);

    // 基准参考仅由 ODT 模式决定：HDR 模式保留完整线性高光余量，SDR 模式施加 0.75+ 轻柔软肩，
    // 彻底与 has_valid_look / base_opacity 解耦（关闭 F01）
    // V2.0 HDR 模式不支持直接混入显示域 [0,1] Rec.709 Base/Look LUT（详见 IsRecipeCombinationSupported 与 DR-008）
    const bool has_effective_base = !is_hdr_odt && has_valid_base && (!Baked || alpha1 > 0.0f);
    const bool has_effective_look = !is_hdr_odt && has_valid_look;
    const bool technical_base = has_effective_base && params.base_lut->detected_role == LutRoleType::kTechnicalBaseLog;
    const Vec3f lin709_ref = is_hdr_odt || (Baked && technical_base && alpha1 == 1.0f)
        ? lin709_raw : ApplyGentleHighlightShoulder709(lin709_raw);

    Vec3f lab_base{};
    Vec3f base_out_709{};
    if (has_effective_base) {
        const ParsedCubeLut& base_lut = *params.base_lut;
        if constexpr (Baked) {
            const auto encode = [&](bool fast) {
                if (technical_base)
                    return fast ? EncodeBaseLog<true>(camera_linear, base_lut)
                                : EncodeBaseLog<false>(camera_linear, base_lut);
                return fast ? EncodeSdr709<true>(lin709_ref) : EncodeSdr709<false>(lin709_ref);
            };
            // A second LUT can magnify even a sub-ULP difference in its input.
            base_out_709 = SampleBakeLut(base_lut, sampling.base, encode);
        } else {
            const Vec3f base_in = technical_base ? ComputeBaseLogLookupCoordinate(
                c_wb, working_space, base_lut, params.base_input_gamut_override)
                : EncodeSdr709<false>(lin709_ref);
            base_out_709 = Clamp01Vec3(SampleLutTetrahedral(base_lut, base_in));
        }
        const Vec3f lin709_lut = Baked && sampling.base.constant ? sampling.base.constant_linear
            : (Baked && !has_effective_look && !sampling.base.exact_coordinates)
            ? DecodeSdr709<true>(base_out_709) : DecodeSdr709<false>(base_out_709);

        if (alpha1 >= 1.0f) {
            lab_base = Linear709ToOklab(lin709_lut);
        } else if (alpha1 <= 0.0f) {
            lab_base = Linear709ToOklab(lin709_ref);
        } else {
            lab_base = BlendOklab(
                Linear709ToOklab(lin709_ref),
                Linear709ToOklab(lin709_lut),
                alpha1);
        }
    } else {
        lab_base = Linear709ToOklab(lin709_ref);
    }

    // 步骤 5：Look LUT + 红枫 CCT 双照度暖偏解耦 + 夹心式自然肤色保护
    Vec3f lab_prot = lab_base;
    if (has_effective_look) {
        const float alpha2 = SanitizeClamp(params.look_opacity, 0.0f, 1.0f, 1.0f);
        const Vec3f look_linear = GamutCompressConstantHue709(OklabToLinear709(lab_base));
        Vec3f look_out_709;
        if constexpr (Baked) {
            look_out_709 = SampleBakeLut(*params.look_lut, sampling.look, [&](bool fast) {
                return fast ? EncodeSdr709<true>(look_linear) : EncodeSdr709<false>(look_linear);
            });
        } else {
            look_out_709 = Clamp01Vec3(SampleLutTetrahedral(*params.look_lut, EncodeSdr709<false>(look_linear)));
        }
        const Vec3f look_linear_out = Baked && sampling.look.constant ? sampling.look.constant_linear
            : Baked && !sampling.look.exact_coordinates ? DecodeSdr709<true>(look_out_709)
                                                       : DecodeSdr709<false>(look_out_709);
        const Vec3f lab_look_raw = Linear709ToOklab(look_linear_out);
        const Vec3f lab_look = BlendOklab(lab_base, lab_look_raw, alpha2);

        const Vec3f lab_damped = ApplyDualIlluminantWarmDamp(
            lab_base, lab_look, params.ambient_cct_kelvin);
        lab_prot = ApplySandwichSkinProtection(
            lab_base, lab_damped, params.skin_protect_strength);
    }

    // 步骤 6：H-K 减色法胶片染料密度
    const Vec3f lab_dense = ApplyHkSubtractiveDensity(lab_prot, params.hk_density_strength);

    // 步骤 7：可插拔 ODT 输出变换
    if constexpr (Baked) {
        return ApplyBakedSdrOdt(lab_dense, params);
    } else {
        return ApplyPluggableOdt(lab_dense, params);
    }
}

Vec3f EvaluateLmtAndOdtFromSceneLinear(
    const Vec3f& c_wb, IdtTargetGamut working_gamut, const DualLutRecipeParams& params) noexcept {
    return EvaluateLmtAndOdt<false>(c_wb, working_gamut, Vec3f{}, params, {});
}

Vec3f EvaluateBakedSdrPoint(const Vec3f& lin709, const Vec3f& camera_linear,
                           const DualLutRecipeParams& params, const BakeSdrSampling& sampling) noexcept {
    return EvaluateLmtAndOdt<true>(lin709, IdtTargetGamut::kLinearRec709, camera_linear, params, sampling);
}

Vec3f EvaluateFullColorPipelinePoint(
    const Vec3f& normalized_input, const DualLutRecipeParams& params) noexcept {
    const IdtTargetGamut working_gamut =
        (params.odt_mode == OdtOutputMode::kPureVLog10Bit)
            ? IdtTargetGamut::kLinearVGamut
            : ResolveRecipeIdtTargetGamut(params);

    const ColorSpaceId working_space = (working_gamut == IdtTargetGamut::kLinearVGamut)
        ? ColorSpaceId::kLinearVGamut
        : ColorSpaceId::kLinearRec709;

    // 步骤 1：纯净场景线性化 IDT (路径 A / 路径 B)
    const Vec3f c_lin = (params.idt_mode == IdtBaseplateMode::kMaster10BitHlg)
        ? ApplyIdtPathA_10BitHlg(normalized_input, params.calib, working_gamut)
        : ApplyIdtPathB_8BitFallback(normalized_input, params.calib, working_gamut);

    // 步骤 2：CIE CAT16 2D 白平衡偏置
    const Mat3f m_wb = PrecomputeCat16WbMatrix(
        params.wb_ab_offset, params.wb_gm_offset, working_space);
    const Vec3f c_wb = m_wb.Apply(c_lin);

    // 步骤 3 ~ 7
    return EvaluateLmtAndOdtFromSceneLinear(c_wb, working_gamut, params);
}

} // namespace lut_engine::color
