#ifndef REALTIME_LUT_CAMERA_COLOR_CST_TRANSFORM_H_
#define REALTIME_LUT_CAMERA_COLOR_CST_TRANSFORM_H_

#include <cmath>

#include "lut_types.h"

namespace lut_engine::color {

// ===========================================================================
// ITU-R BT.2100 HLG 常数（分段逆 OETF）
// ===========================================================================
inline constexpr float kHlgA = 0.17883277f;
inline constexpr float kHlgB = 0.28466892f;  // 1 - 4a
inline constexpr float kHlgC = 0.55991073f;  // 0.5 - a*ln(4a)

// Panasonic V-Log 官方白皮书常数
inline constexpr float kVlogXCut = 0.01f;
inline constexpr float kVlogYCut = 0.181f;
inline constexpr float kVlogB = 0.00873f;
inline constexpr float kVlogC = 0.241514f;
inline constexpr float kVlogD = 0.598206f;

// Rec.709 OETF 分段常数（ITU-R BT.709 发布值）
inline constexpr float k709Alpha = 1.099f;
inline constexpr float k709Beta = 0.099f;
inline constexpr float k709Gamma = 0.45f;
inline constexpr float k709LinearCut = 0.018f;

/**
 * @brief IDT 色域转换目标（工作线性空间）
 * 存在 Base Log LUT 时转换至 V-Gamut；仅跑 709 管线时转换至 Linear BT.709
 */
enum class IdtTargetGamut : uint8_t {
    kLinearVGamut = 0,
    kLinearRec709 = 1,
};

// ---------------------------------------------------------------------------
// 标准单通道光电变换基元
// ---------------------------------------------------------------------------

/**
 * @brief ITU-R BT.2100 HLG 逆 OETF（信号域 -> 场景线性光）
 * 【最高数学红线】纯净 Scene-Referred：严禁叠加显示端正向 OOTF (Y^gamma-1)
 * E'(0.5) == 1/12（HLG 晶格黄金分配的数学依据）
 */
float HlgInverseOetf(float e_prime) noexcept;

/**
 * @brief Rec.709 OETF（线性 -> 信号）与逆变换（信号 -> 线性）
 * @note 采用 BT.709 发布的舍入常数，0.018 分段点存在 ~2.3e-4 的固有接缝
 *       （标准原文即如此，非实现误差）
 */
float Rec709Oetf(float linear) noexcept;
float Rec709InverseOetf(float code) noexcept;

// ---------------------------------------------------------------------------
// Panasonic V-Log 官方正逆变换
// ---------------------------------------------------------------------------

/**
 * @brief 场景线性光 -> V-Log 编码（x < 0 钳制为 0）
 * @anchor V-Log(0.18) == 0.4233（官方白皮书数学值，见 DR-002）
 */
float LinearToVLog(float linear) noexcept;

/**
 * @brief V-Log 编码 -> 场景线性光（V < 0.125 返回 0）
 */
float VLogToLinear(float vlog) noexcept;

// ---------------------------------------------------------------------------
// 色域转换矩阵（D65 白点保持，中性轴映射不变性已由测试验证）
// ---------------------------------------------------------------------------

Vec3f TransformGamutBt2020ToVGamut(const Vec3f& c) noexcept;
Vec3f TransformGamutBt2020ToRec709(const Vec3f& c) noexcept;
Vec3f TransformGamutRec709ToVGamut(const Vec3f& c) noexcept;

// ---------------------------------------------------------------------------
// IDT 路径 A：纯净 Scene-Referred 10-bit HLG（V1.0 核心差异化底座）
// ---------------------------------------------------------------------------

/**
 * @brief 路径 A：HLG 逆 OETF -> (gamma_calib 微调) -> kappa 曝光基准缩放 -> 色域矩阵
 *
 * 输入：已完成 Limited-to-Full 归一化的 HLG 信号 [0,1]^3（越界值钳制）
 * 输出：目标色域场景线性光（E'(0.5) 中灰经 kappa=2.16 精确对齐 0.18 场景线性；
 *       E'(1.0) 峰值延展至 2.16，保留真实高光余量）
 *
 * 【最高数学红线】仅执行一次逆 OETF，严禁叠加显示端正向 OOTF！
 * gamma_calib == 1.0 时跳过 powf（M0 默认），kappa 恒定乘。
 */
Vec3f ApplyIdtPathA_10BitHlg(
    const Vec3f& e_prime, const ColorCalibrationConfig& calib, IdtTargetGamut target) noexcept;

// ---------------------------------------------------------------------------
// IDT 路径 B：Tier B / 极寒 8-bit 降级沙盒
// ---------------------------------------------------------------------------

/**
 * @brief 路径 B：BT.1886 幂解码 -> 参数化反 S 中和 -> 高光软膝延展 -> 色域矩阵
 *
 * 1. BT.1886 解码 c_disp = c'^2.4（输入越界钳制 [0,1]）；
 * 2. 反 S 曲线以 m = 0.18 为不动点压平中间调（beta_s = inv_s_contrast），
 *    压平后白位为 m^beta_s（DR-003）；
 * 3. 高光软膝：阈值 T_k 的相对位置 [(T_k - m)/(1 - m)] 重归一到压平后域
 *    [m, m^beta_s]（DR-003——按规格字面值软膝分支不可达）；超过阈值时按
 *    饱和度偏离度计算中性度权重，对色度向亮度脱色收敛，同时以 C2 连续
 *    有理软膝将亮度延展至 [1.0, soft_knee_max_lin]。
 */
Vec3f ApplyIdtPathB_8BitFallback(
    const Vec3f& c_709_norm, const ColorCalibrationConfig& calib, IdtTargetGamut target) noexcept;

// ---------------------------------------------------------------------------
// OKLab / OKLCh 感知均匀空间（Björn Ottosson 标准，定义于 Linear Rec.709/D65）
// ---------------------------------------------------------------------------

/**
 * @brief Linear Rec.709 -> OKLab
 * @note 输入必须是【线性】709（Gamma 编码信号需先经 Rec709InverseOetf 解码）；
 *       LMS 负值（越界色域）按规格钳制为 0，防止立方根异常
 */
Vec3f Linear709ToOklab(const Vec3f& lin709) noexcept;

/**
 * @brief OKLab -> Linear Rec.709（解析逆；可返回越界负值，由上层钳制）
 */
Vec3f OklabToLinear709(const Vec3f& lab) noexcept;

struct Oklch {
    float l = 0.0f;  ///< L（感知亮度）
    float c = 0.0f;  ///< C = sqrt(a^2 + b^2)（色度，>= 0）
    float h = 0.0f;  ///< h = atan2(b, a)（色相角 (-pi, pi]）
};

inline Oklch OklabToOklch(const Vec3f& lab) noexcept {
    Oklch out;
    out.l = lab.r;
    out.c = std::sqrt(lab.g * lab.g + lab.b * lab.b);
    out.h = std::atan2(lab.b, lab.g);
    return out;
}

inline Vec3f OklchToOklab(const Oklch& lch) noexcept {
    const float a = lch.c * std::cos(lch.h);
    const float b = lch.c * std::sin(lch.h);
    return Vec3f(lch.l, a, b);
}

} // namespace lut_engine::color

#endif // REALTIME_LUT_CAMERA_COLOR_CST_TRANSFORM_H_
