#include "cube_parser.h"

#include "cube_ascii_float.h"

#if LUT_COLOR_HAS_FLOAT_FROM_CHARS
#include <charconv>
#endif

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <limits>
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

using detail::TokenParseResult;

/// 比较忽略大小写的关键字（仅 ASCII）
bool TokenEqualsLower(const char* token, size_t len, const char* lower_keyword) noexcept {
    for (size_t i = 0u; i < len; ++i) {
        const char k = lower_keyword[i];
        if (k == '\0' || AsciiToLower(token[i]) != k) {
            return false;
        }
    }
    return lower_keyword[len] == '\0';
}

bool IsAsciiDigit(char c) noexcept {
    return c >= '0' && c <= '9';
}

bool IsNonFiniteAsciiToken(const char* begin, const char* end) noexcept {
    const size_t len = static_cast<size_t>(end - begin);
    if (TokenEqualsLower(begin, len, "inf") || TokenEqualsLower(begin, len, "infinity")) {
        return true;
    }
    if (len < 3u || !TokenEqualsLower(begin, 3u, "nan")) {
        return false;
    }
    if (len == 3u) {
        return true;
    }
    if (len < 5u || begin[3] != '(' || end[-1] != ')') {
        return false;
    }
    for (const char* p = begin + 4; p != end - 1; ++p) {
        const char c = AsciiToLower(*p);
        if (!IsAsciiDigit(c) && (c < 'a' || c > 'z') && c != '_') {
            return false;
        }
    }
    return true;
}

// 仅在近似值落在 float 舍入中点附近时，用十进制整数精确比较，避免二次舍入。
int CompareDecimalToMidpoint(const char* begin, const char* end, int magnitude, double midpoint) noexcept {
    int exp2 = 0;
    const double fraction = std::frexp(midpoint, &exp2);
    uint32_t mantissa = static_cast<uint32_t>(std::ldexp(fraction, 25));
    exp2 -= 25;
    while ((mantissa & 1u) == 0u) {
        mantissa >>= 1u;
        ++exp2;
    }

    // float32 中点的最小二进制指数为 -150，128 个十进制位可容纳 25 位尾数 × 5^150。
    uint8_t digits[128];
    int count = 0;
    for (; mantissa != 0u; mantissa /= 10u) {
        digits[count++] = static_cast<uint8_t>(mantissa % 10u);
    }
    const uint32_t factor = exp2 < 0 ? 5u : 2u;
    const int steps = exp2 < 0 ? -exp2 : exp2;
    for (int step = 0; step < steps; ++step) {
        uint32_t carry = 0u;
        for (int i = 0; i < count; ++i) {
            const uint32_t product = digits[i] * factor + carry;
            digits[i] = static_cast<uint8_t>(product % 10u);
            carry = product / 10u;
        }
        if (carry != 0u) {
            digits[count++] = static_cast<uint8_t>(carry);
        }
    }

    const int midpoint_magnitude = count - 1 + (exp2 < 0 ? exp2 : 0);
    if (magnitude != midpoint_magnitude) {
        return magnitude - midpoint_magnitude;
    }
    while (begin != end && (*begin == '0' || *begin == '.')) {
        ++begin;
    }
    for (; begin != end; ++begin) {
        if (*begin == '.') {
            continue;
        }
        const int expected_digit = count > 0 ? digits[--count] : 0;
        const int diff = (*begin - '0') - expected_digit;
        if (diff != 0) {
            return diff;
        }
    }
    while (count > 0) {
        if (digits[--count] != 0u) {
            return -1;
        }
    }
    return 0;
}

} // namespace

