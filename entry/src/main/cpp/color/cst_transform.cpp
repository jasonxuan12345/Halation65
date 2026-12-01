#include "cst_transform.h"

namespace lut_engine::color {

namespace {

/// 3x3 矩阵左乘（行主序：out.r = m[0]*c.r + m[1]*c.g + m[2]*c.b，依此类推）
inline Vec3f ApplyMatrix3(const float m[9], const Vec3f& c) noexcept {
    return Vec3f(
        m[0] * c.r + m[1] * c.g + m[2] * c.b,
        m[3] * c.r + m[4] * c.g + m[5] * c.b,
        m[6] * c.r + m[7] * c.g + m[8] * c.b);
}

/// 恒等保护：gamma 微调在 |gamma - 1| 内直接跳过 powf（M0 默认路径零开销）
inline bool GammaNeedsPow(float gamma) noexcept {
    return !(gamma > 0.9995f && gamma < 1.0005f);
}

// 标准 D65 线性色域转换矩阵（指导书 Step 3 §3 规格冻结值）
constexpr float kMat2020ToVGamut[9] = {
    0.895154f, 0.088660f, 0.016186f,
    0.040888f, 0.916368f, 0.042744f,
    -0.015298f, 0.040262f, 0.975036f,
};
constexpr float kMat2020To709[9] = {
    1.660491f, -0.587641f, -0.072850f,
    -0.124550f, 1.132900f, -0.008349f,
    -0.018151f, -0.100579f, 1.118730f,
};
constexpr float kMat709ToVGamut[9] = {
    0.560136f, 0.351185f, 0.088679f,
    0.070428f, 0.858447f, 0.071125f,
    0.008318f, 0.098862f, 0.892820f,
};

// Ottosson OKLab：Linear 709 -> LMS 矩阵与 LMS' -> Lab 矩阵
constexpr float kOkM1[9] = {
    0.4122214708f, 0.5363325363f, 0.0514459929f,
    0.2119034982f, 0.6806995451f, 0.1073969566f,
    0.0883024619f, 0.2817188376f, 0.6299787005f,
};
constexpr float kOkM2[9] = {
    0.2104542553f, 0.7936177850f, -0.0040720468f,
    1.9779984951f, -2.4285922050f, 0.4505937099f,
    0.0259040371f, 0.7827717662f, -0.8086757660f,
};
// 解析逆矩阵（Ottosson 官方发布值）
constexpr float kOkM2Inv[9] = {
    1.0f, 0.3963377774f, 0.2158037573f,
    1.0f, -0.1055613458f, -0.0638541728f,
    1.0f, -0.0894841775f, -1.2914855480f,
};
constexpr float kOkM1Inv[9] = {
    4.0767416621f, -3.3077115913f, 0.2309699292f,
    -1.2684380046f, 2.6097574011f, -0.3413193965f,
    -0.0041960863f, -0.7034186147f, 1.7076147010f,
};

/**
 * @brief C2 连续有理软膝核 k(u)，u ∈ [0,1]
 *
 * 约束：k(0)=0、k(1)=1、k'(0)=s0（与膝下恒等段一阶导连续）、k''(0)=0（二阶连续）。
 * 形式 k(u) = s0*(u^2 + u) / (1 + u + 2(s0-1)u^2)，分母在 [0,1] 恒正（可证判别式 < 0）。
 */
class RationalKneeCore {
public:
    explicit RationalKneeCore(float s0) noexcept : s0_(s0 > 1e-4f ? s0 : 1e-4f) {}

    float operator()(float u) const noexcept {
        if (u <= 0.0f) {
            return 0.0f;
        }
        if (u > 1.0f) {
            u = 1.0f;
        }
        const float numerator = s0_ * (u * u + u);
        const float denominator = 1.0f + u + 2.0f * (s0_ - 1.0f) * u * u;
        return numerator / denominator;
    }

private:
    float s0_;
};

} // namespace

// ---------------------------------------------------------------------------
// BT.2100 HLG 逆 OETF
// ---------------------------------------------------------------------------

float HlgInverseOetf(float e_prime) noexcept {
    // 信号域防御：负值与 NaN 归 0，>1 钳制为 1（HLG 定义域）
    if (!(e_prime > 0.0f)) {
        return 0.0f;
    }
    if (e_prime > 1.0f) {
        e_prime = 1.0f;
    }
    if (e_prime <= 0.5f) {
        return (e_prime * e_prime) / 3.0f;
    }
    return (std::exp((e_prime - kHlgC) / kHlgA) + kHlgB) / 12.0f;
}

// ---------------------------------------------------------------------------
// Rec.709 OETF / 逆 OETF
// ---------------------------------------------------------------------------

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
    if (code > 1.0f) {
        code = 1.0f;
    }
    if (code < 4.5f * k709LinearCut) {
        return code / 4.5f;
    }
    return std::pow((code + k709Beta) / k709Alpha, 1.0f / k709Gamma);
}

