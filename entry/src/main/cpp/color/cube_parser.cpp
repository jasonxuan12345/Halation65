#include "cube_parser.h"

#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstdio>
#include <fstream>
#include <vector>

#include "tetrahedral_ref.h"

namespace lut_engine::color {

namespace {

/// 安全读取上限：129^3 行 x ~64 字节/行已绰绰有余，防范解压炸弹式 OOM
constexpr size_t kMaxFileBytes = 256u * 1024u * 1024u;
/// 3D 合法尺寸上界（指导书规范 [2, 129]）
constexpr uint32_t kMax3dSize = 129u;
/// 1D 合法尺寸上界
constexpr uint32_t kMax1dSize = 65536u;
/// 头部指纹收录的注释行数上限
constexpr uint32_t kMaxHeaderCommentLines = 30u;
/// 等效升维目标：1D LUT 自动扩展为 33^3
constexpr uint32_t kExpanded3dSize = 33u;

const char* const kStatusText[] = {
    "ok",
    "empty input",
    "file io failure",
    "file too large",
    "missing LUT size declaration",
    "LUT size out of range",
    "malformed token",
    "non-finite value",
    "truncated data",
    "unsupported shaper section",
};

inline bool IsSpaceOrDelim(char c) noexcept {
    return c == ' ' || c == '\t' || c == ',' || c == '\r' || c == '\n';
}

inline char AsciiToLower(char c) noexcept {
    return (c >= 'A' && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
}

inline void AppendLowerAscii(std::string& dst, const char* src, size_t len) noexcept {
    for (size_t i = 0u; i < len; ++i) {
        const char c = src[i];
        if (static_cast<unsigned char>(c) < 0x80u) {
            dst.push_back(AsciiToLower(c));
        }
    }
}

/**
 * @brief token 解析三态结果（乱码与 NaN/Inf 需要区分错误码）
 */
enum class TokenParseResult : uint8_t {
    kOk = 0,
    kBadToken = 1,
    kNotFinite = 2,
};

/**
 * @brief 解析单个数值 token（strtof 严格全 token 消耗 + 十六进制拒绝 + 非有限值甄别）
 */
TokenParseResult ParseFloatToken(const char* begin, const char* end, float& out_value) noexcept {
    const size_t len = static_cast<size_t>(end - begin);
    if (len == 0u || len >= 64u) {
        return TokenParseResult::kBadToken;
    }
    char buf[64];
    for (size_t i = 0u; i < len; ++i) {
        buf[i] = begin[i];
    }
    buf[len] = '\0';

    // 拒绝十六进制字面量（strtof 会静默接受 0x1A）
    const char* cursor = buf;
    if (*cursor == '+' || *cursor == '-') {
        ++cursor;
    }
    if (cursor[0] == '0' && (cursor[1] == 'x' || cursor[1] == 'X')) {
        return TokenParseResult::kBadToken;
    }

    char* parse_end = nullptr;
    const float value = strtof(buf, &parse_end);
    if (parse_end == buf || *parse_end != '\0') {
        return TokenParseResult::kBadToken;
    }
    if (!std::isfinite(value)) {
        return TokenParseResult::kNotFinite;
    }
    out_value = value;
    return TokenParseResult::kOk;
}

/**
 * @brief 将一行拆分为最多 max_tokens 个 token（空格/制表/逗号为分隔符）
 * @return 实际 token 数量
 */
size_t SplitTokens(const char* begin, const char* end,
                   const char** token_starts, size_t* token_lengths, size_t max_tokens) noexcept {
    size_t count = 0u;
    const char* cursor = begin;
    while (cursor < end && count < max_tokens) {
        while (cursor < end && IsSpaceOrDelim(*cursor)) {
            ++cursor;
        }
        if (cursor >= end) {
            break;
        }
        const char* token_begin = cursor;
        while (cursor < end && !IsSpaceOrDelim(*cursor)) {
            ++cursor;
        }
        token_starts[count] = token_begin;
        token_lengths[count] = static_cast<size_t>(cursor - token_begin);
        ++count;
    }
    return count;
}

/// 比较忽略大小写的关键字前缀（仅 ASCII）
bool TokenEqualsLower(const char* token, size_t len, const char* lower_keyword) noexcept {
    size_t i = 0u;
    for (; i < len; ++i) {
        const char k = lower_keyword[i];
        if (k == '\0') {
            return false;
        }
        if (AsciiToLower(token[i]) != k) {
            return false;
        }
    }
    return lower_keyword[i] == '\0';
}

/**
 * @brief 解析 DOMAIN_MIN / DOMAIN_MAX 行（支持 1 值复制与 3 值两种写法）
 */
bool ParseDomainLine(const char* line_begin, const char* line_end, Vec3f& out_domain) noexcept {
    const char* token_starts[4];
    size_t token_lengths[4];
    const size_t count = SplitTokens(line_begin, line_end, token_starts, token_lengths, 4u);
    // token[0] 为关键字本身
    float v0 = 0.0f;
    float v1 = 0.0f;
    float v2 = 0.0f;
    if (count == 2u) {
        if (ParseFloatToken(token_starts[1], token_starts[1] + token_lengths[1], v0)
            != TokenParseResult::kOk) {
            return false;
        }
        v1 = v0;
        v2 = v0;
    } else if (count == 4u) {
        if (ParseFloatToken(token_starts[1], token_starts[1] + token_lengths[1], v0)
                != TokenParseResult::kOk
            || ParseFloatToken(token_starts[2], token_starts[2] + token_lengths[2], v1)
                != TokenParseResult::kOk
            || ParseFloatToken(token_starts[3], token_starts[3] + token_lengths[3], v2)
                != TokenParseResult::kOk) {
            return false;
        }
    } else {
        return false;
    }
    out_domain = Vec3f(v0, v1, v2);
    return true;
}

/**
 * @brief 1D LUT 升维：R/G/B 三条曲线按通道展开为 33^3 网格（线性插值采样）
 */
void Expand1dTo3dGrid(const std::vector<float>& table_r,
                      const std::vector<float>& table_g,
                      const std::vector<float>& table_b,
                      uint32_t m, ParsedCubeLut& out_lut) noexcept {
    constexpr uint32_t kDim = kExpanded3dSize;
    const float m_minus_1 = static_cast<float>(m - 1u);
    const float dim_minus_1 = static_cast<float>(kDim - 1u);

    const auto sample_curve = [m, m_minus_1](const std::vector<float>& table, float t) noexcept -> float {
        const float pos = t * m_minus_1;
        const uint32_t i0 = static_cast<uint32_t>(pos);
        const uint32_t i1 = (i0 + 1u < m) ? (i0 + 1u) : (m - 1u);
        const float frac = pos - static_cast<float>(i0);
        return table[i0] * (1.0f - frac) + table[i1] * frac;
    };

    out_lut.grid.resize(static_cast<size_t>(kDim) * kDim * kDim);
    for (uint32_t ib = 0u; ib < kDim; ++ib) {
        for (uint32_t ig = 0u; ig < kDim; ++ig) {
            for (uint32_t ir = 0u; ir < kDim; ++ir) {
                const size_t idx = (static_cast<size_t>(ib) * kDim + ig) * kDim + ir;
                out_lut.grid[idx] = Vec3f(
                    sample_curve(table_r, static_cast<float>(ir) / dim_minus_1),
                    sample_curve(table_g, static_cast<float>(ig) / dim_minus_1),
                    sample_curve(table_b, static_cast<float>(ib) / dim_minus_1));
            }
        }
    }
    out_lut.dimension = kDim;
}

} // namespace

const char* CubeParseStatusToString(CubeParseStatus status) noexcept {
    const int32_t idx = static_cast<int32_t>(status);
    constexpr int32_t kCount = static_cast<int32_t>(sizeof(kStatusText) / sizeof(kStatusText[0]));
    if (idx < 0 || idx >= kCount) {
        return "unknown status";
    }
    return kStatusText[idx];
}

LutAnchorFeatures MeasureLutAnchors(const ParsedCubeLut& lut) noexcept {
    LutAnchorFeatures f;
    if (lut.dimension < 2u) {
        return f;
    }

    const auto luma = [](const Vec3f& v) noexcept -> float {
        return 0.2126f * v.r + 0.7152f * v.g + 0.0722f * v.b;
    };
    const auto chroma_dist = [](const Vec3f& v, float y) noexcept -> float {
        const float dr = v.r - y;
        const float dg = v.g - y;
        const float db = v.b - y;
        return std::sqrt(dr * dr + dg * dg + db * db);
    };

    const Vec3f p_black = SampleLutTetrahedral(lut, Vec3f(0.0f, 0.0f, 0.0f));
    f.y_black_origin = luma(p_black);
    f.y_vlog_pivot = luma(SampleLutTetrahedral(lut, Vec3f(0.421f, 0.421f, 0.421f)));
    f.y_709_pivot = luma(SampleLutTetrahedral(lut, Vec3f(0.409f, 0.409f, 0.409f)));

    const float y_mid_lo = luma(SampleLutTetrahedral(lut, Vec3f(0.30f, 0.30f, 0.30f)));
    const float y_mid_hi = luma(SampleLutTetrahedral(lut, Vec3f(0.55f, 0.55f, 0.55f)));
    f.gain_mid = (y_mid_hi - y_mid_lo) / 0.25f;

    const float y_hi_lo = luma(SampleLutTetrahedral(lut, Vec3f(0.75f, 0.75f, 0.75f)));
    const float y_hi_hi = luma(SampleLutTetrahedral(lut, Vec3f(0.95f, 0.95f, 0.95f)));
    f.gain_highlight = (y_hi_hi - y_hi_lo) / 0.20f;

    // 锚 5: 50% 饱和度色度扩张率（R/G/B 三个方向的均值，距中性灰轴欧氏距离之比）
    const Vec3f chroma_queries[3] = {
        Vec3f(0.55f, 0.35f, 0.35f),
        Vec3f(0.35f, 0.55f, 0.35f),
        Vec3f(0.35f, 0.35f, 0.55f),
    };
    float ratio_sum = 0.0f;
    uint32_t valid_count = 0u;
    for (const Vec3f& q : chroma_queries) {
        const float y_in = luma(q);
        const float chroma_in = chroma_dist(q, y_in);
        if (chroma_in < 1e-6f) {
            continue;
        }
        const Vec3f out = SampleLutTetrahedral(lut, q);
        const float y_out = luma(out);
        const float chroma_out = chroma_dist(out, y_out);
        ratio_sum += chroma_out / chroma_in;
        ++valid_count;
    }
    f.chroma_expansion = (valid_count > 0u) ? (ratio_sum / static_cast<float>(valid_count)) : 1.0f;
    return f;
}

LutRoleType ClassifyLutRole5Anchor(
    const LutAnchorFeatures& features, const std::string& header_and_name_lower) noexcept {
    // 一级判决：官方 Log 关键词命中且无 "709 to " 逆向标识
    const bool keyword_hit = HeaderContainsKnownLogKeyword(header_and_name_lower);
    const bool reverse_marker = header_and_name_lower.find("709 to ") != std::string::npos;
    if (keyword_hit && !reverse_marker) {
        return LutRoleType::kTechnicalBaseLog;
    }
    // 二级判决：三特征联合（中间调强拉开 + 高光软肩强滚降 + 色域显著扩张）
    if (features.gain_mid > 1.45f && features.gain_highlight < 0.65f
        && features.chroma_expansion > 1.25f) {
        return LutRoleType::kTechnicalBaseLog;
    }
    return LutRoleType::kCreativeLook709;
}

CubeParseStatus ParseCubeFromBuffer(
    const std::string& buffer, const std::string& file_name_hint, ParsedCubeLut& out_lut) noexcept {
    // 失败安全：入口先置无效态
    out_lut = ParsedCubeLut();

    if (buffer.empty()) {
        return CubeParseStatus::kErrEmptyInput;
    }

    // 头指纹 = 文件名 + TITLE + 前 30 行注释，统一 ASCII 小写
    std::string header_lower;
    AppendLowerAscii(header_lower, file_name_hint.data(), file_name_hint.size());

    uint32_t lut3d_size = 0u;
    uint32_t lut1d_size = 0u;
    bool domain_min_seen = false;
    bool domain_max_seen = false;
    bool size_declared = false;

    std::vector<float> table1d[3];
    std::vector<Vec3f> grid3d;
    uint32_t rows3d = 0u;
    uint32_t rows1d = 0u;
    uint32_t comment_line_count = 0u;
    CubeParseStatus failure = CubeParseStatus::kOk;

    const size_t total = buffer.size();
    size_t pos = 0u;
    while (pos <= total && failure == CubeParseStatus::kOk) {
        if (pos == total) {
            break;
        }
        size_t line_end = buffer.find('\n', pos);
        if (line_end == std::string::npos) {
            line_end = total;
        }
        // 裁掉行尾 \r（Windows CRLF 兼容）
        const char* line_begin = buffer.data() + pos;
        const char* line_end_ptr = buffer.data() + line_end;
        while (line_end_ptr > line_begin
               && (line_end_ptr[-1] == '\r' || line_end_ptr[-1] == ' '
                   || line_end_ptr[-1] == '\t')) {
            --line_end_ptr;
        }

        pos = line_end + 1u;

        // 跳过空行
        const char* trimmed = line_begin;
        while (trimmed < line_end_ptr && IsSpaceOrDelim(*trimmed)) {
            ++trimmed;
        }
        if (trimmed >= line_end_ptr) {
            continue;
        }

        // 注释行：前 30 行收录进头指纹
        if (*trimmed == '#') {
            if (comment_line_count < kMaxHeaderCommentLines) {
                AppendLowerAscii(header_lower, trimmed + 1,
                                 static_cast<size_t>(line_end_ptr - (trimmed + 1)));
                header_lower.push_back(' ');
            }
            ++comment_line_count;
            continue;
        }

        const char* token_starts[8];
        size_t token_lengths[8];
        const size_t token_count =
            SplitTokens(line_begin, line_end_ptr, token_starts, token_lengths, 8u);
        if (token_count == 0u) {
            continue;
        }

        // 关键字行（大小写不敏感、乱序兼容）
        if (TokenEqualsLower(token_starts[0], token_lengths[0], "title")) {
            // TITLE "内容" 或 TITLE 内容
            const char* rest = token_starts[0] + token_lengths[0];
            while (rest < line_end_ptr && (*rest == ' ' || *rest == '\t')) {
                ++rest;
            }
            if (rest < line_end_ptr && *rest == '"') {
                ++rest;
                const char* close = rest;
                while (close < line_end_ptr && *close != '"') {
                    ++close;
                }
                AppendLowerAscii(header_lower, rest, static_cast<size_t>(close - rest));
            } else if (rest < line_end_ptr) {
                AppendLowerAscii(header_lower, rest, static_cast<size_t>(line_end_ptr - rest));
            }
            header_lower.push_back(' ');
            continue;
        }
        if (TokenEqualsLower(token_starts[0], token_lengths[0], "lut_3d_size")
            && token_count >= 2u) {
            if (size_declared) {
                continue; // 宽容处理重复声明，保留首个
            }
            float parsed = 0.0f;
            if (ParseFloatToken(token_starts[1], token_starts[1] + token_lengths[1], parsed)
                    != TokenParseResult::kOk
                || parsed < 2.0f || parsed > static_cast<float>(kMax3dSize)
                || parsed != std::floor(parsed)) {
                failure = CubeParseStatus::kErrSizeOutOfRange;
                break;
            }
            lut3d_size = static_cast<uint32_t>(parsed);
            size_declared = true;
            grid3d.reserve(static_cast<size_t>(lut3d_size) * lut3d_size * lut3d_size);
            continue;
        }
        if (TokenEqualsLower(token_starts[0], token_lengths[0], "lut_1d_size")
            && token_count >= 2u) {
            if (size_declared) {
                continue;
            }
            float parsed = 0.0f;
            if (ParseFloatToken(token_starts[1], token_starts[1] + token_lengths[1], parsed)
                    != TokenParseResult::kOk
                || parsed < 2.0f || parsed > static_cast<float>(kMax1dSize)
                || parsed != std::floor(parsed)) {
                failure = CubeParseStatus::kErrSizeOutOfRange;
                break;
            }
            lut1d_size = static_cast<uint32_t>(parsed);
            size_declared = true;
            table1d[0].reserve(lut1d_size);
            table1d[1].reserve(lut1d_size);
            table1d[2].reserve(lut1d_size);
            continue;
        }
        if (TokenEqualsLower(token_starts[0], token_lengths[0], "lut_3d_input_size")
            || TokenEqualsLower(token_starts[0], token_lengths[0], "lut_1d_input_size")) {
            failure = CubeParseStatus::kErrUnsupportedShaper;
            break;
        }
        if (TokenEqualsLower(token_starts[0], token_lengths[0], "domain_min")) {
            Vec3f parsed_domain;
            if (!ParseDomainLine(line_begin, line_end_ptr, parsed_domain)) {
                failure = CubeParseStatus::kErrBadToken;
                break;
            }
            out_lut.domain_min = parsed_domain;
            domain_min_seen = true;
            continue;
        }
        if (TokenEqualsLower(token_starts[0], token_lengths[0], "domain_max")) {
            Vec3f parsed_domain;
            if (!ParseDomainLine(line_begin, line_end_ptr, parsed_domain)) {
                failure = CubeParseStatus::kErrBadToken;
                break;
            }
            out_lut.domain_max = parsed_domain;
            domain_max_seen = true;
            continue;
        }

        // 数据行：按 3D（三值行）与 1D（单值行）分别解析
        if (!size_declared) {
            // 数据先于尺寸声明：按残损文件处理，绝不猜测
            failure = CubeParseStatus::kErrMissingSize;
            break;
        }

        if (lut3d_size > 0u) {
            float r = 0.0f;
            float g = 0.0f;
            float b = 0.0f;
            if (token_count < 3u) {
                failure = CubeParseStatus::kErrBadToken;
                break;
            }
            const TokenParseResult rr =
                ParseFloatToken(token_starts[0], token_starts[0] + token_lengths[0], r);
            const TokenParseResult rg =
                ParseFloatToken(token_starts[1], token_starts[1] + token_lengths[1], g);
            const TokenParseResult rb =
                ParseFloatToken(token_starts[2], token_starts[2] + token_lengths[2], b);
            // NaN/Inf 优先于乱码错误码（验收语义区分）
            if (rr == TokenParseResult::kNotFinite || rg == TokenParseResult::kNotFinite
                || rb == TokenParseResult::kNotFinite) {
                failure = CubeParseStatus::kErrNotFinite;
                break;
            }
            if (rr == TokenParseResult::kBadToken || rg == TokenParseResult::kBadToken
                || rb == TokenParseResult::kBadToken) {
                failure = CubeParseStatus::kErrBadToken;
                break;
            }
            if (rows3d < lut3d_size * lut3d_size * lut3d_size) {
                grid3d.push_back(Vec3f(r, g, b));
            }
            // 超出 N^3 的多余行宽容忽略
            ++rows3d;
        } else {
            float v = 0.0f;
            if (token_count < 1u) {
                failure = CubeParseStatus::kErrBadToken;
                break;
            }
            const TokenParseResult rv =
                ParseFloatToken(token_starts[0], token_starts[0] + token_lengths[0], v);
            if (rv == TokenParseResult::kNotFinite) {
                failure = CubeParseStatus::kErrNotFinite;
                break;
            }
            if (rv == TokenParseResult::kBadToken) {
                failure = CubeParseStatus::kErrBadToken;
                break;
            }
            const uint32_t table_idx = rows1d / lut1d_size;
            if (table_idx < 3u && rows1d < lut1d_size * 3u) {
                table1d[table_idx].push_back(v);
            }
            ++rows1d;
        }
    }

    if (failure != CubeParseStatus::kOk) {
        out_lut = ParsedCubeLut();
        return failure;
    }

    if (!size_declared) {
        return (buffer.find_first_not_of(" \t\r\n") == std::string::npos)
            ? CubeParseStatus::kErrEmptyInput
            : CubeParseStatus::kErrMissingSize;
    }

    if (lut3d_size > 0u) {
        if (rows3d < lut3d_size * lut3d_size * lut3d_size) {
            out_lut = ParsedCubeLut();
            return CubeParseStatus::kErrTruncated;
        }
        out_lut.dimension = lut3d_size;
        out_lut.grid.swap(grid3d);
    } else {
        if (rows1d < lut1d_size * 3u) {
            out_lut = ParsedCubeLut();
            return CubeParseStatus::kErrTruncated;
        }
        Expand1dTo3dGrid(table1d[0], table1d[1], table1d[2], lut1d_size, out_lut);
    }

    if (out_lut.dimension < 2u) {
        out_lut = ParsedCubeLut();
        return CubeParseStatus::kErrSizeOutOfRange;
    }

    // 【ISSUE-M1-05 契约】DOMAIN 解析完成后必须显式预计算倒数跨度，
    // 激活四面体查表热循环的零除法快路径
    if (domain_min_seen || domain_max_seen) {
        out_lut.UpdateDomainInvSpan();
    }

    out_lut.header_and_name_lower.swap(header_lower);
    out_lut.detected_role =
        ClassifyLutRole5Anchor(MeasureLutAnchors(out_lut), out_lut.header_and_name_lower);
    out_lut.detected_mid_grey_pivot = DetectLogLutMidGreyPivot(out_lut);
    return CubeParseStatus::kOk;
}

CubeParseStatus ParseCubeFromFile(const std::string& path, ParsedCubeLut& out_lut) noexcept {
    out_lut = ParsedCubeLut();

    std::ifstream file(path, std::ios::binary);
    if (!file.is_open()) {
        return CubeParseStatus::kErrFileIo;
    }
    std::string buffer;
    file.seekg(0, std::ios::end);
    const std::streamoff length = file.tellg();
    if (length < 0) {
        return CubeParseStatus::kErrFileIo;
    }
    if (static_cast<uint64_t>(length) > static_cast<uint64_t>(kMaxFileBytes)) {
        return CubeParseStatus::kErrTooLarge;
    }
    buffer.resize(static_cast<size_t>(length));
    file.seekg(0, std::ios::beg);
    if (length > 0) {
        file.read(&buffer[0], length);
        if (file.gcount() != length) {
            return CubeParseStatus::kErrFileIo;
        }
    }

    // 提取文件名（兼容 '/' 与 '\\' 分隔）
    size_t name_pos = path.find_last_of("/\\");
    name_pos = (name_pos == std::string::npos) ? 0u : (name_pos + 1u);
    return ParseCubeFromBuffer(buffer, path.substr(name_pos), out_lut);
}

} // namespace lut_engine::color
