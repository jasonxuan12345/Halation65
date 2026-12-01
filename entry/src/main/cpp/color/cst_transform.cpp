#include "cst_transform.h"

#include <cmath>
#include <cstring>

#include "mobius_align.h"

namespace lut_engine::color {

namespace {

inline constexpr Mat3f kMatIdentity{{
    1.0f, 0.0f, 0.0f,
    0.0f, 1.0f, 0.0f,
    0.0f, 0.0f, 1.0f,
}};

/// 零除法、零 libm 内联有符号立方根（IEEE 754 x^(-1/3) 魔数初值 + 2 步 float + 1 步 double 牛顿迭代）
/// 精度与 std::cbrt(double) 在 float32 输出下完全等价（[-0.6, 4]^3 往返 L1 < 1.5e-6），耗时降低 ~10x
inline double FastSignedCbrt(double x) noexcept {
    const double ax = std::fabs(x);
    if (ax < 1e-36) {
        return 0.0;
    }
    const float ax32 = static_cast<float>(ax);
    uint32_t bits = 0u;
    std::memcpy(&bits, &ax32, sizeof(uint32_t));
    const uint32_t r_bits = 0x54a2fadeu - (bits / 3u);
    float r = 0.0f;
    std::memcpy(&r, &r_bits, sizeof(float));

    constexpr float kFourThirdsF = 4.0f / 3.0f;
    constexpr float kOneThirdF = 1.0f / 3.0f;
    r = r * (kFourThirdsF - kOneThirdF * ax32 * (r * r * r));
    r = r * (kFourThirdsF - kOneThirdF * ax32 * (r * r * r));

    double rd = static_cast<double>(r);
    rd = rd * ((4.0 / 3.0) - (1.0 / 3.0) * ax * (rd * rd * rd));
    const double res = ax * rd * rd;
    return (x < 0.0) ? -res : res;
}

// BT.2020 -> Panasonic V-Gamut (D65)
inline constexpr Mat3f kMat2020ToVGamut{{
    0.9298549537f, 0.0123657553f, 0.0577792909f,
    0.0265632000f, 0.8721362441f, 0.1013005559f,
    0.0079599381f, 0.0292031662f, 0.9628368958f,
}};

// BT.2020 -> Rec.709 (D65)
inline constexpr Mat3f kMat2020To709{{
    1.6604910021f, -0.5876411388f, -0.0728498633f,
    -0.1245504745f, 1.1328998971f, -0.0083494226f,
    -0.0181507634f, -0.1005788980f, 1.1187296614f,
}};

// Rec.709 -> Panasonic V-Gamut (D65)
inline constexpr Mat3f kMat709ToVGamut{{
    0.5851961465f, 0.3226416225f, 0.0921622310f,
    0.0785885674f, 0.8196271147f, 0.1017843179f,
    0.0227942379f, 0.1142170237f, 0.8629887384f,
}};

// Panasonic V-Gamut -> Rec.709 (D65, 白皮书官方值)
inline constexpr Mat3f kMatVGamutTo709{{
    1.8065758837f, -0.6956972741f, -0.1108786096f,
    -0.1700903431f, 1.3059552161f, -0.1358648730f,
    -0.0252057840f, -0.1544683294f, 1.1796741134f,
}};

// Panasonic V-Gamut -> BT.2020 (D65)
// 与 kMat2020ToVGamut 严格双精度互逆（逆误差 < 5e-8，行和严格为 1.0f）:
inline constexpr Mat3f kMatVGamutTo2020{{
    1.0763531430f, -0.0131447755f, -0.0632083675f,
    -0.0318618408f,  1.1510526616f, -0.1191908208f,
    -0.0079320161f, -0.0348031434f,  1.0427351595f,
}};

// Rec.709 -> BT.2020 (D65)
inline constexpr Mat3f kMat709To2020{{
    0.6274038959f, 0.3292830384f, 0.0433130657f,
    0.0690972894f, 0.9195403951f, 0.0113623156f,
    0.0163914389f, 0.0880133079f, 0.8955952532f,
}};

// V-Gamut <-> CIE XYZ (D65)
inline constexpr Mat3f kMatVGamutToXyz{{
    0.6796444699f, 0.1522114124f, 0.1186000447f,
    0.2606855501f, 0.7748944633f, -0.0355800134f,
    -0.0093101982f, -0.0046124670f, 1.1029804160f,
}};
inline constexpr Mat3f kMatXyzToVGamut{{
    1.5890117739f, -0.3132044845f, -0.1809648515f,
    -0.5340529104f, 1.3960114334f, 0.1024576710f,
    0.0111794488f, 0.0031941282f, 0.9055353563f,
}};

// Rec.709 <-> CIE XYZ (D65)
inline constexpr Mat3f kMat709ToXyz{{
    0.4123907993f, 0.3575843394f, 0.1804807884f,
    0.2126390059f, 0.7151686788f, 0.0721923154f,
    0.0193308187f, 0.1191947798f, 0.9505321522f,
}};
inline constexpr Mat3f kMatXyzTo709{{
    3.2409699419f, -1.5373831776f, -0.4986107603f,
    -0.9692436363f, 1.8759675015f, 0.0415550574f,
    0.0556300797f, -0.2039769589f, 1.0569715142f,
}};

// BT.2020 <-> CIE XYZ (D65)
inline constexpr Mat3f kMat2020ToXyz{{
    0.6369580483f, 0.1446169036f, 0.1688809752f,
    0.2627002120f, 0.6779980715f, 0.0593017165f,
    0.0000000000f, 0.0280726930f, 1.0609850577f,
}};
inline constexpr Mat3f kMatXyzTo2020{{
    1.7166511880f, -0.3556707838f, -0.2533662814f,
    -0.6666843518f, 1.6164812366f, 0.0157685458f,
    0.0176398574f, -0.0427706133f, 0.9421031212f,
}};

inline float SanitizeParam(float val, float lo, float hi, float fallback) noexcept {
    if (!std::isfinite(val)) {
        return fallback;
    }
    if (val < lo) return lo;
    if (val > hi) return hi;
    return val;
}

} // namespace

const Mat3f& GetColorSpaceMatrix(ColorSpaceId from, ColorSpaceId to) noexcept {
    if (from == to) {
        return kMatIdentity;
    }
    switch (from) {
        case ColorSpaceId::kLinearBt2020:
            switch (to) {
                case ColorSpaceId::kLinearVGamut: return kMat2020ToVGamut;
                case ColorSpaceId::kLinearRec709: return kMat2020To709;
                case ColorSpaceId::kCieXyzD65:    return kMat2020ToXyz;
                default: break;
            }
            break;
        case ColorSpaceId::kLinearVGamut:
            switch (to) {
                case ColorSpaceId::kLinearBt2020: return kMatVGamutTo2020;
                case ColorSpaceId::kLinearRec709: return kMatVGamutTo709;
                case ColorSpaceId::kCieXyzD65:    return kMatVGamutToXyz;
                default: break;
            }
            break;
        case ColorSpaceId::kLinearRec709:
            switch (to) {
                case ColorSpaceId::kLinearBt2020: return kMat709To2020;
                case ColorSpaceId::kLinearVGamut: return kMat709ToVGamut;
                case ColorSpaceId::kCieXyzD65:    return kMat709ToXyz;
                default: break;
            }
            break;
        case ColorSpaceId::kCieXyzD65:
            switch (to) {
                case ColorSpaceId::kLinearBt2020: return kMatXyzTo2020;
                case ColorSpaceId::kLinearVGamut: return kMatXyzToVGamut;
                case ColorSpaceId::kLinearRec709: return kMatXyzTo709;
                default: break;
            }
            break;
    }
    return kMatIdentity;
}

Vec3f TransformGamutBt2020ToVGamut(const Vec3f& c) noexcept {
    return kMat2020ToVGamut.Apply(c);
}

Vec3f TransformGamutBt2020ToRec709(const Vec3f& c) noexcept {
    return kMat2020To709.Apply(c);
}

Vec3f TransformGamutRec709ToVGamut(const Vec3f& c) noexcept {
    return kMat709ToVGamut.Apply(c);
}

Vec3f TransformGamutVGamutToRec709(const Vec3f& c) noexcept {
    return kMatVGamutTo709.Apply(c);
}

Vec3f TransformGamutRec709ToBt2020(const Vec3f& c) noexcept {
    return kMat709To2020.Apply(c);
}

float HlgInverseOetf(float e_prime) noexcept {
    if (!(e_prime > 0.0f)) {
        return 0.0f;
    }
    if (e_prime <= 0.5f) {
        return (e_prime * e_prime) / 3.0f;
    }
    const float e = (std::min)(e_prime, 1.0f);
    return (std::exp((e - kHlgC) / kHlgA) + kHlgB) / 12.0f;
}

float Rec709Oetf(float linear) noexcept {
    if (!(linear > 0.0f)) {
        return 0.0f;
    }
    if (linear < k709LinearCut) {
        return 4.5f * linear;
    }
    return k709Alpha * std::pow(linear, k709Gamma) - k709Beta;
}

float Rec709InverseOetf(float code) noexcept {
    if (!(code > 0.0f)) {
        return 0.0f;
    }
    constexpr float kLinearCodeCut = 4.5f * k709LinearCut; // 0.081
    if (code <= kLinearCodeCut) {
        return code / 4.5f;
    }
    const float base = (code + k709Beta) / k709Alpha;
    return std::pow(base, 1.0f / k709Gamma);
}

float LinearToVLog(float linear) noexcept {
    if (!(linear > kVlogXCut)) {
        return 5.6f * (linear > 0.0f ? linear : 0.0f) + 0.125f;
    }
    return kVlogD + kVlogC * std::log10(linear + kVlogB);
}

float VLogToLinear(float vlog) noexcept {
    if (vlog < kVlogYCut) {
        const float val = (vlog - 0.125f) / 5.6f;
        return val > 0.0f ? val : 0.0f;
    }
    const float exponent = (vlog - kVlogD) / kVlogC;
    const float lin = std::pow(10.0f, exponent) - kVlogB;
    return lin > 0.0f ? lin : 0.0f;
}

float ResolvePathAKappa(const ColorCalibrationConfig& calib) noexcept {
    if (std::isfinite(calib.kappa_override) && calib.kappa_override > 0.05f) {
        return calib.kappa_override < 20.0f ? calib.kappa_override : 20.0f;
    }
    const float w_sig = SanitizeParam(calib.hlg_diffuse_white_signal, 0.50f, 1.0f, 0.75f);
    const float e_white = HlgInverseOetf(w_sig);
    return (e_white > 1e-6f) ? (1.0f / e_white) : 3.7741181f;
}

float EvalIdtPathACurve1D(float e_prime, const ColorCalibrationConfig& calib) noexcept {
    const float e = HlgInverseOetf(e_prime);
    if (e <= 0.0f) {
        return 0.0f;
    }
    const float kappa = ResolvePathAKappa(calib);
    const float gamma = SanitizeParam(calib.gamma_calib, 0.80f, 1.25f, 1.0f);
    const float linear_scaled = kappa * e;
    if (gamma == 1.0f) {
        return linear_scaled;
    }
    return static_cast<float>(0.18 * std::pow(static_cast<double>(linear_scaled) / 0.18,
                                              static_cast<double>(gamma)));
}

Vec3f ApplyIdtPathA_10BitHlg(
    const Vec3f& e_prime, const ColorCalibrationConfig& calib, IdtTargetGamut target) noexcept {
    const Vec3f lin_bt2020(
        EvalIdtPathACurve1D(e_prime.r, calib),
        EvalIdtPathACurve1D(e_prime.g, calib),
        EvalIdtPathACurve1D(e_prime.b, calib));

    if (target == IdtTargetGamut::kLinearVGamut) {
        return TransformGamutBt2020ToVGamut(lin_bt2020);
    }
    return TransformGamutBt2020ToRec709(lin_bt2020);
}

PathBKneeContext PreparePathBKneeContext(const ColorCalibrationConfig& calib) noexcept {
    PathBKneeContext ctx{};
    constexpr double kSceneMidGrey = 0.18;
    ctx.beta_s = SanitizeParam(calib.inv_s_contrast, 0.0f, 0.40f, 0.22f);
    ctx.flatten_exp = 1.0f - ctx.beta_s;

    const float mid_sig = SanitizeParam(calib.path_b_mid_grey_signal, 0.20f, 0.70f, 0.40900773f);
    const double m_disp = std::pow(static_cast<double>(mid_sig), 2.4);
    ctx.m_disp_inv = static_cast<float>(1.0 / m_disp);

    const double y_max = kSceneMidGrey * std::pow(1.0 / m_disp, static_cast<double>(ctx.flatten_exp));
    ctx.y_max_flat = static_cast<float>(y_max);

    const float tk = SanitizeParam(calib.soft_knee_tk, 0.40f, 0.96f, 0.78f);
    const double tk_ratio = (static_cast<double>(tk) - kSceneMidGrey) / (1.0 - kSceneMidGrey);
    const double tk_eff = kSceneMidGrey + (y_max - kSceneMidGrey) * tk_ratio;
    ctx.tk_eff = static_cast<float>(tk_eff);

    const float req_max = SanitizeParam(calib.soft_knee_max_lin, 1.0f, 8.0f, 2.0f);
    const double eff_max = static_cast<double>(req_max) > y_max ? static_cast<double>(req_max) : y_max;
    ctx.max_lin = static_cast<float>(eff_max);

    if (y_max > tk_eff + 1e-6 && eff_max > tk_eff + 1e-6) {
        ctx.inv_log_span = static_cast<float>(1.0 / std::log(y_max / tk_eff));
        ctx.log_ext_ratio = static_cast<float>(std::log(eff_max / tk_eff));
        ctx.inv_luma_span = static_cast<float>(1.0 / (y_max - tk_eff));
        ctx.knee_active = true;

        // 预计算 257 节点一维软膝查找表（常驻 L1 Cache）
        for (uint32_t i = 0u; i <= PathBKneeContext::kKneeLutSize; ++i) {
            const double u = static_cast<double>(i) / static_cast<double>(PathBKneeContext::kKneeLutSize);
            const double luma_i = tk_eff + (y_max - tk_eff) * u;
            double v = std::log(luma_i / tk_eff) * static_cast<double>(ctx.inv_log_span);
            if (v > 1.0) v = 1.0;
            if (v < 0.0) v = 0.0;
            const double w_val = (v * v * v) * (10.0 - 15.0 * v + 6.0 * v * v);
            const double log_curve = tk_eff * std::exp(v * static_cast<double>(ctx.log_ext_ratio));
            const double scene_luma = (1.0 - w_val) * luma_i + w_val * log_curve;

            ctx.knee_scene_lut[i] = static_cast<float>(scene_luma);
            ctx.knee_w_lut[i] = static_cast<float>(w_val);
        }
    } else {
        ctx.knee_active = false;
        ctx.inv_luma_span = 0.0f;
    }
    return ctx;
}

float EvalIdtPathBFlatten1D(float c_709_norm, const PathBKneeContext& ctx) noexcept {
    if (!(c_709_norm > 0.0f)) {
        return 0.0f;
    }
    const float c = c_709_norm < 1.0f ? c_709_norm : 1.0f;
    const double disp = std::pow(static_cast<double>(c), 2.4);
    return static_cast<float>(
        0.18 * std::pow(disp * static_cast<double>(ctx.m_disp_inv),
                        static_cast<double>(ctx.flatten_exp)));
}

Vec3f ApplyIdtPathBHighlightKnee(const Vec3f& flat, const PathBKneeContext& ctx) noexcept {
    const float r = (flat.r > 0.0f) ? flat.r : 0.0f;
    const float g = (flat.g > 0.0f) ? flat.g : 0.0f;
    const float b = (flat.b > 0.0f) ? flat.b : 0.0f;
    const Vec3f clean_flat(r, g, b);

    if (!ctx.knee_active) {
        return clean_flat;
    }
    const float luma = 0.2126f * r + 0.7152f * g + 0.0722f * b;
    const float tk = ctx.tk_eff;
    if (luma <= tk) {
        return clean_flat;
    }

    float scene_luma = luma;
    float w = 1.0f;
    if (luma >= ctx.y_max_flat) {
        scene_luma = ctx.max_lin;
        w = 1.0f;
    } else {
        const float u = (luma - tk) * ctx.inv_luma_span;
        const float pos = u * static_cast<float>(PathBKneeContext::kKneeLutSize);
        const uint32_t idx = static_cast<uint32_t>(pos);
        const uint32_t idx_safe = (idx < PathBKneeContext::kKneeLutSize) ? idx : (PathBKneeContext::kKneeLutSize - 1u);
        const float frac = pos - static_cast<float>(idx_safe);
        scene_luma = ctx.knee_scene_lut[idx_safe] + frac * (ctx.knee_scene_lut[idx_safe + 1u] - ctx.knee_scene_lut[idx_safe]);
        w = ctx.knee_w_lut[idx_safe] + frac * (ctx.knee_w_lut[idx_safe + 1u] - ctx.knee_w_lut[idx_safe]);
    }

    const float dr = r - luma;
    const float dg = g - luma;
    const float db = b - luma;
    const float chroma = std::sqrt(dr * dr + dg * dg + db * db);
    const float safe_luma = (luma > 1e-6f) ? luma : 1e-6f;
    const float rel_sat = chroma / safe_luma;
    const float target_neutral_w = 1.0f / (1.0f + 2.0f * rel_sat);
    const float eff_neutral_w = 1.0f - w * (1.0f - target_neutral_w * (1.0f - 0.35f * w));

    const float hue_gain = scene_luma / safe_luma;
    const float scale = hue_gain * eff_neutral_w;
    return Vec3f(
        scene_luma + dr * scale,
        scene_luma + dg * scale,
        scene_luma + db * scale);
}

Vec3f ApplyIdtPathB_8BitFallback(
    const Vec3f& c_709_norm, const ColorCalibrationConfig& calib, IdtTargetGamut target) noexcept {
    const PathBKneeContext ctx = PreparePathBKneeContext(calib);
    const Vec3f flat_rgb(
        EvalIdtPathBFlatten1D(c_709_norm.r, ctx),
        EvalIdtPathBFlatten1D(c_709_norm.g, ctx),
        EvalIdtPathBFlatten1D(c_709_norm.b, ctx));

    const Vec3f lin_709 = ApplyIdtPathBHighlightKnee(flat_rgb, ctx);
    if (target == IdtTargetGamut::kLinearVGamut) {
        return TransformGamutRec709ToVGamut(lin_709);
    }
    return lin_709;
}

float EncodeKnownLogCurve(float scene_linear, KnownLogCurveId curve_id) noexcept {
    const double x = (std::isfinite(scene_linear) && scene_linear > 0.0f)
        ? static_cast<double>(scene_linear) : 0.0;

    switch (curve_id) {
        case KnownLogCurveId::kPanasonicVLog:
            return LinearToVLog(static_cast<float>(x));
        case KnownLogCurveId::kSonySLog3:
            if (x >= 0.01125) {
                return static_cast<float>((420.0 + std::log10((x + 0.01) / 0.19) * 261.5) / 1023.0);
            }
            return static_cast<float>((x * (171.2102946929 - 95.0) / 0.01125 + 95.0) / 1023.0);
        case KnownLogCurveId::kSonySLog2: {
            const double ire = 0.432699 * std::log10(x * 155.0 / (0.9 * 219.0) + 0.037584) + 0.646596;
            return static_cast<float>((64.0 + 876.0 * ire) / 1023.0);
        }
        case KnownLogCurveId::kFujiFLog2:
            if (x >= 0.000889) {
                return static_cast<float>(0.245281 * std::log10(5.555556 * x + 0.064829) + 0.384316);
            }
            return static_cast<float>(8.799461 * x + 0.092864);
        case KnownLogCurveId::kFujiFLog:
            if (x >= 0.00089) {
                return static_cast<float>(0.344676 * std::log10(0.555556 * x + 0.009468) + 0.790453);
            }
            return static_cast<float>(8.735631 * x + 0.092864);
        case KnownLogCurveId::kArriLogC4: {
            constexpr double kA = (262144.0 - 16.0) / 117.45; // 2231.8263090677
            constexpr double kB = (1023.0 - 95.0) / 1023.0;
            constexpr double kC = 95.0 / 1023.0;
            return static_cast<float>(((std::log2(kA * x + 64.0) - 6.0) / 14.0) * kB + kC);
        }
        case KnownLogCurveId::kArriLogC3:
            if (x > 0.010591) {
                return static_cast<float>(0.247190 * std::log10(5.555556 * x + 0.052272) + 0.385537);
            }
            return static_cast<float>(5.367655 * x + 0.092809);
        case KnownLogCurveId::kAppleLog:
            if (x >= 0.01) {
                return static_cast<float>(0.08550479 * std::log2(x + 0.00964052) + 0.69336945);
            }
            return static_cast<float>(47.28711236 * (x + 0.05641088) * (x + 0.05641088));
        case KnownLogCurveId::kDjiDLog:
            if (x > 0.0078) {
                return static_cast<float>(0.256663 * std::log10(0.9892 * x + 0.0108) + 0.584555);
            }
            return static_cast<float>(6.025 * x + 0.0929);
        case KnownLogCurveId::kNikonNLog:
            if (x < 0.328) {
                return static_cast<float>((650.0 * std::cbrt(x + 0.0075)) / 1023.0);
            }
            return static_cast<float>((150.0 * std::log(x) + 619.0) / 1023.0);
        case KnownLogCurveId::kUnknownWild:
        default:
            return LinearToVLog(static_cast<float>(x));
    }
}

float BridgeVLogToTargetLog(
    float x_vlog, KnownLogCurveId curve_id, float fallback_pivot) noexcept {
    if (curve_id != KnownLogCurveId::kUnknownWild) {
        if (curve_id == KnownLogCurveId::kPanasonicVLog) {
            return (std::isfinite(x_vlog) && x_vlog > 0.0f) ? (x_vlog < 1.0f ? x_vlog : 1.0f) : 0.0f;
        }
        const float lin = VLogToLinear(x_vlog);
        const float out = EncodeKnownLogCurve(lin, curve_id);
        return out < 0.0f ? 0.0f : (out > 1.0f ? 1.0f : out);
    }
    return MapVLogToTargetLogPivot(x_vlog, fallback_pivot);
}

Vec3f Linear709ToOklab(const Vec3f& lin709) noexcept {
    const double r = std::isfinite(lin709.r) ? static_cast<double>(lin709.r) : 0.0;
    const double g = std::isfinite(lin709.g) ? static_cast<double>(lin709.g) : 0.0;
    const double b = std::isfinite(lin709.b) ? static_cast<double>(lin709.b) : 0.0;

    const double l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
    const double m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
    const double s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;

    const double lp = FastSignedCbrt(l);
    const double mp = FastSignedCbrt(m);
    const double sp = FastSignedCbrt(s);

    return Vec3f(
        static_cast<float>(0.2104542553 * lp + 0.7936177850 * mp - 0.0040720468 * sp),
        static_cast<float>(1.9779984951 * lp - 2.4285922050 * mp + 0.4505937099 * sp),
        static_cast<float>(0.0259040371 * lp + 0.7827717662 * mp - 0.8086757660 * sp));
}

Vec3f OklabToLinear709(const Vec3f& lab) noexcept {
    const double l_val = std::isfinite(lab.r) ? static_cast<double>(lab.r) : 0.0;
    const double a_val = std::isfinite(lab.g) ? static_cast<double>(lab.g) : 0.0;
    const double b_val = std::isfinite(lab.b) ? static_cast<double>(lab.b) : 0.0;

    const double lp = l_val + 0.39633779217376786 * a_val + 0.21580375806075880 * b_val;
    const double mp = l_val - 0.10556134232365635 * a_val - 0.06385417477170591 * b_val;
    const double sp = l_val - 0.08948418209496575 * a_val - 1.29148553786409170 * b_val;

    const double l = lp * lp * lp;
    const double m = mp * mp * mp;
    const double s = sp * sp * sp;

    return Vec3f(
        static_cast<float>( 4.0767416613479940 * l - 3.3077115904081930 * m + 0.2309699287294280 * s),
        static_cast<float>(-1.2684380040921763 * l + 2.6097574006633715 * m - 0.3413193963102197 * s),
        static_cast<float>(-0.0041960865418372 * l - 0.7034186144594493 * m + 1.7076147009309444 * s));
}

} // namespace lut_engine::color