// ---------------------------------------------------------------------------
// Panasonic V-Log 官方正逆
// ---------------------------------------------------------------------------

float LinearToVLog(float linear) noexcept {
    if (!(linear > 0.0f)) {
        // V-Log 黑位定义：x = 0 -> 0.125
        return 5.6f * 0.0f + 0.125f;
    }
    if (linear < kVlogXCut) {
        return 5.6f * linear + 0.125f;
    }
    return kVlogC * std::log10(linear + kVlogB) + kVlogD;
}

float VLogToLinear(float vlog) noexcept {
    if (!(vlog > 0.125f)) {
        return 0.0f;
    }
    if (vlog < kVlogYCut) {
        return (vlog - 0.125f) / 5.6f;
    }
    return std::pow(10.0f, (vlog - kVlogD) / kVlogC) - kVlogB;
}

// ---------------------------------------------------------------------------
// 色域矩阵
// ---------------------------------------------------------------------------

Vec3f TransformGamutBt2020ToVGamut(const Vec3f& c) noexcept {
    return ApplyMatrix3(kMat2020ToVGamut, c);
}

Vec3f TransformGamutBt2020ToRec709(const Vec3f& c) noexcept {
    return ApplyMatrix3(kMat2020To709, c);
}

Vec3f TransformGamutRec709ToVGamut(const Vec3f& c) noexcept {
    return ApplyMatrix3(kMat709ToVGamut, c);
}

// ---------------------------------------------------------------------------
// IDT 路径 A
// ---------------------------------------------------------------------------

Vec3f ApplyIdtPathA_10BitHlg(
    const Vec3f& e_prime, const ColorCalibrationConfig& calib, IdtTargetGamut target) noexcept {
    Vec3f scene;
    const bool calib_pow = GammaNeedsPow(calib.gamma_calib);
    scene.r = HlgInverseOetf(e_prime.r);
    scene.g = HlgInverseOetf(e_prime.g);
    scene.b = HlgInverseOetf(e_prime.b);

    // M0 可选极轻量原厂反差微调（默认 gamma_calib = 1.0 时跳过 powf）
    if (calib_pow) {
        scene.r = std::pow(scene.r, calib.gamma_calib);
        scene.g = std::pow(scene.g, calib.gamma_calib);
        scene.b = std::pow(scene.b, calib.gamma_calib);
    }

    // 线性曝光基准缩放：E'(0.5)=1/12 -> kappa*E = 0.18 场景中灰
    const float kappa = calib.kappa_scale;
    scene = Vec3f(scene.r * kappa, scene.g * kappa, scene.b * kappa);

    if (target == IdtTargetGamut::kLinearVGamut) {
        return TransformGamutBt2020ToVGamut(scene);
    }
    return TransformGamutBt2020ToRec709(scene);
}

// ---------------------------------------------------------------------------
// IDT 路径 B
// ---------------------------------------------------------------------------

