#include "mobius_align.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace lut_engine::color {

namespace {

inline bool IsAsciiAlpha(char c) noexcept {
    return (c >= 'a' && c <= 'z');
}

inline bool IsAsciiAlphaNum(char c) noexcept {
    return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
}

size_t FindBoundedKeywordPos(const std::string& text, const char* kw) noexcept {
    const size_t kw_len = std::strlen(kw);
    if (kw_len == 0u || text.size() < kw_len) {
        return std::string::npos;
    }
    const bool check_left = IsAsciiAlphaNum(kw[0]);
    const bool check_right = IsAsciiAlphaNum(kw[kw_len - 1u]);

    size_t pos = text.find(kw, 0u);
    while (pos != std::string::npos) {
        const bool left_ok = !check_left || pos == 0u || !IsAsciiAlpha(text[pos - 1u]);
        const size_t end = pos + kw_len;
        bool right_ok = !check_right || end >= text.size() || !IsAsciiAlphaNum(text[end]);

        // 右边界放行连写转换词 "to"（如 VLogtoV709, SLog3toRec709）
        if (!right_ok && end + 2u <= text.size() && text.compare(end, 2u, "to") == 0) {
            const size_t after_to = end + 2u;
            if (after_to >= text.size() || !IsAsciiAlpha(text[after_to])
                || text.compare(after_to, 1u, "v") == 0
                || text.compare(after_to, 3u, "rec") == 0
                || text.compare(after_to, 2u, "bt") == 0) {
                right_ok = true;
            }
        }

        if (left_ok && right_ok) {
            return pos;
        }
        pos = text.find(kw, pos + 1u);
    }
    return std::string::npos;
}

bool HasPanasonicVlogContext(const std::string& text) noexcept {
    // 优先级 1：松下硬件或专属色域标识，不受生活词否决
    static constexpr const char* kPanasonicHardwareIndicators[] = {
        "panasonic", "lumix", "v-gamut", "v_gamut", "vgamut", "varicam", "eva1",
        "gh5", "gh5s", "gh6", "gh7", "s1h", "s1r", "s5ii", "s5iix", "v709"
    };
    for (const char* ind : kPanasonicHardwareIndicators) {
        if (FindBoundedKeywordPos(text, ind) != std::string::npos) {
            return true;
        }
    }

    // 优先级 2：视频博客生活化词汇否决
    static constexpr const char* kVideoBlogRejectors[] = {
        "vlogger", "vlogging", "daily", "travel", "lifestyle", "youtube", "tiktok", "bilibili", "aesthetic"
    };
    for (const char* rej : kVideoBlogRejectors) {
        if (text.find(rej) != std::string::npos) {
            return false;
        }
    }

    // 优先级 3：通用色彩转换词按词边界匹配
    static constexpr const char* kTechnicalIndicators[] = {
        "vlogto", "vlogtov709", "to 709", "to_709", "to-709", "to rec709", "to_rec709", "to-rec709",
        "to rec.709", "to bt709", "base", "technical", "conversion", "transform", "cst"
    };
    for (const char* ind : kTechnicalIndicators) {
        if (FindBoundedKeywordPos(text, ind) != std::string::npos) {
            return true;
        }
    }
    return false;
}

const KnownLogPivotEntry* MatchBestKnownLogEntry(const std::string& text) noexcept {
    const KnownLogPivotEntry* best = nullptr;
    size_t best_pos = std::string::npos;
    size_t best_len = 0u;
    for (const KnownLogPivotEntry& entry : kKnownLogPivotTable) {
        const size_t pos = FindBoundedKeywordPos(text, entry.keyword);
        if (pos == std::string::npos || pos > best_pos) {
            continue;
        }
        if (entry.ambiguous_vlog_token && !HasPanasonicVlogContext(text)) {
            continue;
        }
        const size_t len = std::strlen(entry.keyword);
        if (pos < best_pos || len > best_len) {
            best = &entry;
            best_pos = pos;
            best_len = len;
        }
    }
    return best;
}

} // namespace

bool HeaderContainsKnownLogKeyword(const std::string& header_and_name_lower) noexcept {
    return MatchBestKnownLogEntry(header_and_name_lower) != nullptr;
}

KnownLogCurveId DetectKnownLogCurveId(const std::string& header_and_name_lower) noexcept {
    const KnownLogPivotEntry* entry = MatchBestKnownLogEntry(header_and_name_lower);
    return entry != nullptr ? entry->curve_id : KnownLogCurveId::kUnknownWild;
}

bool HasReverse709ToLogMarker(const std::string& text) noexcept {
    static constexpr const char* kReversePatterns[] = {
        "709 to ", "709_to_", "709-to-", "709to",
        "v709 to ", "v709_to_", "v709-to-", "v709to",
        "srgb to ", "srgb_to_", "srgb-to-", "srgbto"
    };
    for (const char* pattern : kReversePatterns) {
        const size_t pos = text.find(pattern);
        if (pos != std::string::npos && text.find("log", pos + std::strlen(pattern)) != std::string::npos) {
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
    if (!HasReverse709ToLogMarker(lut.header_and_name_lower)) {
        const KnownLogPivotEntry* entry = MatchBestKnownLogEntry(lut.header_and_name_lower);
        if (entry != nullptr) {
            return entry->pivot;
        }
    }
    return DetectPivotBySubgridParabola(lut);
}

} // namespace lut_engine::color
