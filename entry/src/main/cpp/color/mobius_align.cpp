#include "mobius_align.h"

#include <cmath>

namespace lut_engine::color {

namespace {

inline bool IsAsciiAlpha(char c) noexcept {
    return (c >= 'a' && c <= 'z');
}

inline bool IsAsciiAlphaNum(char c) noexcept {
    return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
}

bool ContainsBoundedKeyword(const std::string& text, const char* kw) noexcept {
    size_t kw_len = 0u;
    while (kw[kw_len] != '\0') {
        ++kw_len;
    }
    if (kw_len == 0u || text.size() < kw_len) {
        return false;
    }
    const bool check_left = IsAsciiAlphaNum(kw[0]);
    const bool check_right = IsAsciiAlphaNum(kw[kw_len - 1u]);

    size_t pos = text.find(kw, 0u);
    while (pos != std::string::npos) {
        const bool left_ok = !check_left || pos == 0u || !IsAsciiAlpha(text[pos - 1u]);
        const size_t end = pos + kw_len;
        const bool right_ok = !check_right || end >= text.size() || !IsAsciiAlphaNum(text[end]);
        if (left_ok && right_ok) {
            return true;
        }
        pos = text.find(kw, pos + 1u);
    }
    return false;
}

bool HasPanasonicVlogContext(const std::string& text) noexcept {
    // 明确的视频博客生活化命名特征直接否决关键词短路（交由物理曲线特征裁决）
    static constexpr const char* kVideoBlogRejectors[] = {
        "vlogger", "vlogging", "daily", "travel", "lifestyle", "youtube", "tiktok", " aesthetic"
    };
    for (const char* rej : kVideoBlogRejectors) {
        if (text.find(rej) != std::string::npos) {
            return false;
        }
    }

    // 明确的松下硬件/色彩科学转换上下文特征
    static constexpr const char* kPanasonicIndicators[] = {
        "panasonic", "lumix", "v-gamut", "vgamut", "varicam", "eva1",
        "gh5", "gh6", "gh7", "s1h", "s1r", "s5", "s9",
        "to 709", "to_709", "to-709", "to rec709", "to_rec709", "to-rec709",
        "to rec.709", "to bt709", "to bt.709",
        "vlog to", "vlog_to", "vlog-to",
        "base", "technical", "conversion", "transform", "cst"
    };
    for (const char* ind : kPanasonicIndicators) {
        if (text.find(ind) != std::string::npos) {
            return true;
        }
    }
    return false;
}

bool MatchKnownLogPivot(const std::string& header_and_name_lower,
                        float& out_pivot, KnownLogCurveId* out_curve_id = nullptr) noexcept {
    for (const KnownLogPivotEntry& entry : kKnownLogPivotTable) {
        if (!ContainsBoundedKeyword(header_and_name_lower, entry.keyword)) {
            continue;
        }
        if (entry.ambiguous_vlog_token && !HasPanasonicVlogContext(header_and_name_lower)) {
            continue;
        }
        out_pivot = entry.pivot;
        if (out_curve_id != nullptr) {
            *out_curve_id = entry.curve_id;
        }
        return true;
    }
    return false;
}

} // namespace

bool HeaderContainsKnownLogKeyword(const std::string& header_and_name_lower) noexcept {
    float dummy_pivot = 0.0f;
    return MatchKnownLogPivot(header_and_name_lower, dummy_pivot);
}

KnownLogCurveId DetectKnownLogCurveId(const std::string& header_and_name_lower) noexcept {
    float dummy_pivot = 0.0f;
    KnownLogCurveId curve_id = KnownLogCurveId::kUnknownWild;
    if (MatchKnownLogPivot(header_and_name_lower, dummy_pivot, &curve_id)) {
        return curve_id;
    }
    return KnownLogCurveId::kUnknownWild;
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
    float matched_pivot = 0.0f;
    if (MatchKnownLogPivot(lut.header_and_name_lower, matched_pivot)) {
        return matched_pivot;
    }
    // Level 2: 野生无标识回退 -> 亚网格抛物线
    return DetectPivotBySubgridParabola(lut);
}

} // namespace lut_engine::color
