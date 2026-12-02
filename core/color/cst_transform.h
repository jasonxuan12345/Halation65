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
 * @brief 线性色彩空间与原色空间枚举
 */
enum class ColorSpaceId : uint8_t {
    kLinearBt2020 = 0,
    kLinearVGamut = 1,
    kLinearRec709 = 2,
    kCieXyzD65    = 3,
};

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
 * @brief ITU-R BT.2100 HLG 正向 OETF（场景线性光 [0,1] -> HLG 信号域 [0,1]）
 * 供 V2.0 kHdrRec2020Hlg ODT 编码输出使用
 */
float HlgOetf(float e_linear) noexcept;

/**
 * @brief Rec.709 OETF（线性 -> 信号）与逆变换（信号 -> 线性）
 * @note 采用 BT.709 发布的舍入常数，0.018 分段点存在 ~2.48e-4 的固有接缝
 *       （标准原文即如此，非实现误差）
 */
float Rec709Oetf(float linear) noexcept;
float Rec709InverseOetf(float code) noexcept;

inline constexpr float kDisplayGamma = 2.4f;
inline constexpr float kSrgbLinearCut = 0.0031308f;
float AppleLogToLinear(float code) noexcept;
float Bt1886ToLinear(float code) noexcept;
float LinearToBt1886(float linear) noexcept;
float LinearToSrgb(float linear) noexcept;

// ---------------------------------------------------------------------------
// Panasonic V-Log 官方正逆变换
// ---------------------------------------------------------------------------

/**
 * @brief 场景线性光 -> V-Log 编码（x <= 0 钳制为 0.125）
 * @anchor V-Log(0.18) == 0.4233（官方白皮书数学值，见 DR-002）
 */
float LinearToVLog(float linear) noexcept;

/**
 * @brief V-Log 编码 -> 场景线性光（V < 0.125 返回 0）
 */
float VLogToLinear(float vlog) noexcept;

// ---------------------------------------------------------------------------
// 色域转换矩阵（D65 白点保持，CIE 1931 2° 原色严谨双精度推导，解决 F1）
// ---------------------------------------------------------------------------

/**
 * @brief 获取任意两个线性空间之间的精确 D65 3x3 转换矩阵
 * 覆盖全部 4x4=16 种组合（供 Step 4 CAT16 与 Step 5 预合并使用）
 */
const Mat3f& GetColorSpaceMatrix(ColorSpaceId from, ColorSpaceId to) noexcept;

/**
 * @brief 获取线性工作空间到目标相机原生色域的精确 D65 3x3 转换矩阵
 * 支持 V-Gamut / S-Gamut3.Cine / S-Gamut3 / BT.2020 (F-Gamut/Apple/Nikon) /
 * F-Gamut C / ARRI Wide Gamut 3 & 4 / DJI D-Gamut。
 */
const Mat3f& GetWorkingToCameraGamutMatrix(
    ColorSpaceId working_space, CameraGamutId target_gamut) noexcept;

Vec3f TransformGamutBt2020ToVGamut(const Vec3f& c) noexcept;
Vec3f TransformGamutBt2020ToRec709(const Vec3f& c) noexcept;
Vec3f TransformGamutRec709ToVGamut(const Vec3f& c) noexcept;
Vec3f TransformGamutVGamutToRec709(const Vec3f& c) noexcept;
Vec3f TransformGamutRec709ToBt2020(const Vec3f& c) noexcept;

// ---------------------------------------------------------------------------
// IDT 路径 A：纯净 Scene-Referred 10-bit HLG（V1.0 核心差异化底座）
// ---------------------------------------------------------------------------

/**
 * @brief 导出路径 A 实际生效的线性缩放因子 kappa（NaN 安全）
 * 当 kappa_override <= 0.0f 时，由 hlg_diffuse_white_signal (默认 0.75) 自动导出 kappa≈3.7741
 */
float ResolvePathAKappa(const ColorCalibrationConfig& calib) noexcept;

/**
 * @brief 路径 A 单通道一维曲线（供 Step 5 直接构建 33 元预计算表）
 * 包含 HLG 逆 OETF + 保中灰 0.18 锚点 gamma_calib + kappa 缩放
 */
float EvalIdtPathACurve1D(float e_prime, const ColorCalibrationConfig& calib) noexcept;