TokenParseResult detail::ParseAsciiFloatLocaleIndependent(
    const char* cursor, const char* end, float& out_value) noexcept {
    if (cursor == end || end - cursor >= 64) {
        return TokenParseResult::kBadToken;
    }
    const bool negative = *cursor == '-';
    if (negative || *cursor == '+') {
        ++cursor;
    }

    const char* digits_begin = cursor;
    uint64_t significand = 0u;
    int significant_digits = 0;
    int scale = 0;
    bool has_digit = false;
    bool after_point = false;
    while (cursor != end) {
        const char c = *cursor;
        if (c == '.' && !after_point) {
            after_point = true;
        } else if (IsAsciiDigit(c)) {
            has_digit = true;
            if (significant_digits < 19) {
                if (significand != 0u || c != '0') {
                    significand = significand * 10u + static_cast<uint64_t>(c - '0');
                    ++significant_digits;
                }
                scale -= after_point ? 1 : 0;
            } else {
                scale += after_point ? 0 : 1;
            }
        } else {
            break;
        }
        ++cursor;
    }
    if (!has_digit) {
        const bool special = !after_point && IsNonFiniteAsciiToken(cursor, end);
        return special ? TokenParseResult::kNotFinite : TokenParseResult::kBadToken;
    }

    const char* digits_end = cursor;
    if (cursor != end && AsciiToLower(*cursor) == 'e') {
        ++cursor;
        const bool negative_exp = cursor != end && *cursor == '-';
        if (cursor != end && (negative_exp || *cursor == '+')) {
            ++cursor;
        }
        if (cursor == end || !IsAsciiDigit(*cursor)) {
            return TokenParseResult::kBadToken;
        }
        int exponent = 0;
        do {
            if (exponent < 1000) {
                exponent = exponent * 10 + (*cursor - '0');
            }
            ++cursor;
        } while (cursor != end && IsAsciiDigit(*cursor));
        scale += negative_exp ? -exponent : exponent;
    }
    if (cursor != end) {
        return TokenParseResult::kBadToken;
    }
    if (significand == 0u) {
        out_value = negative ? -0.0f : 0.0f;
        return TokenParseResult::kOk;
    }
    const int magnitude = scale + significant_digits - 1;
    if (magnitude > 38 || magnitude < -46) {
        return TokenParseResult::kNotFinite;
    }

    constexpr double kPowersOfTen[] = {
        1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
        1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
    };
    const double mantissa = static_cast<double>(significand);
    const int abs_scale = scale < 0 ? -scale : scale;
    const double power = abs_scale <= 22 ? kPowersOfTen[abs_scale] : std::pow(10.0, abs_scale);
    const double value = scale < 0 ? mantissa / power : mantissa * power;
    constexpr double kFloatMax = std::numeric_limits<float>::max();
    constexpr uint32_t kInfinityBits = 0x7f800000u;
    float rounded = static_cast<float>(value <= kFloatMax ? value : kFloatMax);
    uint32_t bits = 0u;
    std::memcpy(&bits, &rounded, sizeof(bits));
    if (value != rounded) {
        const uint32_t lower_bits = value < rounded ? bits - 1u : bits;
        const uint32_t upper_bits = lower_bits + 1u;
        const uint32_t neighbour_bits = value < rounded ? lower_bits : upper_bits;
        float neighbour = 0.0f;
        std::memcpy(&neighbour, &neighbour_bits, sizeof(neighbour));
        const double neighbour_value = neighbour_bits == kInfinityBits ? 0x1p128 : neighbour;
        const double midpoint = (static_cast<double>(rounded) + neighbour_value) * 0.5;
        constexpr double kDoubleError = 8.0 * std::numeric_limits<double>::epsilon();
        if (std::fabs(value - midpoint) <= value * kDoubleError) {
            const int cmp = CompareDecimalToMidpoint(digits_begin, digits_end, magnitude, midpoint);
            bits = cmp < 0 || (cmp == 0 && (lower_bits & 1u) == 0u) ? lower_bits : upper_bits;
        } else if (upper_bits == kInfinityBits && value >= midpoint) {
            bits = kInfinityBits;
        }
    }
    if (bits == 0u || bits == kInfinityBits) {
        return TokenParseResult::kNotFinite;
    }
    std::memcpy(&rounded, &bits, sizeof(rounded));
    out_value = negative ? -rounded : rounded;
    return TokenParseResult::kOk;
}

