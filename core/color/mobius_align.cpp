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
    if (text.find("#lumixphotostyle vlog") != std::string::npos) {
        for (const KnownLogPivotEntry& entry : kKnownLogPivotTable) {
            if (entry.curve_id == KnownLogCurveId::kPanasonicVLog && !entry.ambiguous_vlog_token) {
                return &entry;
            }
        }
    }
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

CameraGamutId DefaultCameraGamutForCurve(KnownLogCurveId curve_id) noexcept {
    switch (curve_id) {
        case KnownLogCurveId::kPanasonicVLog: return CameraGamutId::kVGamut;
        case KnownLogCurveId::kSonySLog3:     return CameraGamutId::kSGamut3Cine;
        case KnownLogCurveId::kSonySLog2:     return CameraGamutId::kSGamut3;
        case KnownLogCurveId::kFujiFLog2:
        case KnownLogCurveId::kFujiFLog:      return CameraGamutId::kBt2020;
        case KnownLogCurveId::kArriLogC4:     return CameraGamutId::kArriWideGamut4;
        case KnownLogCurveId::kArriLogC3:     return CameraGamutId::kArriWideGamut3;
        case KnownLogCurveId::kAppleLog:
        case KnownLogCurveId::kNikonNLog:     return CameraGamutId::kBt2020;
        case KnownLogCurveId::kDjiDLog:       return CameraGamutId::kDGamut;
        case KnownLogCurveId::kUnknownWild:
        default:                              return CameraGamutId::kAutoOrUnknown;
    }
}

