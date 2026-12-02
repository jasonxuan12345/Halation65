#ifndef REALTIME_LUT_CAMERA_COLOR_MOBIUS_ALIGN_H_
#define REALTIME_LUT_CAMERA_COLOR_MOBIUS_ALIGN_H_

#include <string>

#include "lut_types.h"

namespace lut_engine::color {

/// 标准 V-Log 18% 线性中灰在 V-Log 编码域的精确锚点
/// （官方白皮书数学值 0.241514·log10(0.18+0.00873)+0.598206 = 0.4233，即 42.3% IRE；
///   原 v5.1 规格的 0.4210 为笔误，见 DR-002）
inline constexpr float kVlogMidGreyStd = 0.4233f;

/// 亚网格拐点最终钳制窗口 (指导书 Step 2 规范)
inline constexpr float kPivotClampMin = 0.30f;
inline constexpr float kPivotClampMax = 0.52f;

/**
 * @brief 10 大官方相机 Log 关键词 -> 精确 18% 中灰锚点表
 *
 * 选择最靠左的有界匹配。同一位置优先选择更长的关键词。
 */
struct KnownLogPivotEntry {
    const char* keyword;
    float pivot;                  ///< 官方白皮书 18% 灰全域归一化码值 (Full-Range CV/1023)
    KnownLogCurveId curve_id;
    bool ambiguous_vlog_token;    ///< true 仅用于无连字符 "vlog"，需排除 vlogger 且校验相机上下文或词边界
};

inline constexpr KnownLogPivotEntry kKnownLogPivotTable[] = {
    {"v-log",      0.4233f, KnownLogCurveId::kPanasonicVLog, false},
    {"v_log",      0.4233f, KnownLogCurveId::kPanasonicVLog, false},
    {"vlog",       0.4233f, KnownLogCurveId::kPanasonicVLog, true},

    {"s-log3",     0.4106f, KnownLogCurveId::kSonySLog3,     false},
    {"s_log3",     0.4106f, KnownLogCurveId::kSonySLog3,     false},
    {"slog3",      0.4106f, KnownLogCurveId::kSonySLog3,     false},

    {"s-log2",     0.3395f, KnownLogCurveId::kSonySLog2,     false},
    {"s_log2",     0.3395f, KnownLogCurveId::kSonySLog2,     false},
    {"slog2",      0.3395f, KnownLogCurveId::kSonySLog2,     false},

    {"f-log2c",    0.3910f, KnownLogCurveId::kFujiFLog2,     false},
    {"f_log2c",    0.3910f, KnownLogCurveId::kFujiFLog2,     false},
    {"flog2c",     0.3910f, KnownLogCurveId::kFujiFLog2,     false},

    {"f-log2",     0.3910f, KnownLogCurveId::kFujiFLog2,     false},
    {"f_log2",     0.3910f, KnownLogCurveId::kFujiFLog2,     false},
    {"flog2",      0.3910f, KnownLogCurveId::kFujiFLog2,     false},

    {"f-log",      0.4593f, KnownLogCurveId::kFujiFLog,      false},
    {"f_log",      0.4593f, KnownLogCurveId::kFujiFLog,      false},
    {"flog",       0.4593f, KnownLogCurveId::kFujiFLog,      false},

    {"logc4",      0.2784f, KnownLogCurveId::kArriLogC4,     false},
    {"log-c4",     0.2784f, KnownLogCurveId::kArriLogC4,     false},
    {"log_c4",     0.2784f, KnownLogCurveId::kArriLogC4,     false},

    {"logc3",      0.3910f, KnownLogCurveId::kArriLogC3,     false},
    {"log-c3",     0.3910f, KnownLogCurveId::kArriLogC3,     false},
    {"log_c3",     0.3910f, KnownLogCurveId::kArriLogC3,     false},
    {"logc",       0.3910f, KnownLogCurveId::kArriLogC3,     false},

    {"apple log",  0.4883f, KnownLogCurveId::kAppleLog,      false},
    {"apple_log",  0.4883f, KnownLogCurveId::kAppleLog,      false},
    {"apple-log",  0.4883f, KnownLogCurveId::kAppleLog,      false},
    {"applelog",   0.4883f, KnownLogCurveId::kAppleLog,      false},
    {"iphone log", 0.4883f, KnownLogCurveId::kAppleLog,      false},
    {"iphone_log", 0.4883f, KnownLogCurveId::kAppleLog,      false},

    {"d-log",      0.3988f, KnownLogCurveId::kDjiDLog,       false},
    {"d_log",      0.3988f, KnownLogCurveId::kDjiDLog,       false},
    {"dlog",       0.3988f, KnownLogCurveId::kDjiDLog,       false},

    {"n-log",      0.3637f, KnownLogCurveId::kNikonNLog,     false},
    {"n_log",      0.3637f, KnownLogCurveId::kNikonNLog,     false},
    {"nlog",       0.3637f, KnownLogCurveId::kNikonNLog,     false},
};

/**
 * @brief 判断头部文本是否命中 10 大官方 Log 输入关键词
 * @param header_and_name_lower 已全小写拼接的文件名 + TITLE + 注释文本
 * @return 存在合法匹配时返回 true
 */
bool HeaderContainsKnownLogKeyword(const std::string& header_and_name_lower) noexcept;

/**
 * @brief 识别头部文本中的官方 Log 曲线类型
 * @param header_and_name_lower 已全小写拼接的文件名 + TITLE + 注释文本
 * @return 命中返回对应的 KnownLogCurveId，未命中返回 kUnknownWild
 */
KnownLogCurveId DetectKnownLogCurveId(const std::string& header_and_name_lower) noexcept;

/**
 * @brief 根据官方 Log 曲线返回行业主流默认相机原色色域（非确定识别，仅作可覆写假设）
 */
CameraGamutId DefaultCameraGamutForCurve(KnownLogCurveId curve_id) noexcept;

/**
 * @brief 识别或推测技术 Base LUT 期望的输入相机原色色域
 *
 * 优先按词边界+最靠左/最长优先匹配显式色域词（如 sgamut3.cine / fgamutc / awg4），
 * 未命中显式色域词时若已知 curve_id 则回退 DefaultCameraGamutForCurve 并标记为假设来源。
 */
CameraGamutId DetectCameraGamutId(
    const std::string& header_and_name_lower,
    KnownLogCurveId curve_id,
    GamutDetectSource* out_source = nullptr) noexcept;

/**
 * @brief 最终解析 Base LUT 输入相机色域（优先级：调用方显式覆写 > 解析识别/假设 > V-Gamut 兜底）
 */
CameraGamutId ResolveBaseLutInputGamut(
    const ParsedCubeLut& base_lut,
    CameraGamutId override_gamut,
    GamutDetectSource* out_source = nullptr) noexcept;

/// 识别从 Rec.709、V709 或 sRGB 转向 Log 的标识。
bool HasReverse709ToLogMarker(const std::string& header_and_name_lower) noexcept;

/**
 * @brief Level 2：无标识野生 LUT 亚网格回退拐点探测
 *
 * 沿中性灰对角线在 i ∈ [max(2, floor(0.28(N-1))), min(N-3, ceil(0.56(N-1)))]
 * 区间计算 5 点中心差分平滑导数，取得离散最大斜率点 i* 后对
 * (s[i*-1], s[i*], s[i*+1]) 做三点抛物线顶点亚网格插值，
 * 彻底消除 1/32 网格步长导致的 0.03125 阶梯跳变。
 *
 * @return x_pivot ∈ [0.30, 0.52]
 */
float DetectPivotBySubgridParabola(const ParsedCubeLut& lut) noexcept;

/**
 * @brief 两级精密中灰拐点探测总入口
 * Level 1: 10 大官方标准表优先匹配（keyword -> 精确锚点）；
 * Level 2: 无标识或检测到 709 转 Log 时回退亚网格抛物线峰值搜索。
 */
float DetectLogLutMidGreyPivot(const ParsedCubeLut& lut) noexcept;

/**
 * @brief 一维 Möbius 有理自动对齐
 * 将标准 V-Log 信号（中灰 x_std = 0.4233 (kVlogMidGreyStd)）保端点（0->0, 1->1）严格单调映射至
 * 目标 LUT 的中灰拐点 x_pivot：
 *   f(x) = a*x / (1 + (a-1)*x),  a = x_pivot*(1-x_std) / (x_std*(1-x_pivot))
 * @note x_pivot ≈ x_std（<1e-4）时直通返回，避免数值退化；内部提升为 double 计算消灭精度损失
 */
inline float MapVLogToTargetLogPivot(float x_vlog, float x_pivot) noexcept {
    constexpr float kPivotLower = 0.02f;
    constexpr float kPivotUpper = 0.98f;
    if (!(x_pivot > kPivotLower)) {
        x_pivot = kPivotLower;
    } else if (!(x_pivot < kPivotUpper)) {
        x_pivot = kPivotUpper;
    }

    if (x_pivot > kVlogMidGreyStd - 1e-4f && x_pivot < kVlogMidGreyStd + 1e-4f) {
        return x_vlog;
    }
    const double p = static_cast<double>(x_pivot);
    const double std_p = static_cast<double>(kVlogMidGreyStd);
    const double a = (p * (1.0 - std_p)) / (std_p * (1.0 - p));
    const double x = static_cast<double>(x_vlog);
    return static_cast<float>((a * x) / (1.0 + (a - 1.0) * x));
}

} // namespace lut_engine::color

#endif // REALTIME_LUT_CAMERA_COLOR_MOBIUS_ALIGN_H_