/**
 * @brief 路径 A 完整管线：分量逆 OETF -> (gamma_calib 保锚点微调) -> kappa 曝光缩放 -> 色域矩阵
 */
Vec3f ApplyIdtPathA_10BitHlg(
    const Vec3f& e_prime, const ColorCalibrationConfig& calib, IdtTargetGamut target) noexcept;

// ---------------------------------------------------------------------------
// IDT 路径 B：Tier B / 极寒 8-bit 降级沙盒
// ---------------------------------------------------------------------------

/**
 * @brief 路径 B 预计算软膝上下文（烘焙时仅调用一次，清洗标定参数并预计算全部不变量）
 */
struct PathBKneeContext {
    static constexpr uint32_t kKneeLutSize = 256u;

    float beta_s = 0.22f;
    float flatten_exp = 0.78f;
    float m_disp_inv = 1.0f / 0.11706153f;
    float y_max_flat = 0.959201f;
    float tk_eff = 0.750147f;
    float max_lin = 2.0f;
    float inv_log_span = 1.0f;   ///< 1 / ln(y_max_flat / tk_eff)
    float log_ext_ratio = 0.0f;  ///< ln(eff_max_lin / tk_eff)
    float inv_luma_span = 0.0f;  ///< 1 / (y_max_flat - tk_eff)
    bool knee_active = true;

    float knee_scene_lut[kKneeLutSize + 1u]{}; ///< 预计算 scene_luma(u)
    float knee_w_lut[kKneeLutSize + 1u]{};     ///< 预计算五次 Hermite 窗 w(u)
};

/**
 * @brief 预计算路径 B 软膝上下文
 */
PathBKneeContext PreparePathBKneeContext(const ColorCalibrationConfig& calib) noexcept;

/**
 * @brief 路径 B 单通道压平一维曲线（供 Step 5 构建 33 元 1D 查表，消灭 35937*3 次 powf）
 */
float EvalIdtPathBFlatten1D(float c_709_norm, const PathBKneeContext& ctx) noexcept;

/**
 * @brief 路径 B 三维高光软膝与 C2 平滑脱色（不含色域矩阵）
 */
Vec3f ApplyIdtPathBHighlightKnee(const Vec3f& flat_rgb, const PathBKneeContext& ctx) noexcept;

/**
 * @brief 路径 B 单点便捷 API
 * @warning 每次调用都会重算 257 点软膝上下文。Step 5 的 33^3 热循环必须先调用
 * PreparePathBKneeContext 和 EvalIdtPathBFlatten1D 预计算 33 点，再逐点调用
 * ApplyIdtPathBHighlightKnee。
 */
Vec3f ApplyIdtPathB_8BitFallback(
    const Vec3f& c_709_norm, const ColorCalibrationConfig& calib, IdtTargetGamut target) noexcept;

// ---------------------------------------------------------------------------
// 10 大官方相机 Log 官方白皮书精确曲线桥接（解决 F12）
// ---------------------------------------------------------------------------

/**
 * @brief 将场景线性光按指定官方相机白皮书公式精确编码为 Full-Range [0,1] Log 信号
 * @note 遵循各厂商白皮书定义的负线性值分段/截断语义（V-Log / S-Log3 / F-Log / F-Log2 /
 *       LogC3 / LogC4 / Apple Log / D-Log / N-Log），结果安全钳制于 [0, 1]
 */
float EncodeKnownLogCurve(float scene_linear, KnownLogCurveId curve_id) noexcept;
float EncodeKnownLogCurveForBake(float scene_linear, KnownLogCurveId curve_id) noexcept;

/**
 * @brief 统一桥接入口：若已知官方曲线直接闭式计算；若为野生 LUT 回退一维 Möbius 对齐
 */
float BridgeVLogToTargetLog(
    float x_vlog, KnownLogCurveId curve_id, float fallback_pivot) noexcept;

// ---------------------------------------------------------------------------
// OKLab / OKLCh 感知均匀空间（Björn Ottosson 标准，定义于 Linear Rec.709/D65）
// ---------------------------------------------------------------------------

/**
 * @brief Linear Rec.709 -> OKLab
 * @note 输入必须是【线性】709；采用有符号 cbrt 保证负通道广色域单射可逆性
 */
Vec3f Linear709ToOklab(const Vec3f& lin709) noexcept;

/**
 * @brief OKLab -> Linear Rec.709（精确双精度解析逆，实现往返误差 < 1.5e-6）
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