namespace {

/**
 * @brief 解析单个数值 token（Locale 无关，零拷贝）
 */
TokenParseResult ParseFloatToken(const char* begin, const char* end, float& out_value) noexcept {
#if LUT_COLOR_HAS_FLOAT_FROM_CHARS
    const size_t len = static_cast<size_t>(end - begin);
    if (len == 0u || len >= 64u) {
        return TokenParseResult::kBadToken;
    }

    const char* cursor = begin;
    // std::from_chars 规范不允许前导 '+'，兼容带正号写法（如 +0.500000）
    if (*cursor == '+') {
        ++cursor;
        if (cursor == end || *cursor == '-' || *cursor == '+') {
            return TokenParseResult::kBadToken;
        }
    }

    // 显式拒绝十六进制字面量（如 0xFF / -0x1A）
    const char* hex_check = (*cursor == '-') ? (cursor + 1) : cursor;
    if (static_cast<size_t>(end - hex_check) >= 2u
        && hex_check[0] == '0' && (hex_check[1] == 'x' || hex_check[1] == 'X')) {
        return TokenParseResult::kBadToken;
    }

    float value = 0.0f;
    const std::from_chars_result res =
        std::from_chars(cursor, end, value, std::chars_format::general);
    if (res.ptr != end) {
        return TokenParseResult::kBadToken;
    }
    if (res.ec == std::errc::result_out_of_range) {
        // 超出 float 表示上界溢出的极大有限字面量（如 1e99）按非有限或异常 token 拦截
        return TokenParseResult::kNotFinite;
    }
    if (res.ec != std::errc()) {
        return TokenParseResult::kBadToken;
    }
    if (!std::isfinite(value)) {
        return TokenParseResult::kNotFinite;
    }
    out_value = value;
    return TokenParseResult::kOk;
#else
    return detail::ParseAsciiFloatLocaleIndependent(begin, end, out_value);
#endif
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

bool ParseInputRangeLine(const char* line_begin, const char* line_end,
                         Vec3f& out_min, Vec3f& out_max) noexcept {
    const char* token_starts[4];
    size_t token_lengths[4];
    const size_t count = SplitTokens(line_begin, line_end, token_starts, token_lengths, 4u);
    if (count != 3u) {
        return false;
    }
    float vmin = 0.0f;
    float vmax = 0.0f;
    if (ParseFloatToken(token_starts[1], token_starts[1] + token_lengths[1], vmin)
            != TokenParseResult::kOk
        || ParseFloatToken(token_starts[2], token_starts[2] + token_lengths[2], vmax)
            != TokenParseResult::kOk) {
        return false;
    }
    out_min = Vec3f(vmin, vmin, vmin);
    out_max = Vec3f(vmax, vmax, vmax);
    return true;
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
 * @brief 1D LUT 升维：官方布局单表 (M 行，每行 = 三条曲线在第 i 采样点的 RGB 输出)
 *        按通道展开为 33^3 网格（线性插值采样）
 */
void Expand1dTo3dGrid(const std::vector<Vec3f>& table,
                      uint32_t m, ParsedCubeLut& out_lut) noexcept {
    constexpr uint32_t kDim = kExpanded3dSize;
    const float m_minus_1 = static_cast<float>(m - 1u);
    const float dim_minus_1 = static_cast<float>(kDim - 1u);

    const auto sample_channel = [m, m_minus_1](float v0, float v1, float frac) noexcept -> float {
        return v0 * (1.0f - frac) + v1 * frac;
    };

    out_lut.grid.resize(static_cast<size_t>(kDim) * kDim * kDim);
    for (uint32_t ib = 0u; ib < kDim; ++ib) {
        for (uint32_t ig = 0u; ig < kDim; ++ig) {
            for (uint32_t ir = 0u; ir < kDim; ++ir) {
                // 三个通道各自的插值锚点（Red 轴最快变化的 .cube 网格语义）
                const float pos_r = (static_cast<float>(ir) / dim_minus_1) * m_minus_1;
                const float pos_g = (static_cast<float>(ig) / dim_minus_1) * m_minus_1;
                const float pos_b = (static_cast<float>(ib) / dim_minus_1) * m_minus_1;
                const uint32_t i0r = static_cast<uint32_t>(pos_r);
                const uint32_t i0g = static_cast<uint32_t>(pos_g);
                const uint32_t i0b = static_cast<uint32_t>(pos_b);
                const uint32_t i1r = (i0r + 1u < m) ? (i0r + 1u) : (m - 1u);
                const uint32_t i1g = (i0g + 1u < m) ? (i0g + 1u) : (m - 1u);
                const uint32_t i1b = (i0b + 1u < m) ? (i0b + 1u) : (m - 1u);
                const Vec3f& node_r0 = table[i0r];
                const Vec3f& node_r1 = table[i1r];
                const Vec3f& node_g0 = table[i0g];
                const Vec3f& node_g1 = table[i1g];
                const Vec3f& node_b0 = table[i0b];
                const Vec3f& node_b1 = table[i1b];
                const size_t idx = (static_cast<size_t>(ib) * kDim + ig) * kDim + ir;
                out_lut.grid[idx] = Vec3f(
                    sample_channel(node_r0.r, node_r1.r, pos_r - static_cast<float>(i0r)),
                    sample_channel(node_g0.g, node_g1.g, pos_g - static_cast<float>(i0g)),
                    sample_channel(node_b0.b, node_b1.b, pos_b - static_cast<float>(i0b)));
            }
        }
    }
    out_lut.dimension = kDim;
}

/**
 * @brief UTF-16 -> ASCII 兼容字节流转码（双端序；非 ASCII 码元映射为 '?'）
 * 奇数尾字节忽略；代理对不拆解（非 ASCII 一律 '?'），保证零崩溃且对规范内容零损耗
 */
void TranscodeUtf16(const char* data, size_t size, bool little_endian, std::string& out) noexcept {
    out.clear();
    out.reserve(size / 2u + 1u);
    const size_t unit_count = size / 2u;
    for (size_t i = 0u; i < unit_count; ++i) {
        const unsigned char b0 = static_cast<unsigned char>(data[i * 2u]);
        const unsigned char b1 = static_cast<unsigned char>(data[i * 2u + 1u]);
        const unsigned int unit = little_endian
            ? (static_cast<unsigned int>(b0) | (static_cast<unsigned int>(b1) << 8u))
            : (static_cast<unsigned int>(b1) | (static_cast<unsigned int>(b0) << 8u));
        out.push_back(unit <= 0x7Fu ? static_cast<char>(unit) : '?');
    }
}

/**
 * @brief 剥离起始处的控制噪声字节 (<0x20 或 0x7F)，容忍导出器头部杂散填充
 */
void StripLeadingControlNoise(std::string& s) noexcept {
    size_t lead = 0u;
    const size_t size = s.size();
    while (lead < size) {
        const unsigned char c = static_cast<unsigned char>(s[lead]);
        if (c < 0x20u || c == 0x7Fu) {
            ++lead;
        } else {
            break;
        }
    }
    if (lead > 0u) {
        s.erase(0u, lead);
    }
}

/**
 * @brief 编码归一化层（评审修复：不写死单一 BOM 跳过，按编码家族通用处理）
 *
 * 处理策略（按优先级）：
 *  1. UTF-8 BOM (EF BB BF)       -> 剥离前导，其余原样；
 *  2. UTF-16 BOM (FF FE / FE FF) -> 按端序全量转码为 ASCII 兼容字节流
 *     （.cube 规范内容为 ASCII；非 ASCII 码元映射为 '?'，头指纹层本就剥离高位字节，
 *      数值区不可能出现非 ASCII，故对合法内容零损耗、对恶意流零崩溃）；
 *  3. 无 BOM 启发式：首 64 字节内零字节呈奇/偶偏置 (>=8 个) -> 判定为无 BOM 的
 *     UTF-16 并按推断端序转码（覆盖异构工具导出）；否则视为 ASCII 兼容；
 *  4. 兜底：剥离起始控制噪声字节，容忍导出器头部杂散填充。
 *
 * @return true 表示 out 持有归一化副本；false 表示无需变换，直接使用原缓冲
 */
bool NormalizeEncoding(const std::string& in, std::string& out) noexcept {
    const char* data = in.data();
    const size_t size = in.size();

    // 1) UTF-8 BOM
    if (size >= 3u
        && static_cast<unsigned char>(data[0]) == 0xEFu
        && static_cast<unsigned char>(data[1]) == 0xBBu
        && static_cast<unsigned char>(data[2]) == 0xBFu) {
        out.assign(data + 3, size - 3u);
        StripLeadingControlNoise(out);
        return true;
    }

    // 2) UTF-16 BOM (LE: FF FE / BE: FE FF)
    bool bom_utf16_le = false;
    bool bom_utf16_be = false;
    if (size >= 2u) {
        bom_utf16_le = static_cast<unsigned char>(data[0]) == 0xFFu
                    && static_cast<unsigned char>(data[1]) == 0xFEu;
        bom_utf16_be = !bom_utf16_le
                    && static_cast<unsigned char>(data[0]) == 0xFEu
                    && static_cast<unsigned char>(data[1]) == 0xFFu;
    }
    if (bom_utf16_le || bom_utf16_be) {
        TranscodeUtf16(data + 2, size - 2u, bom_utf16_le, out);
        StripLeadingControlNoise(out);
        return true;
    }

    // 3) 无 BOM 启发式：零字节奇/偶偏置检测（UTF-16LE ASCII 零在高字节=奇偏移）
    const size_t scan_end = size < 64u ? size : 64u;
    size_t zero_even = 0u;
    size_t zero_odd = 0u;
    for (size_t i = 0u; i < scan_end; ++i) {
        if (data[i] == '\0') {
            if ((i & 1u) == 0u) {
                ++zero_even;
            } else {
                ++zero_odd;
            }
        }
    }
    const bool looks_utf16le = zero_odd >= 8u && zero_odd > zero_even;
    const bool looks_utf16be = zero_even >= 8u && zero_even > zero_odd;
    if (looks_utf16le || looks_utf16be) {
        TranscodeUtf16(data, size, looks_utf16le, out);
        StripLeadingControlNoise(out);
        return true;
    }

    // 4) ASCII 兼容直通 + 前导控制噪声剥离
    size_t lead = 0u;
    while (lead < size) {
        const unsigned char c = static_cast<unsigned char>(data[lead]);
        if (c < 0x20u || c == 0x7Fu) {
            ++lead;
        } else {
            break;
        }
    }
    if (lead > 0u) {
        out.assign(data + lead, size - lead);
        return true;
    }
    return false;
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
    f.y_vlog_pivot = luma(SampleLutTetrahedral(lut, Vec3f(kVlogMidGreyStd, kVlogMidGreyStd, kVlogMidGreyStd)));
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
    const bool reverse_marker = HasReverse709ToLogMarker(header_and_name_lower);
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
    if (buffer.size() > kMaxFileBytes) {
        return CubeParseStatus::kErrTooLarge;
    }

    // 编码归一化（BOM 家族 / UTF-16 转码 / 前导噪声），归一化失败安全
    std::string normalized_buffer;
    const std::string* active = &buffer;
    if (NormalizeEncoding(buffer, normalized_buffer)) {
        if (normalized_buffer.empty()) {
            return CubeParseStatus::kErrEmptyInput;
        }
        active = &normalized_buffer;
    }

    // 头指纹 = 文件名 + TITLE + 前 30 行注释，统一 ASCII 小写
    std::string header_lower;
    AppendLowerAscii(header_lower, file_name_hint.data(), file_name_hint.size());
    header_lower.push_back(' ');

    uint32_t lut3d_size = 0u;
    uint32_t lut1d_size = 0u;
    bool domain_min_seen = false;
    bool domain_max_seen = false;
    bool size_declared = false;

    // 1D 官方布局：M 行，每行 = 三条曲线第 i 采样点的 RGB 输出（单表存储）
    std::vector<Vec3f> table1d;
    std::vector<Vec3f> grid3d;
    uint32_t rows3d = 0u;
    uint32_t rows1d = 0u;
    uint32_t comment_line_count = 0u;
    CubeParseStatus failure = CubeParseStatus::kOk;

    const std::string& scan = *active;
    const size_t total = scan.size();
    size_t pos = 0u;
    while (pos < total && failure == CubeParseStatus::kOk) {
        size_t line_end = pos;
        while (line_end < total && scan[line_end] != '\r' && scan[line_end] != '\n') {
            ++line_end;
        }
        const char* line_begin = scan.data() + pos;
        const char* line_end_ptr = scan.data() + line_end;

        if (line_end < total && scan[line_end] == '\r' && line_end + 1u < total && scan[line_end + 1u] == '\n') {
            pos = line_end + 2u;
        } else {
            pos = line_end + 1u;
        }

        // 裁掉行尾空白与控制符
        while (line_end_ptr > line_begin
               && (line_end_ptr[-1] == '\r' || line_end_ptr[-1] == ' '
                   || line_end_ptr[-1] == '\t')) {
            --line_end_ptr;
        }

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
            if (lut1d_size > 0u) {
                failure = CubeParseStatus::kErrUnsupportedShaper;
                break;
            }
            float parsed = 0.0f;
            if (ParseFloatToken(token_starts[1], token_starts[1] + token_lengths[1], parsed)
                    != TokenParseResult::kOk
                || parsed < 2.0f || parsed > static_cast<float>(kMax3dSize)
                || parsed != std::floor(parsed)) {
                failure = CubeParseStatus::kErrSizeOutOfRange;
                break;
            }
            if (size_declared) {
                if (lut3d_size != static_cast<uint32_t>(parsed)) {
                    failure = CubeParseStatus::kErrBadToken;
                    break;
                }
                continue;
            }
            lut3d_size = static_cast<uint32_t>(parsed);
            size_declared = true;
            grid3d.reserve(static_cast<size_t>(lut3d_size) * lut3d_size * lut3d_size);
            continue;
        }
        if (TokenEqualsLower(token_starts[0], token_lengths[0], "lut_1d_size")
            && token_count >= 2u) {
            if (lut3d_size > 0u) {
                failure = CubeParseStatus::kErrUnsupportedShaper;
                break;
            }
            float parsed = 0.0f;
            if (ParseFloatToken(token_starts[1], token_starts[1] + token_lengths[1], parsed)
                    != TokenParseResult::kOk
                || parsed < 2.0f || parsed > static_cast<float>(kMax1dSize)
                || parsed != std::floor(parsed)) {
                failure = CubeParseStatus::kErrSizeOutOfRange;
                break;
            }
            if (size_declared) {
                if (lut1d_size != static_cast<uint32_t>(parsed)) {
                    failure = CubeParseStatus::kErrBadToken;
                    break;
                }
                continue;
            }
            lut1d_size = static_cast<uint32_t>(parsed);
            size_declared = true;
            table1d.reserve(lut1d_size);
            continue;
        }
        if (TokenEqualsLower(token_starts[0], token_lengths[0], "lut_3d_input_range")
            || TokenEqualsLower(token_starts[0], token_lengths[0], "lut_1d_input_range")) {
            Vec3f rmin;
            Vec3f rmax;
            if (!ParseInputRangeLine(line_begin, line_end_ptr, rmin, rmax)) {
                failure = CubeParseStatus::kErrBadToken;
                break;
            }
            out_lut.domain_min = rmin;
            out_lut.domain_max = rmax;
            domain_min_seen = true;
            domain_max_seen = true;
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

        // 数据行：3D 为 N^3 个三值行；1D 按官方规范同为 M 个三值行
        // （第 i 行 = 三条曲线在第 i 采样点的 R/G/B 输出）
        if (!size_declared) {
            // 数据先于尺寸声明：按残损文件处理，绝不猜测
            failure = CubeParseStatus::kErrMissingSize;
            break;
        }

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

        if (lut3d_size > 0u) {
            if (rows3d < lut3d_size * lut3d_size * lut3d_size) {
                grid3d.push_back(Vec3f(r, g, b));
            }
            // 超出 N^3 的多余行宽容忽略
            ++rows3d;
        } else {
            if (rows1d < lut1d_size) {
                table1d.push_back(Vec3f(r, g, b));
            }
            // 超出 M 的多余行宽容忽略
            ++rows1d;
        }
    }

    if (failure != CubeParseStatus::kOk) {
        out_lut = ParsedCubeLut();
        return failure;
    }

    if (!size_declared) {
        return (scan.find_first_not_of(" \t\r\n") == std::string::npos)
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
        if (rows1d < lut1d_size) {
            out_lut = ParsedCubeLut();
            return CubeParseStatus::kErrTruncated;
        }
        Expand1dTo3dGrid(table1d, lut1d_size, out_lut);
    }

    if (out_lut.dimension < 2u) {
        out_lut = ParsedCubeLut();
        return CubeParseStatus::kErrSizeOutOfRange;
    }

    // 【ISSUE-M1-05 契约】DOMAIN 解析完成后必须显式预计算倒数跨度，
    // 激活四面体查表热循环的零除法快路径（必须严格校验跨度为正，拒绝逆序与零跨度）
    if (domain_min_seen || domain_max_seen) {
        constexpr float kMinValidSpan = 1e-6f;
        if (!(out_lut.domain_max.r - out_lut.domain_min.r > kMinValidSpan)
            || !(out_lut.domain_max.g - out_lut.domain_min.g > kMinValidSpan)
            || !(out_lut.domain_max.b - out_lut.domain_min.b > kMinValidSpan)) {
            out_lut = ParsedCubeLut();
            return CubeParseStatus::kErrBadToken;
        }
        out_lut.UpdateDomainInvSpan();
    }

    out_lut.header_and_name_lower.swap(header_lower);
    out_lut.detected_role =
        ClassifyLutRole5Anchor(MeasureLutAnchors(out_lut), out_lut.header_and_name_lower);
    if (out_lut.detected_role == LutRoleType::kTechnicalBaseLog) {
        out_lut.detected_mid_grey_pivot = DetectLogLutMidGreyPivot(out_lut);
        if (!HasReverse709ToLogMarker(out_lut.header_and_name_lower)) {
            out_lut.detected_curve_id = DetectKnownLogCurveId(out_lut.header_and_name_lower);
            out_lut.detected_input_gamut = DetectCameraGamutId(
                out_lut.header_and_name_lower,
                out_lut.detected_curve_id,
                &out_lut.detected_gamut_source);
        }
    }
    out_lut.UpdateBakeSampling();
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
