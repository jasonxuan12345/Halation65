#include "mobius_align.h"

#include <cmath>

namespace lut_engine::color {

bool HeaderContainsKnownLogKeyword(const std::string& header_and_name_lower) noexcept {
    for (const KnownLogPivotEntry& entry : kKnownLogPivotTable) {
        if (header_and_name_lower.find(entry.keyword) != std::string::npos) {
            return true;
        }
    }
    return false;
}

float DetectPivotBySubgridParabola(const ParsedCubeLut& lut) noexcept {
    const int n = static_cast<int>(lut.dimension);
    if (n < 5 || lut.grid.size() < static_cast<size_t>(n) * static_cast<size_t>(n) * static_cast<size_t>(n)) {
        return kVlogMidGreyStd;
    }

    // 中性灰对角线节点亮度采样（Grid 布局红线：idx = (ib*N + ig)*N + ir，Red 最快变化）
    const auto sample_diag_luma = [&lut, n](int idx) -> float {
        const int c = idx < 0 ? 0 : (idx > n - 1 ? n - 1 : idx);
        const Vec3f& node = lut.grid[(static_cast<size_t>(c) * n + c) * n + c];
        return 0.2126f * node.r + 0.7152f * node.g + 0.0722f * node.b;
    };

    // 5 点中心差分平滑导数（(-1, 8, 0, -8, 1) / 12 核）
    const auto compute_smooth_slope = [&sample_diag_luma](int i) -> float {
        return (-sample_diag_luma(i + 2) + 8.0f * sample_diag_luma(i + 1)
                - 8.0f * sample_diag_luma(i - 1) + sample_diag_luma(i - 2)) / 12.0f;
    };

    // 搜索窗口 [0.28, 0.56] 对应整数下标区间
    const float n_minus_1 = static_cast<float>(n - 1);
    const int start_idx = std::max(2, static_cast<int>(std::floor(0.28f * n_minus_1)));
    const int end_idx = std::min(n - 3, static_cast<int>(std::ceil(0.56f * n_minus_1)));

    float max_slope = -1.0f;
    int best_idx = static_cast<int>(std::floor(kVlogMidGreyStd * n_minus_1 + 0.5f));
    for (int i = start_idx; i <= end_idx; ++i) {
        const float slope = compute_smooth_slope(i);
        // 严格大于：并列时保留最先（更低）下标，保证确定性
        if (slope > max_slope) {
            max_slope = slope;
            best_idx = i;
        }
    }

    // 三点抛物线顶点亚网格插值：delta ∈ [-0.5, +0.5]
    const float s_prev = compute_smooth_slope(std::max(2, best_idx - 1));
    const float s_next = compute_smooth_slope(std::min(n - 3, best_idx + 1));
    const float denom = s_prev - 2.0f * max_slope + s_next;
    float sub_grid_offset = 0.0f;
    if (std::fabs(denom) > 1e-6f) {
        const float raw_offset = 0.5f * (s_prev - s_next) / denom;
        if (raw_offset < -0.5f) {
            sub_grid_offset = -0.5f;
        } else if (raw_offset > 0.5f) {
            sub_grid_offset = 0.5f;
        } else {
            sub_grid_offset = raw_offset;
        }
    }

    const float raw_pivot = (static_cast<float>(best_idx) + sub_grid_offset) / n_minus_1;
    if (raw_pivot < kPivotClampMin) {
        return kPivotClampMin;
    }
    if (raw_pivot > kPivotClampMax) {
        return kPivotClampMax;
    }
    return raw_pivot;
}

float DetectLogLutMidGreyPivot(const ParsedCubeLut& lut) noexcept {
    // Level 1: 官方标准表优先（高特异性关键词在前，详见 kKnownLogPivotTable 注释红线）
    for (const KnownLogPivotEntry& entry : kKnownLogPivotTable) {
        if (lut.header_and_name_lower.find(entry.keyword) != std::string::npos) {
            return entry.pivot;
        }
    }
    // Level 2: 野生无标识回退 -> 亚网格抛物线
    return DetectPivotBySubgridParabola(lut);
}

} // namespace lut_engine::color