Vec3f ApplyIdtPathB_8BitFallback(
    const Vec3f& c_709_norm, const ColorCalibrationConfig& calib, IdtTargetGamut target) noexcept {
    const auto clamp01 = [](float v) noexcept -> float {
        if (!(v > 0.0f)) {
            return 0.0f;
        }
        return v < 1.0f ? v : 1.0f;
    };
    const float m = 0.18f; // 中灰不动点（规格冻结）
    const float beta_s = calib.inv_s_contrast < 0.0f ? 0.0f
        : (calib.inv_s_contrast > 0.4f ? 0.4f : calib.inv_s_contrast);

    // 1. BT.1886 幂解码
    Vec3f disp(
        std::pow(clamp01(c_709_norm.r), 2.4f),
        std::pow(clamp01(c_709_norm.g), 2.4f),
        std::pow(clamp01(c_709_norm.b), 2.4f));

    // 2. 参数化反 S 中和（m 为解析不动点：c_flat = m*(c/m)^(1-beta_s)）
    const float flatten_exp = 1.0f - beta_s;
    const float m_inv = 1.0f / m;
    const auto flatten = [m, flatten_exp, m_inv](float v) noexcept -> float {
        return m * std::pow(v * m_inv, flatten_exp);
    };
    Vec3f flat(
        flatten(disp.r), flatten(disp.g), flatten(disp.b));

    // 压平后白位（DR-003）：Y_max = m^beta_s
    const float y_max_flat = m * std::pow(m_inv, flatten_exp);

    // 3. 高光软膝：T_k 相对位置重归一到压平后域 [m, y_max_flat]（DR-003）
    const float luma = 0.2126f * flat.r + 0.7152f * flat.g + 0.0722f * flat.b;
    const float tk_ratio =
        (calib.soft_knee_tk - m) / (1.0f - m);
    const float tk_eff = m + (y_max_flat - m) * tk_ratio;

    Vec3f out = flat;
    if (luma > tk_eff && y_max_flat > tk_eff + 1e-6f) {
        const float max_lin = calib.soft_knee_max_lin > 1.0f ? calib.soft_knee_max_lin : 4.0f;

        // 中性度权重：按饱和度偏离度（相对饱和度）衰减，防止单通道削顶伪色被拉伸放大
        const float dr = flat.r - luma;
        const float dg = flat.g - luma;
        const float db = flat.b - luma;
        const float chroma = std::sqrt(dr * dr + dg * dg + db * db);
        const float rel_sat = chroma / (luma > 1e-4f ? luma : 1e-4f);
        const float neutral_w = 1.0f / (1.0f + 2.0f * rel_sat);

        // C2 有理软膝亮度延展 [tk_eff, y_max_flat] -> [tk_eff, max_lin]
        const float u = (luma - tk_eff) / (y_max_flat - tk_eff);
        const float s0 = (y_max_flat - tk_eff) / (max_lin - tk_eff);
        const RationalKneeCore knee_core(s0);
        const float scene_luma = tk_eff + (max_lin - tk_eff) * knee_core(u);

        // 亮度精确锚定软膝场景值；色度向量按色调保持增益放大后
        // 以中性度权重收敛向亮度轴（色度向量的 709 亮度加权和恒为 0，不侵蚀亮度）
        const float hue_gain = scene_luma / (luma > 1e-4f ? luma : 1e-4f);
        const float chroma_scale = hue_gain * neutral_w;
        out = Vec3f(
            scene_luma + dr * chroma_scale,
            scene_luma + dg * chroma_scale,
            scene_luma + db * chroma_scale);
    }

    if (target == IdtTargetGamut::kLinearVGamut) {
        return TransformGamutRec709ToVGamut(out);
    }
    return out;
}

// ---------------------------------------------------------------------------
// OKLab
// ---------------------------------------------------------------------------

Vec3f Linear709ToOklab(const Vec3f& lin709) noexcept {
    const Vec3f lms = ApplyMatrix3(kOkM1, lin709);
    // 规格要求：越界负值钳 0（防立方根异常；std::cbrt 本身可处理负数，
    // 此处钳制同时保证 LMS 语义非负）
    const float l = lms.r > 0.0f ? lms.r : 0.0f;
    const float mm = lms.g > 0.0f ? lms.g : 0.0f;
    const float s = lms.b > 0.0f ? lms.b : 0.0f;
    const Vec3f lms_prime(std::cbrt(l), std::cbrt(mm), std::cbrt(s));
    return ApplyMatrix3(kOkM2, lms_prime);
}

Vec3f OklabToLinear709(const Vec3f& lab) noexcept {
    const Vec3f lms_prime = ApplyMatrix3(kOkM2Inv, lab);
    const Vec3f lms(
        lms_prime.r * lms_prime.r * lms_prime.r,
        lms_prime.g * lms_prime.g * lms_prime.g,
        lms_prime.b * lms_prime.b * lms_prime.b);
    return ApplyMatrix3(kOkM1Inv, lms);
}

} // namespace lut_engine::color
