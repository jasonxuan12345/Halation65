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
 * 【扫描顺序红线】：必须按"高特异性优先"排列——
 * `slog3`/`slog2` 先于任何更短的 slog 前缀、`flog2` 必须先于 `flog`、
 * `logc4`/`logc3` 必须先于 `logc`，否则子串误命中将产生 0.04~0.11 的中灰错位。
 */
struct KnownLogPivotEntry {
    const char* keyword;
    float pivot;
};

inline constexpr KnownLogPivotEntry kKnownLogPivotTable[] = {
    {"v-log", 0.4233f},     {"vlog", 0.4233f},
    {"s-log3", 0.410f},     {"slog3", 0.410f},
    {"s-log2", 0.320f},     {"slog2", 0.320f},
    {"f-log2", 0.390f},     {"flog2", 0.390f},
    {"f-log", 0.459f},      {"flog", 0.459f},
    {"logc4", 0.278f},
    {"logc3", 0.391f},      {"logc", 0.391f},
    {"apple log", 0.480f},  {"apple_log", 0.480f},  {"applelog", 0.480f},
    {"d-log", 0.398f},      {"dlog", 0.398f},
    {"n-log", 0.352f},      {"nlog", 0.352f},
};

/**
 * @brief 判断头部文本是否命中 10 大官方 Log 输入关键词
 * @param header_and_name_lower 已全小写拼接的文件名 + TITLE + 注释文本
 * @return 命中返回 true（首个最长特异性关键词命中即返回）
 */
bool HeaderContainsKnownLogKeyword(const std::string& header_and_name_lower) noexcept;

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
 * Level 2: 无标识时回退亚网格抛物线峰值搜索。
 */
float DetectLogLutMidGreyPivot(const ParsedCubeLut& lut) noexcept;

/**
 * @brief 一维 Möbius 有理自动对齐
 * 将标准 V-Log 信号（中灰 x_std = 0.4210）保端点（0->0, 1->1）严格单调映射至
 * 目标 LUT 的中灰拐点 x_pivot：
 *   f(x) = a*x / (1 + (a-1)*x),  a = x_pivot*(1-x_std) / (x_std*(1-x_pivot))
 * @note x_pivot ≈ x_std（<1e-4）时直通返回，避免数值退化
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
    const float a = (x_pivot * (1.0f - kVlogMidGreyStd))
                  / (kVlogMidGreyStd * (1.0f - x_pivot));
    return (a * x_vlog) / (1.0f + (a - 1.0f) * x_vlog);
}

} // namespace lut_engine::color

#endif // REALTIME_LUT_CAMERA_COLOR_MOBIUS_ALIGN_H_
