#pragma once

#include <cstdint>

// 旧版 libc++ 可能只有整数重载。libstdc++ 还需检查主版本，避免旧分支的维护日期误命中。
#if !defined(_LIBCPP_VERSION) \
    && ((defined(_MSC_VER) && _MSC_VER >= 1924) \
        || (defined(_GLIBCXX_RELEASE) && _GLIBCXX_RELEASE >= 11 \
            && defined(__GLIBCXX__) && __GLIBCXX__ >= 20210427))
#define LUT_COLOR_HAS_FLOAT_FROM_CHARS 1
#else
#define LUT_COLOR_HAS_FLOAT_FROM_CHARS 0
#endif

namespace lut_engine::color::detail {

enum class TokenParseResult : uint8_t {
    kOk,
    kBadToken,
    kNotFinite,
};

/// 解析单个 ASCII 数值 token，供 .cube 解析和两种转换实现的对比测试使用。
TokenParseResult ParseAsciiFloatLocaleIndependent(
    const char* cursor, const char* end, float& out_value) noexcept;

} // namespace lut_engine::color::detail