CameraGamutId DetectCameraGamutId(
    const std::string& header_and_name_lower,
    KnownLogCurveId curve_id,
    GamutDetectSource* out_source) noexcept {
    struct GamutKeywordEntry {
        const char* keyword;
        CameraGamutId gamut_id;
    };
    static constexpr GamutKeywordEntry kCameraGamutTable[] = {
        // S-Gamut3.Cine 必须在 S-Gamut3 / S-Gamut 之前（同位置最长优先）
        {"s-gamut3.cine",    CameraGamutId::kSGamut3Cine},
        {"sgamut3.cine",     CameraGamutId::kSGamut3Cine},
        {"s_gamut3_cine",    CameraGamutId::kSGamut3Cine},
        {"s-gamut3-cine",    CameraGamutId::kSGamut3Cine},
        {"sgamut3cine",      CameraGamutId::kSGamut3Cine},
        {"s-gamut3 cine",    CameraGamutId::kSGamut3Cine},
        {"sgamut3 cine",     CameraGamutId::kSGamut3Cine},
        {"sg3.cine",         CameraGamutId::kSGamut3Cine},
        {"sg3cine",          CameraGamutId::kSGamut3Cine},

        {"s-gamut3",         CameraGamutId::kSGamut3},
        {"s_gamut3",         CameraGamutId::kSGamut3},
        {"sgamut3",          CameraGamutId::kSGamut3},
        {"s-gamut",          CameraGamutId::kSGamut3},
        {"s_gamut",          CameraGamutId::kSGamut3},
        {"sgamut",           CameraGamutId::kSGamut3},

        {"v-gamut",          CameraGamutId::kVGamut},
        {"v_gamut",          CameraGamutId::kVGamut},
        {"vgamut",           CameraGamutId::kVGamut},

        // F-Gamut C 与 F-Log2 C 必须在 F-Gamut / F-Log2 之前
        {"f-gamut c",        CameraGamutId::kFGamutC},
        {"f-gamut_c",        CameraGamutId::kFGamutC},
        {"f-gamut-c",        CameraGamutId::kFGamutC},
        {"fgamutc",          CameraGamutId::kFGamutC},
        {"fgamut c",         CameraGamutId::kFGamutC},
        {"fgamut_c",         CameraGamutId::kFGamutC},
        {"f_gamut_c",        CameraGamutId::kFGamutC},
        {"f-log2 c",         CameraGamutId::kFGamutC},
        {"f-log2c",          CameraGamutId::kFGamutC},
        {"flog2c",           CameraGamutId::kFGamutC},
        {"f_log2_c",         CameraGamutId::kFGamutC},
        {"f_log2c",          CameraGamutId::kFGamutC},

        {"f-gamut",          CameraGamutId::kBt2020},
        {"f_gamut",          CameraGamutId::kBt2020},
        {"fgamut",           CameraGamutId::kBt2020},
        {"bt.2020",          CameraGamutId::kBt2020},
        {"bt2020",           CameraGamutId::kBt2020},
        {"bt_2020",          CameraGamutId::kBt2020},
        {"rec.2020",         CameraGamutId::kBt2020},
        {"rec2020",          CameraGamutId::kBt2020},
        {"rec_2020",         CameraGamutId::kBt2020},
        {"n-gamut",          CameraGamutId::kBt2020},
        {"ngamut",           CameraGamutId::kBt2020},

        {"arri wide gamut 4", CameraGamutId::kArriWideGamut4},
        {"arri_wide_gamut_4", CameraGamutId::kArriWideGamut4},
        {"awg4",              CameraGamutId::kArriWideGamut4},
        {"wide gamut 4",      CameraGamutId::kArriWideGamut4},

        {"arri wide gamut 3", CameraGamutId::kArriWideGamut3},
        {"arri_wide_gamut_3", CameraGamutId::kArriWideGamut3},
        {"awg3",              CameraGamutId::kArriWideGamut3},
        {"arri wide gamut",   CameraGamutId::kArriWideGamut3},
        {"awg",               CameraGamutId::kArriWideGamut3},

        {"d-gamut",          CameraGamutId::kDGamut},
        {"d_gamut",          CameraGamutId::kDGamut},
        {"dgamut",           CameraGamutId::kDGamut},
    };

    const GamutKeywordEntry* best = nullptr;
    size_t best_pos = std::string::npos;
    size_t best_len = 0u;
    for (const GamutKeywordEntry& entry : kCameraGamutTable) {
        const size_t pos = FindBoundedKeywordPos(header_and_name_lower, entry.keyword);
        if (pos == std::string::npos || pos > best_pos) {
            continue;
        }
        const size_t len = std::strlen(entry.keyword);
        if (pos < best_pos || len > best_len) {
            best = &entry;
            best_pos = pos;
            best_len = len;
        }
    }

    if (best != nullptr) {
        if (out_source != nullptr) {
            *out_source = GamutDetectSource::kExplicitKeyword;
        }
        return best->gamut_id;
    }

    const CameraGamutId assumed = DefaultCameraGamutForCurve(curve_id);
    if (assumed != CameraGamutId::kAutoOrUnknown) {
        if (out_source != nullptr) {
            *out_source = GamutDetectSource::kCurveDefaultAssumption;
        }
        return assumed;
    }

    if (out_source != nullptr) {
        *out_source = GamutDetectSource::kUnknownFallback;
    }
    return CameraGamutId::kAutoOrUnknown;
}

CameraGamutId ResolveBaseLutInputGamut(
    const ParsedCubeLut& base_lut,
    CameraGamutId override_gamut,
    GamutDetectSource* out_source) noexcept {
    if (override_gamut != CameraGamutId::kAutoOrUnknown) {
        if (out_source != nullptr) {
            *out_source = GamutDetectSource::kUserOverride;
        }
        return override_gamut;
    }
    if (base_lut.detected_input_gamut != CameraGamutId::kAutoOrUnknown) {
        if (out_source != nullptr) {
            *out_source = base_lut.detected_gamut_source;
        }
        return base_lut.detected_input_gamut;
    }
    const CameraGamutId assumed = DefaultCameraGamutForCurve(base_lut.detected_curve_id);
    if (assumed != CameraGamutId::kAutoOrUnknown) {
        if (out_source != nullptr) {
            *out_source = GamutDetectSource::kCurveDefaultAssumption;
        }
        return assumed;
    }
    if (out_source != nullptr) {
        *out_source = GamutDetectSource::kUnknownFallback;
    }
    return CameraGamutId::kVGamut;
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
