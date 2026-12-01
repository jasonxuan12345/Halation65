#define _CRT_SECURE_NO_WARNINGS
/**
 * @file test_cube_5anchor_sniffer.cpp
 * @brief M1 Step 2 验收压测 (ISSUE: 单步验收标准 1/2)：
 *  1. 20+ 款合成 .cube 语料（10 大品牌标准还原 LUT / 抬黑褪色胶片 709 LUT /
 *     对比度微调 709 LUT / 逆向 709-to-Log 标识）分类准确率 100%；
 *  2. 6+ 款恶意畸形 .cube（空文件 / 超大尺寸 / 半截断 / NaN 污染 / 乱码 /
 *     shaper 段 / 数据先于尺寸）零崩溃并返回正确错误码；
 *  3. CRLF 兼容、乱序关键字、TITLE/注释头指纹、1D 升维、非标准 Domain。
 *
 * 语料曲线族（合成真实 Log 还原 LUT 的坡度特征）：
 *   s(x) = s0 + A*exp(-((x-pivot)/w)^2)，f(x) = ∫s dx 归一化，
 *   使中间调斜率峰精确位于 x = pivot（与真机 LUT 的"中灰最陡"物理特征一致）。
 */
#include "cube_parser.h"
#include "cube_ascii_float.h"
#include "tetrahedral_ref.h"

#if LUT_COLOR_HAS_FLOAT_FROM_CHARS
#include <charconv>
#endif

#include <clocale>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {

using lut_engine::color::ClassifyLutRole5Anchor;
using lut_engine::color::CubeParseStatus;
using lut_engine::color::CubeParseStatusToString;
using lut_engine::color::LutAnchorFeatures;
using lut_engine::color::LutRoleType;
using lut_engine::color::MeasureLutAnchors;
using lut_engine::color::ParseCubeFromBuffer;
using lut_engine::color::ParseCubeFromFile;
using lut_engine::color::ParsedCubeLut;
using lut_engine::color::SampleLutTetrahedral;
using lut_engine::color::Vec3f;

int g_failed_checks = 0;

void Check(bool passed, const char* label) {
    std::printf("  [%s] %s\n", passed ? "PASS" : "FAIL", label);
    if (!passed) {
        g_failed_checks++;
    }
}

void CheckMsg(bool passed, const char* label, const char* detail) {
    std::printf("  [%s] %s (%s)\n", passed ? "PASS" : "FAIL", label, detail);
    if (!passed) {
        g_failed_checks++;
    }
}

// ---------------------------------------------------------------------------
// 合成曲线族
// ---------------------------------------------------------------------------

/// 通道级标量曲线（对 R/G/B 各自独立施加）
using CurveFn = float (*)(float);

/// 网格级函数（跨通道，可做去饱和/染色/色度扩张）
using GridFn = Vec3f (*)(const Vec3f&);

/// 通道级：Log 还原 LUT 坡度族 —— 中间调斜率峰精确位于 pivot
class LogRenderCurve {
public:
    LogRenderCurve(float pivot, float base_slope, float boost, float width)
        : pivot_(pivot), s0_(base_slope), a_(boost), w_(width),
          k_(boost * width * 1.7724539f * 0.5f) {}

    float operator()(float x) const noexcept {
        // F(x) = s0*x + K*erf((x-p)/w)，f = (F(x) - F(0)) / (F(1) - F(0))
        const float f0 = F(0.0f);
        const float f1 = F(1.0f);
        return (F(x) - f0) / (f1 - f0);
    }

private:
    float F(float x) const noexcept {
        return s0_ * x + k_ * std::erf((x - pivot_) / w_);
    }
    float pivot_;
    float s0_;
    float a_;
    float w_;
    float k_;
};

/// 抬黑褪色胶片 709（Y0 > 0.03，G_mid ≈ 1，R_chroma ≈ 1）
float CurveFadedLift(float x) noexcept {
    return 0.06f + 0.86f * x;
}

/// 对比度微调 709（G_mid ≈ 1.28，不足 1.45 判据）
float CurveContrastS(float x) noexcept {
    const float smooth = x * x * (3.0f - 2.0f * x);
    return 0.45f * x + 0.55f * smooth;
}

/// 跨通道：漂白旁路（50% 去饱和 + 1.4 对比；色度收缩 -> R_chroma 不达标，判创意）
Vec3f GridBleachBypass(const Vec3f& c) noexcept {
    const float y = 0.2126f * c.r + 0.7152f * c.g + 0.0722f * c.b;
    Vec3f desat(
        y + (c.r - y) * 0.5f, y + (c.g - y) * 0.5f, y + (c.b - y) * 0.5f);
    desat.r = 0.5f + 1.4f * (desat.r - 0.5f);
    desat.g = 0.5f + 1.4f * (desat.g - 0.5f);
    desat.b = 0.5f + 1.4f * (desat.b - 0.5f);
    desat.r = desat.r < 0.0f ? 0.0f : (desat.r > 1.0f ? 1.0f : desat.r);
    desat.g = desat.g < 0.0f ? 0.0f : (desat.g > 1.0f ? 1.0f : desat.g);
    desat.b = desat.b < 0.0f ? 0.0f : (desat.b > 1.0f ? 1.0f : desat.b);
    return desat;
}

/// 黑位碾压硬调
float CurveCrushNoir(float x) noexcept {
    return std::pow(x, 1.8f);
}

/// 跨通道：中性去饱和黑白
Vec3f GridMonoBw(const Vec3f& c) noexcept {
    const float y = 0.2126f * c.r + 0.7152f * c.g + 0.0722f * c.b;
    return Vec3f(y, y, y);
}

/// 跨通道：青橙调（轻对比 + 色相偏移，中灰增益温和）
Vec3f GridTealOrange(const Vec3f& c) noexcept {
    const float lobe = c.r * (1.0f - c.r) * 4.0f; // 中间调瓣形权重
    const float y = 0.2126f * c.r + 0.7152f * c.g + 0.0722f * c.b;
    const float sat_boost = 1.15f;
    Vec3f out(
        y + (c.r - y) * sat_boost - 0.035f * lobe,
        y + (c.g - y) * sat_boost,
        y + (c.b - y) * sat_boost + 0.045f * lobe);
    out.r = out.r < 0.0f ? 0.0f : (out.r > 1.0f ? 1.0f : out.r);
    out.g = out.g < 0.0f ? 0.0f : (out.g > 1.0f ? 1.0f : out.g);
    out.b = out.b < 0.0f ? 0.0f : (out.b > 1.0f ? 1.0f : out.b);
    return out;
}

/// 跨通道：暖褐 sepia 染色
Vec3f GridSepia(const Vec3f& c) noexcept {
    const float y = 0.2126f * c.r + 0.7152f * c.g + 0.0722f * c.b;
    return Vec3f(y * 1.07f + 0.02f, y * 0.98f, y * 0.83f + 0.015f);
}

/// 跨通道：柔和饱和度 +120%（不足 1.25 判据）
Vec3f GridSat120(const Vec3f& c) noexcept {
    const float y = 0.2126f * c.r + 0.7152f * c.g + 0.0722f * c.b;
    return Vec3f(y + (c.r - y) * 1.20f, y + (c.g - y) * 1.20f, y + (c.b - y) * 1.20f);
}

/// 跨通道：交叉冲洗 140%（色度过判据但中灰平坦 -> AND 判决仍为创意）
Vec3f GridCrossProcess140(const Vec3f& c) noexcept {
    const float y = 0.2126f * c.r + 0.7152f * c.g + 0.0722f * c.b;
    return Vec3f(y + (c.r - y) * 1.40f, y + (c.g - y) * 1.40f, y + (c.b - y) * 1.40f);
}

/// 通道级包装（模板化以同时接受函数指针与仿函数曲线）
template <typename CurveT>
Vec3f WrapChannel(const CurveT& fn, const Vec3f& c) noexcept {
    return Vec3f(fn(c.r), fn(c.g), fn(c.b));
}

float CurveIdentity(float x) noexcept {
    return x;
}

/// 从网格函数构建 ParsedCubeLut（Red 最快变化）
ParsedCubeLut BuildLut(uint32_t n, GridFn fn) {
    ParsedCubeLut lut;
    lut.dimension = n;
    lut.grid.resize(static_cast<size_t>(n) * n * n);
    const float max_idx = static_cast<float>(n - 1u);
    for (uint32_t ib = 0u; ib < n; ++ib) {
        for (uint32_t ig = 0u; ig < n; ++ig) {
            for (uint32_t ir = 0u; ir < n; ++ir) {
                const Vec3f coord(
                    static_cast<float>(ir) / max_idx,
                    static_cast<float>(ig) / max_idx,
                    static_cast<float>(ib) / max_idx);
                lut.grid[(static_cast<size_t>(ib) * n + ig) * n + ir] = fn(coord);
            }
        }
    }
    return lut;
}

// ---------------------------------------------------------------------------
// .cube 文本合成（默认全程 CRLF，验证 Windows 兼容）
// ---------------------------------------------------------------------------

struct CubeTextOptions {
    const char* title = "";
    const char* comment = "";
    const char* domain_min_line = "";
    const char* domain_max_line = "";
    bool crlf = true;
};

std::string MakeCubeText(uint32_t n, GridFn fn, const CubeTextOptions& opt) {
    const char* eol = opt.crlf ? "\r\n" : "\n";
    std::string text;
    char row[96];
    if (opt.comment[0] != '\0') {
        text += "# ";
        text += opt.comment;
        text += eol;
    }
    if (opt.title[0] != '\0') {
        text += "TITLE \"";
        text += opt.title;
        text += "\"";
        text += eol;
    }
    // 乱序兼容验证：Domain 行置于尺寸声明之前
    if (opt.domain_min_line[0] != '\0') {
        text += opt.domain_min_line;
        text += eol;
    }
    if (opt.domain_max_line[0] != '\0') {
        text += opt.domain_max_line;
        text += eol;
    }
    std::snprintf(row, sizeof(row), "LUT_3D_SIZE %u%s", static_cast<unsigned>(n), eol);
    text += row;

    const float max_idx = static_cast<float>(n - 1u);
    for (uint32_t ib = 0u; ib < n; ++ib) {
        for (uint32_t ig = 0u; ig < n; ++ig) {
            for (uint32_t ir = 0u; ir < n; ++ir) {
                const Vec3f coord(
                    static_cast<float>(ir) / max_idx,
                    static_cast<float>(ig) / max_idx,
                    static_cast<float>(ib) / max_idx);
                const Vec3f v = fn(coord);
                std::snprintf(row, sizeof(row), "%.6f %.6f %.6f%s",
                              static_cast<double>(v.r), static_cast<double>(v.g),
                              static_cast<double>(v.b), eol);
                text += row;
            }
        }
    }
    return text;
}

/// 解析并返回结果状态
CubeParseStatus ParseText(const std::string& text, const char* file_name,
                          ParsedCubeLut& lut) noexcept {
    return ParseCubeFromBuffer(text, file_name, lut);
}

} // namespace

int main() {
    std::printf("=== Halation65 M1 Step 2 Acceptance: cube 5-anchor sniffer ===\n\n");

    // ---------------------------------------------------------------
    // [Gate 1] 22 款合成语料分类准确率 100%
    // ---------------------------------------------------------------
    std::printf("[Gate 1] 22-cube corpus classification accuracy\n");
    {
        struct CorpusItem {
            const char* file_name;
            GridFn grid_fn;
            LutRoleType expected_role;
            float expected_pivot; // <0 表示不校验（Level 2 自由探测）
        };

        // 10 大官方品牌（关键词命中 -> Technical + 表内精确 pivot）
        const CorpusItem corpus[] = {
            {"Panasonic_V-Log_VGamut_Base.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.4233f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.4233f},
            {"Sony_SLog3_SGamut3Cine.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.4106f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.4106f},
            {"Sony_SLog2_Legacy.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.3395f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.3395f},
            {"Fujifilm_FLog2_WhiteClip.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.3910f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.3910f},
            {"Fuji_FLog_Standard.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.4593f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.4593f},
            {"ARRI_LogC4_Alexa35.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.2784f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.2784f},
            {"ARRI_LogC3_AlexaMini.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.3910f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.3910f},
            {"AppleLog_iPhone_Academy.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.4883f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.4883f},
            {"DJI_DLog_Mavic3.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.3988f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.3988f},
            {"Nikon_NLog_Z9.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.3637f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.3637f},
            // 无名技术 LUT（三特征联合判决路径；pivot 走 Level 2 自由探测）
            {"archive_transfer_curve.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.4233f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, -1.0f},
            // 创意 Look 组
            {"FadedKodak_LiftedBlacks.cube",
             [](const Vec3f& c) noexcept { return WrapChannel(CurveFadedLift, c); },
             LutRoleType::kCreativeLook709, -1.0f},
            {"CineContrast_Punch709.cube",
             [](const Vec3f& c) noexcept { return WrapChannel(CurveContrastS, c); },
             LutRoleType::kCreativeLook709, -1.0f},
            {"TealOrange_Blockbuster.cube", GridTealOrange,
             LutRoleType::kCreativeLook709, -1.0f},
            {"VintageSepia_Warm.cube", GridSepia,
             LutRoleType::kCreativeLook709, -1.0f},
            {"BleachBypass_HighContrast.cube", GridBleachBypass,
             LutRoleType::kCreativeLook709, -1.0f},
            {"MonoBW_Ortho.cube", GridMonoBw,
             LutRoleType::kCreativeLook709, -1.0f},
            {"SoftSat_Lift120.cube", GridSat120,
             LutRoleType::kCreativeLook709, -1.0f},
            // 逆向标识：关键词 "vlog" 被 "709 to " 否决；曲线为抬黑褪色（特征不达标）-> 创意
            {"rec709 to vlog reverse.cube",
             [](const Vec3f& c) noexcept { return WrapChannel(CurveFadedLift, c); },
             LutRoleType::kCreativeLook709, -1.0f},
            {"Print2383_FilmEmulation.cube",
             [](const Vec3f& c) noexcept { return WrapChannel(CurveFadedLift, c); },
             LutRoleType::kCreativeLook709, -1.0f},
            {"CrushBlack_Noir.cube",
             [](const Vec3f& c) noexcept { return WrapChannel(CurveCrushNoir, c); },
             LutRoleType::kCreativeLook709, -1.0f},
            {"cross_process_chroma140.cube", GridCrossProcess140,
             LutRoleType::kCreativeLook709, -1.0f},
        };

        uint32_t correct = 0u;
        for (const CorpusItem& item : corpus) {
            ParsedCubeLut lut;
            const CubeTextOptions opt;
            const std::string text = MakeCubeText(33u, item.grid_fn, opt);
            const CubeParseStatus st = ParseText(text, item.file_name, lut);
            if (st != CubeParseStatus::kOk) {
                char detail[128];
                std::snprintf(detail, sizeof(detail), "%s -> %s", item.file_name,
                              CubeParseStatusToString(st));
                CheckMsg(false, "parse corpus cube", detail);
                continue;
            }
            const bool role_ok = (lut.detected_role == item.expected_role);
            bool pivot_ok = true;
            if (item.expected_pivot > 0.0f) {
                pivot_ok = std::fabs(lut.detected_mid_grey_pivot - item.expected_pivot) < 1e-6f;
            }
            if (role_ok && pivot_ok) {
                ++correct;
            } else {
                char detail[160];
                std::snprintf(detail, sizeof(detail),
                              "%s: role=%d want=%d pivot=%.4f want=%.4f",
                              item.file_name, static_cast<int>(lut.detected_role),
                              static_cast<int>(item.expected_role),
                              static_cast<double>(lut.detected_mid_grey_pivot),
                              static_cast<double>(item.expected_pivot));
                CheckMsg(false, "corpus classification", detail);
            }
        }
        char detail[64];
        std::snprintf(detail, sizeof(detail), "%u/22 correct", static_cast<unsigned>(correct));
        CheckMsg(correct == 22u, "classification accuracy == 100%", detail);
    }

    // ---------------------------------------------------------------
    // [Gate 2] 8 款恶意畸形 .cube 零崩溃 + 错误码正确
    // ---------------------------------------------------------------
    std::printf("[Gate 2] Malformed cube defensive parsing\n");
    {
        struct MalItem {
            const char* label;
            const char* content;
            CubeParseStatus expected;
        };
        const MalItem mal[] = {
            {"empty buffer", "", CubeParseStatus::kErrEmptyInput},
            {"whitespace only", " \t\r\n \r\n", CubeParseStatus::kErrEmptyInput},
            {"no size keyword", "# comment only\r\n0.1 0.2 0.3\r\n0.4 0.5 0.6\r\n",
             CubeParseStatus::kErrMissingSize},
            {"oversize 9999", "LUT_3D_SIZE 9999\r\n", CubeParseStatus::kErrSizeOutOfRange},
            {"truncated rows", "LUT_3D_SIZE 4\r\n"
             "0.0 0.0 0.0\r\n0.3 0.0 0.0\r\n0.6 0.0 0.0\r\n1.0 0.0 0.0\r\n"
             "0.0 0.3 0.0\r\n0.3 0.3 0.0\r\n0.6 0.3 0.0\r\n1.0 0.3 0.0\r\n"
             "0.0 0.6 0.0\r\n0.3 0.6 0.0\r\n",
             CubeParseStatus::kErrTruncated},
            {"nan pollution", "LUT_3D_SIZE 2\r\n"
             "0.0 0.0 0.0\r\n0.5 0.0 0.0\r\n1.0 0.0 0.0\r\n0.0 0.5 0.0\r\n"
             "0.5 0.5 0.0\r\n1.0 0.5 0.0\r\n0.0 1.0 0.0\r\nNAN 1.0 0.0\r\n",
             CubeParseStatus::kErrNotFinite},
            {"inf pollution", "LUT_3D_SIZE 2\r\n"
             "0.0 0.0 0.0\r\ninf 0.0 0.0\r\n1.0 0.0 0.0\r\n0.0 0.5 0.0\r\n"
             "0.5 0.5 0.0\r\n1.0 0.5 0.0\r\n0.0 1.0 0.0\r\n1.0 1.0 0.0\r\n",
             CubeParseStatus::kErrNotFinite},
            {"garbage tokens", "LUT_3D_SIZE 2\r\n"
             "0.0 0.0 0.0\r\n0.5 0.0 0.0\r\n1.0 0.0 0.0\r\n0.0 0.5 0.0\r\n"
             "0.5 0.5 0.0\r\n1.0 0.5 0.0\r\n0.0 1.0 0.0\r\n0xFF 1.0 0.0\r\n",
             CubeParseStatus::kErrBadToken},
            {"binary junk", "\xFF\xFE\x01\x02garbage!!\r\n\x00\x01\x02",
             CubeParseStatus::kErrMissingSize},
            {"shaper section", "LUT_1D_INPUT_SIZE 256\r\nLUT_1D_SIZE 4\r\n",
             CubeParseStatus::kErrUnsupportedShaper},
        };
        uint32_t ok_count = 0u;
        for (const MalItem& item : mal) {
            ParsedCubeLut lut;
            const CubeParseStatus st =
                ParseCubeFromBuffer(std::string(item.content), "malformed.cube", lut);
            const bool pass = (st == item.expected) && (lut.dimension == 0u);
            if (pass) {
                ++ok_count;
            } else {
                char detail[128];
                std::snprintf(detail, sizeof(detail), "%s: got %s (dim=%u)",
                              item.label, CubeParseStatusToString(st),
                              static_cast<unsigned>(lut.dimension));
                CheckMsg(false, "malformed cube handled", detail);
            }
        }
        char detail[64];
        std::snprintf(detail, sizeof(detail), "%u/10 defensive checks",
                      static_cast<unsigned>(ok_count));
        CheckMsg(ok_count == 10u, "malformed corpus zero-crash + correct codes", detail);
    }

    // ---------------------------------------------------------------
    // [Gate 3] 头指纹：文件名 + TITLE + 注释捕获（大小写/keyword 命中源）
    // ---------------------------------------------------------------
    std::printf("[Gate 3] Header fingerprint (name + TITLE + comments)\n");
    {
        // 文件名不含关键词，TITLE 命中 f-log2（须优先于 flog）
        ParsedCubeLut lut;
        CubeTextOptions opt;
        opt.title = "FUJI F-Log2 To Rec.709 Transfer";
        opt.comment = "Converted with aces devicetransform";
        const std::string text = MakeCubeText(
            33u, [](const Vec3f& c) noexcept { return WrapChannel(CurveIdentity, c); }, opt);
        const CubeParseStatus st = ParseText(text, "transfer_curve_A.cube", lut);
        CheckMsg(st == CubeParseStatus::kOk
                 && lut.detected_role == LutRoleType::kTechnicalBaseLog
                 && std::fabs(lut.detected_mid_grey_pivot - 0.3910f) < 1e-6f,
                 "TITLE keyword hit + flog2 before flog priority",
                 CubeParseStatusToString(st));

        // 逆向标识："709 to " 出现在注释中 -> 关键词被否决，恒等曲线特征不达标 -> 创意
        CubeTextOptions opt_rev;
        opt_rev.comment = "rec709 to vlog encoding curve";
        const std::string text_rev = MakeCubeText(
            33u,
            [](const Vec3f& c) noexcept { return c; },
            opt_rev);
        ParsedCubeLut lut_rev;
        const CubeParseStatus st_rev = ParseText(text_rev, "encode_curve.cube", lut_rev);
        CheckMsg(st_rev == CubeParseStatus::kOk
                 && lut_rev.detected_role == LutRoleType::kCreativeLook709,
                 "reverse '709 to ' marker veto",
                 CubeParseStatusToString(st_rev));

        // 头指纹内容完整性
        const bool fingerprint_ok =
            lut.header_and_name_lower.find("transfer_curve_a.cube") != std::string::npos
            && lut.header_and_name_lower.find("fuji f-log2 to rec.709 transfer") != std::string::npos
            && lut.header_and_name_lower.find("aces devicetransform") != std::string::npos;
        Check(fingerprint_ok, "name+TITLE+comment all lowercased into fingerprint");
    }

    // ---------------------------------------------------------------
    // [Gate 4] 1D LUT 官方布局 (M 行 × 3 值) 升维采样为 33^3
    // ---------------------------------------------------------------
    std::printf("[Gate 4] 1D LUT (spec layout: M rows x 3 values) expansion\n");
    {
        char row[96];
        // 恒等 1D：第 i 行 = (i/32, i/32, i/32)
        std::string text = "LUT_1D_SIZE 33\r\n";
        for (uint32_t i = 0u; i < 33u; ++i) {
            std::snprintf(row, sizeof(row), "%.6f %.6f %.6f\r\n",
                          static_cast<double>(i) / 32.0,
                          static_cast<double>(i) / 32.0,
                          static_cast<double>(i) / 32.0);
            text += row;
        }
        ParsedCubeLut lut;
        const CubeParseStatus st = ParseText(text, "identity_1d.cube", lut);
        const Vec3f out = SampleLutTetrahedral(lut, Vec3f(0.5f, 0.5f, 0.5f));
        CheckMsg(st == CubeParseStatus::kOk && lut.dimension == 33u
                 && std::fabs(out.r - 0.5f) < 1e-6f && std::fabs(out.g - 0.5f) < 1e-6f
                 && std::fabs(out.b - 0.5f) < 1e-6f,
                 "1D identity (spec layout) expands to 33^3 diagonal identity",
                 CubeParseStatusToString(st));

        // 分通道 1D：R=x, G=sqrt(x), B=x^2（验证三曲线独立解耦）
        std::string text_c = "LUT_1D_SIZE 33\r\n";
        for (uint32_t i = 0u; i < 33u; ++i) {
            const float t = static_cast<float>(i) / 32.0f;
            const float fr = t;
            const float fg = std::sqrt(t);
            const float fb = t * t;
            std::snprintf(row, sizeof(row), "%.6f %.6f %.6f\r\n",
                          static_cast<double>(fr), static_cast<double>(fg),
                          static_cast<double>(fb));
            text_c += row;
        }
        ParsedCubeLut lut_c;
        const CubeParseStatus st_c = ParseText(text_c, "per_channel_1d.cube", lut_c);
        const Vec3f out_c = SampleLutTetrahedral(lut_c, Vec3f(0.25f, 0.25f, 0.25f));
        CheckMsg(st_c == CubeParseStatus::kOk
                 && std::fabs(out_c.r - 0.25f) < 1e-6f
                 && std::fabs(out_c.g - 0.5f) < 1e-6f
                 && std::fabs(out_c.b - 0.0625f) < 1e-6f,
                 "1D three independent curves (x, sqrt, x^2) node-accurate",
                 CubeParseStatusToString(st_c));

        // 截断 1D：声明 M=4 仅给 2 行 -> kErrTruncated
        ParsedCubeLut lut_t;
        const CubeParseStatus st_t = ParseText(
            "LUT_1D_SIZE 4\r\n0.0 0.0 0.0\r\n0.3 0.3 0.3\r\n",
            "truncated_1d.cube", lut_t);
        CheckMsg(st_t == CubeParseStatus::kErrTruncated && lut_t.dimension == 0u,
                 "1D truncated rows -> kErrTruncated",
                 CubeParseStatusToString(st_t));
    }

    // ---------------------------------------------------------------
    // [Gate 5] 非标准 Domain（单值与三值写法）+ UpdateDomainInvSpan 契约
    // ---------------------------------------------------------------
    std::printf("[Gate 5] Custom DOMAIN_MIN/MAX (1-value & 3-value)\n");
    {
        ParsedCubeLut lut;
        CubeTextOptions opt;
        opt.domain_min_line = "DOMAIN_MIN -1.0 -1.0 -1.0";
        opt.domain_max_line = "DOMAIN_MAX 2.0 2.0 2.0";
        const std::string text = MakeCubeText(
            3u, [](const Vec3f& c) noexcept { return c; }, opt);
        const CubeParseStatus st = ParseText(text, "wide_domain.cube", lut);
        const Vec3f out = SampleLutTetrahedral(lut, Vec3f(0.0f, 0.0f, 0.0f));
        const bool pass = st == CubeParseStatus::kOk
            && lut.has_custom_domain
            && std::fabs(lut.domain_inv_span.r - 1.0f / 3.0f) < 1e-6f
            && std::fabs(out.r - (0.0f + 1.0f) / 3.0f) < 1e-6f;
        CheckMsg(pass, "3-value domain [-1,2] parse + normalized sampling",
                 CubeParseStatusToString(st));

        ParsedCubeLut lut1;
        CubeTextOptions opt1;
        opt1.domain_min_line = "DOMAIN_MIN 0.05";
        opt1.domain_max_line = "DOMAIN_MAX 0.95";
        const std::string text1 = MakeCubeText(
            3u, [](const Vec3f& c) noexcept { return c; }, opt1);
        const CubeParseStatus st1 = ParseText(text1, "single_value_domain.cube", lut1);
        const bool pass1 = st1 == CubeParseStatus::kOk
            && std::fabs(lut1.domain_min.g - 0.05f) < 1e-6f
            && std::fabs(lut1.domain_min.b - 0.05f) < 1e-6f;
        CheckMsg(pass1, "1-value domain replicated to 3 channels",
                 CubeParseStatusToString(st1));
    }

    // ---------------------------------------------------------------
    // [Gate 6] 文件级解析 + IO 错误
    // ---------------------------------------------------------------
    std::printf("[Gate 6] ParseCubeFromFile\n");
    {
        const char* tmp_path = "halation65_tmp_corpus.cube";
        {
            FILE* f = std::fopen(tmp_path, "wb");
            if (f != nullptr) {
                CubeTextOptions opt;
                opt.title = "Sony S-Log3 Base";
                const std::string text = MakeCubeText(
                    33u,
                    [](const Vec3f& c) noexcept { LogRenderCurve cur(0.4106f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
                    opt);
                std::fwrite(text.data(), 1u, text.size(), f);
                std::fclose(f);
            }
        }
        ParsedCubeLut lut;
        const CubeParseStatus st = ParseCubeFromFile(tmp_path, lut);
        const bool pass = st == CubeParseStatus::kOk
            && lut.detected_role == LutRoleType::kTechnicalBaseLog
            && std::fabs(lut.detected_mid_grey_pivot - 0.4106f) < 1e-6f
            && lut.header_and_name_lower.find("halation65_tmp_corpus.cube") != std::string::npos;
        CheckMsg(pass, "file parse + basename fingerprint + slog3 pivot",
                 CubeParseStatusToString(st));
        std::remove(tmp_path);

        ParsedCubeLut lut_missing;
        const CubeParseStatus st_missing =
            ParseCubeFromFile("definitely_not_exist_8f3a.cube", lut_missing);
        CheckMsg(st_missing == CubeParseStatus::kErrFileIo && lut_missing.dimension == 0u,
                 "missing file -> kErrFileIo + invalid lut",
                 CubeParseStatusToString(st_missing));
    }

    // ---------------------------------------------------------------
    // [Gate 7] 特征量数值抽检（Gaussian 技术曲线 + 恒等曲线）
    // ---------------------------------------------------------------
    std::printf("[Gate 7] Anchor feature spot checks\n");
    {
        const ParsedCubeLut tech = BuildLut(
            33u, [](const Vec3f& c) noexcept { LogRenderCurve cur(0.4233f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); });
        const LutAnchorFeatures ft = MeasureLutAnchors(tech);
        char detail[192];
        std::snprintf(detail, sizeof(detail),
                      "tech: G_mid=%.3f(>1.45) G_hi=%.3f(<0.65) R_chroma=%.3f(>1.25) Y0=%.4f",
                      static_cast<double>(ft.gain_mid),
                      static_cast<double>(ft.gain_highlight),
                      static_cast<double>(ft.chroma_expansion),
                      static_cast<double>(ft.y_black_origin));
        const bool tech_pass = ft.gain_mid > 1.45f && ft.gain_highlight < 0.65f
            && ft.chroma_expansion > 1.25f;
        CheckMsg(tech_pass, "technical features trip all three thresholds", detail);

        const LutRoleType role_direct = ClassifyLutRole5Anchor(
            ft, "no keyword header at all");
        Check(role_direct == LutRoleType::kTechnicalBaseLog,
              "feature-only path classifies technical (no keyword)");

        const ParsedCubeLut id = BuildLut(33u, [](const Vec3f& c) noexcept { return c; });
        const LutAnchorFeatures fi = MeasureLutAnchors(id);
        std::snprintf(detail, sizeof(detail),
                      "identity: G_mid=%.3f G_hi=%.3f R_chroma=%.3f Y0=%.4f",
                      static_cast<double>(fi.gain_mid),
                      static_cast<double>(fi.gain_highlight),
                      static_cast<double>(fi.chroma_expansion),
                      static_cast<double>(fi.y_black_origin));
        const bool id_pass = fi.gain_mid > 0.99f && fi.gain_mid < 1.01f
            && fi.chroma_expansion > 0.99f && fi.chroma_expansion < 1.01f
            && fi.y_black_origin == 0.0f;
        CheckMsg(id_pass, "identity features are unity", detail);
    }

    // ---------------------------------------------------------------
    // [Gate 8] 编码归一化：BOM 家族 / UTF-16 双端 / 无 BOM 启发式 / 非 ASCII
    // ---------------------------------------------------------------
    std::printf("[Gate 8] Encoding normalization (BOM family / UTF-16)\n");
    {
        const auto make_utf16 = [](const std::string& ascii, bool little_endian) noexcept -> std::string {
            std::string wide;
            wide.reserve(ascii.size() * 2u);
            for (const char c : ascii) {
                const unsigned char lo = static_cast<unsigned char>(c);
                if (little_endian) {
                    wide.push_back(static_cast<char>(lo));
                    wide.push_back('\x00');
                } else {
                    wide.push_back('\x00');
                    wide.push_back(static_cast<char>(lo));
                }
            }
            return wide;
        };
        const auto make_base_text = []() noexcept -> std::string {
            CubeTextOptions opt;
            opt.title = "SONY S-Log3 Base Conversion";
            return MakeCubeText(
                5u,
                [](const Vec3f& c) noexcept { return c; },
                opt);
        };

        // UTF-8 BOM
        const std::string utf8_bom = "\xEF\xBB\xBF" + make_base_text();
        ParsedCubeLut lut_u8;
        const CubeParseStatus st_u8 = ParseText(utf8_bom, "bom_u8.cube", lut_u8);
        CheckMsg(st_u8 == CubeParseStatus::kOk && lut_u8.dimension == 5u
                 && lut_u8.detected_role == LutRoleType::kTechnicalBaseLog
                 && std::fabs(lut_u8.detected_mid_grey_pivot - 0.4106f) < 1e-6f,
                 "UTF-8 BOM stripped and parsed",
                 CubeParseStatusToString(st_u8));

        // UTF-16LE BOM
        const std::string utf16le = "\xFF\xFE" + make_utf16(make_base_text(), true);
        ParsedCubeLut lut_le;
        const CubeParseStatus st_le = ParseText(utf16le, "bom_le.cube", lut_le);
        CheckMsg(st_le == CubeParseStatus::kOk && lut_le.dimension == 5u
                 && std::fabs(lut_le.detected_mid_grey_pivot - 0.4106f) < 1e-6f,
                 "UTF-16LE BOM transcoded and parsed",
                 CubeParseStatusToString(st_le));

        // UTF-16BE BOM
        const std::string utf16be = "\xFE\xFF" + make_utf16(make_base_text(), false);
        ParsedCubeLut lut_be;
        const CubeParseStatus st_be = ParseText(utf16be, "bom_be.cube", lut_be);
        CheckMsg(st_be == CubeParseStatus::kOk && lut_be.dimension == 5u,
                 "UTF-16BE BOM transcoded and parsed",
                 CubeParseStatusToString(st_be));

        // 无 BOM UTF-16LE（启发式端序推断）
        const std::string bomless = make_utf16(make_base_text(), true);
        ParsedCubeLut lut_bl;
        const CubeParseStatus st_bl = ParseText(bomless, "bomless_le.cube", lut_bl);
        CheckMsg(st_bl == CubeParseStatus::kOk && lut_bl.dimension == 5u,
                 "BOM-less UTF-16LE inferred by zero-byte heuristic",
                 CubeParseStatusToString(st_bl));

        // UTF-16 + 非 ASCII TITLE（转码 '?' 后头指纹剥离，不影响 ASCII 关键词命中）
        CubeTextOptions opt_cn;
        opt_cn.title = "SONY S-Log3 \xE5\x9F\xBA\xE7\xA1\x80\xE8\xBF\x98\xE5\x8E\x9F";
        const std::string cn_text = MakeCubeText(
            5u, [](const Vec3f& c) noexcept { return c; }, opt_cn);
        const std::string utf16_cn = "\xFF\xFE" + make_utf16(cn_text, true);
        ParsedCubeLut lut_cn;
        const CubeParseStatus st_cn = ParseText(utf16_cn, "nonascii_title.cube", lut_cn);
        CheckMsg(st_cn == CubeParseStatus::kOk
                 && lut_cn.detected_role == LutRoleType::kTechnicalBaseLog
                 && std::fabs(lut_cn.detected_mid_grey_pivot - 0.4106f) < 1e-6f,
                 "non-ASCII UTF-16 TITLE survives, ASCII keyword still hits",
                 CubeParseStatusToString(st_cn));
    }

    // ---------------------------------------------------------------
    // [Gate 9] 专项防回归 (红队复审清零收官对抗门禁)
    // ---------------------------------------------------------------
    std::printf("[Gate 9] Red Team Clearance & Regression Prevention\n");
    {
        CubeTextOptions empty_opt;
        // 1. 视频博客防误判与松下强证据鉴权
        const std::string text_vlog1 = MakeCubeText(
            5u, [](const Vec3f& c) noexcept { return WrapChannel(CurveFadedLift, c); }, empty_opt);
        ParsedCubeLut lut_vlog1;
        ParseText(text_vlog1, "daily_vlog_warm_709.cube", lut_vlog1);
        Check(lut_vlog1.detected_role == LutRoleType::kCreativeLook709, "daily vlog naming rejected (faded lift)");

        const std::string text_vlog2 = MakeCubeText(5u, GridTealOrange, empty_opt);
        ParsedCubeLut lut_vlog2;
        ParseText(text_vlog2, "travel_vlogger_aesthetic.cube", lut_vlog2);
        Check(lut_vlog2.detected_role == LutRoleType::kCreativeLook709, "travel vlogger naming rejected (teal orange)");

        const std::string text_vlog3 = MakeCubeText(
            5u, [](const Vec3f& c) noexcept { LogRenderCurve cur(0.4233f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); }, empty_opt);
        ParsedCubeLut lut_vlog3;
        ParseText(text_vlog3, "Panasonic_Lumix_S9_vlog_base.cube", lut_vlog3);
        Check(lut_vlog3.detected_role == LutRoleType::kTechnicalBaseLog &&
              std::fabs(lut_vlog3.detected_mid_grey_pivot - 0.4233f) < 1e-6f, "genuine panasonic vlog naming accepted");

        const std::string text_vlog4 = MakeCubeText(
            33u, [](const Vec3f& c) noexcept { LogRenderCurve cur(0.4233f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); }, empty_opt);
        ParsedCubeLut lut_vlog4;
        ParseText(text_vlog4, "vlog.cube", lut_vlog4);
        Check(lut_vlog4.detected_role == LutRoleType::kTechnicalBaseLog &&
              std::fabs(lut_vlog4.detected_mid_grey_pivot - 0.4233f) < 0.003f, "isolated vlog word falls back to physical physics classification");

        // 2. 红队 §4.2 专项对抗用例：连写、下划线、强证据与词边界
        const std::string text_base = MakeCubeText(
            5u, [](const Vec3f& c) noexcept { return c; }, empty_opt);

        using lut_engine::color::KnownLogCurveId;
        const char* short_model_names[] = {
            "episode_s1_vlog.cube", "season_s5_vlog.cube", "week_s9_vlog.cube",
        };
        for (const char* name : short_model_names) {
            ParsedCubeLut lut;
            const auto status = ParseText(text_base, name, lut);
            CheckMsg(status == CubeParseStatus::kOk &&
                     lut.detected_role == LutRoleType::kCreativeLook709 &&
                     lut.detected_curve_id == KnownLogCurveId::kUnknownWild,
                     "series name remains a creative look", name);
        }

        ParsedCubeLut lut_dual_log;
        const auto dual_status = ParseText(text_base, "SLog3_to_VLog_CST.cube", lut_dual_log);
        Check(dual_status == CubeParseStatus::kOk &&
              lut_dual_log.detected_role == LutRoleType::kTechnicalBaseLog &&
              lut_dual_log.detected_curve_id == KnownLogCurveId::kSonySLog3 &&
              lut_dual_log.detected_mid_grey_pivot == 0.4106f, "leftmost Log is the input");

        ParsedCubeLut lut_reverse_identity;
        const auto reverse_status = ParseText(text_base, "Rec709_to_SLog3.cube", lut_reverse_identity);
        Check(reverse_status == CubeParseStatus::kOk &&
              lut_reverse_identity.detected_role == LutRoleType::kCreativeLook709 &&
              lut_reverse_identity.detected_curve_id == KnownLogCurveId::kUnknownWild &&
              lut_reverse_identity.detected_mid_grey_pivot == lut_engine::color::kVlogMidGreyStd,
              "reverse creative LUT retains the default pivot");
        Check(lut_engine::color::DetectLogLutMidGreyPivot(lut_reverse_identity) ==
              lut_engine::color::DetectPivotBySubgridParabola(lut_reverse_identity),
              "standalone reverse pivot detection skips the keyword table");

        ParsedCubeLut lut_to1;
        ParseText(text_base, "VLogtoV709.cube", lut_to1);
        Check(lut_to1.detected_role == LutRoleType::kTechnicalBaseLog &&
              std::fabs(lut_to1.detected_mid_grey_pivot - 0.4233f) < 1e-6f, "VLogtoV709 camelCase matched");

        ParsedCubeLut lut_to2;
        ParseText(text_base, "Panas_Union_VLogToV709.cube", lut_to2);
        Check(lut_to2.detected_role == LutRoleType::kTechnicalBaseLog &&
              std::fabs(lut_to2.detected_mid_grey_pivot - 0.4233f) < 1e-6f, "Panas_Union_VLogToV709 matched");

        ParsedCubeLut lut_slog_under;
        ParseText(text_base, "s_log3.cube", lut_slog_under);
        Check(lut_slog_under.detected_role == LutRoleType::kTechnicalBaseLog &&
              std::fabs(lut_slog_under.detected_mid_grey_pivot - 0.4106f) < 1e-6f, "s_log3 underscore matched");

        ParsedCubeLut lut_nlog_under;
        ParseText(text_base, "nikon_n_log_z9.cube", lut_nlog_under);
        Check(lut_nlog_under.detected_role == LutRoleType::kTechnicalBaseLog &&
              std::fabs(lut_nlog_under.detected_mid_grey_pivot - 0.3637f) < 1e-6f, "nikon_n_log_z9 matched");

        ParsedCubeLut lut_iphone;
        ParseText(text_base, "iphone_log.cube", lut_iphone);
        Check(lut_iphone.detected_role == LutRoleType::kTechnicalBaseLog &&
              std::fabs(lut_iphone.detected_mid_grey_pivot - 0.4883f) < 1e-6f, "iphone_log matched");

        ParsedCubeLut lut_travel_lumix;
        ParseText(text_base, "travel_vlog_lumix.cube", lut_travel_lumix);
        Check(lut_travel_lumix.detected_role == LutRoleType::kTechnicalBaseLog &&
              std::fabs(lut_travel_lumix.detected_mid_grey_pivot - 0.4233f) < 1e-6f, "travel_vlog_lumix accepted by lumix strong indicator");

        ParsedCubeLut lut_class5;
        ParseText(text_base, "class5_vlog_warm.cube", lut_class5);
        Check(lut_class5.detected_role == LutRoleType::kCreativeLook709, "class5_vlog_warm not confused by s5");

        ParsedCubeLut lut_database;
        ParseText(text_base, "database_vlog_look.cube", lut_database);
        Check(lut_database.detected_role == LutRoleType::kCreativeLook709, "database_vlog_look not confused by base");

        CubeTextOptions title_opt;
        title_opt.title = "V-Log to V709";
        const std::string text_title = MakeCubeText(
            5u, [](const Vec3f& c) noexcept { return c; }, title_opt);
        ParsedCubeLut lut_title;
        ParseText(text_title, "generic.cube", lut_title);
        Check(lut_title.detected_role == LutRoleType::kTechnicalBaseLog &&
              std::fabs(lut_title.detected_mid_grey_pivot - 0.4233f) < 1e-6f, "generic.cube with TITLE 'V-Log to V709' matched");

        // 3. 逆向标识全拦截
        const char* rev_names[] = {"Rec709_to_SLog3_Encode.cube", "709-to-VLog.cube", "bt709toLogC3.cube"};
        for (const char* rev_name : rev_names) {
            const std::string text_rev = MakeCubeText(5u, GridTealOrange, empty_opt);
            ParsedCubeLut lut_rev;
            ParseText(text_rev, rev_name, lut_rev);
            CheckMsg(lut_rev.detected_role == LutRoleType::kCreativeLook709, "reverse log marker rejected", rev_name);
        }

        // 4. DaVinci Resolve LUT_3D_INPUT_RANGE 正常与逆序拒绝测试
        const std::string text_davinci = "LUT_3D_INPUT_RANGE -0.5 1.5\r\nLUT_3D_SIZE 3\r\n0 0 0\n0.5 0.5 0.5\n1 1 1\n0 0 0\n0.5 0.5 0.5\n1 1 1\n0 0 0\n0.5 0.5 0.5\n1 1 1\n0 0 0\n0.5 0.5 0.5\n1 1 1\n0 0 0\n0.5 0.5 0.5\n1 1 1\n0 0 0\n0.5 0.5 0.5\n1 1 1\n0 0 0\n0.5 0.5 0.5\n1 1 1\n0 0 0\n0.5 0.5 0.5\n1 1 1\n0 0 0\n0.5 0.5 0.5\n1 1 1\n";
        ParsedCubeLut lut_davinci;
        CubeParseStatus st_davinci = ParseText(text_davinci, "davinci.cube", lut_davinci);
        Check(st_davinci == CubeParseStatus::kOk && lut_davinci.has_custom_domain &&
              std::fabs(lut_davinci.domain_min.r + 0.5f) < 1e-6f &&
              std::fabs(lut_davinci.domain_max.r - 1.5f) < 1e-6f &&
              std::fabs(lut_davinci.domain_inv_span.r - 0.5f) < 1e-6f, "DaVinci LUT_3D_INPUT_RANGE supported");

        const std::string text_inv_domain = "LUT_3D_INPUT_RANGE 1.0 0.0\r\nLUT_3D_SIZE 2\r\n0 0 0\n1 1 1\n0 0 0\n1 1 1\n0 0 0\n1 1 1\n0 0 0\n1 1 1\n";
        ParsedCubeLut lut_inv;
        CubeParseStatus st_inv = ParseText(text_inv_domain, "inv_domain.cube", lut_inv);
        Check(st_inv == CubeParseStatus::kErrBadToken && lut_inv.dimension == 0u, "Inverted domain max < min rejected with kErrBadToken");

        // 5. Classic Mac 纯 \r (CR-only) 换行支持
        const std::string text_cr = "LUT_3D_SIZE 2\r0.0 0.0 0.0\r1.0 1.0 1.0\r0.0 0.0 0.0\r1.0 1.0 1.0\r0.0 0.0 0.0\r1.0 1.0 1.0\r0.0 0.0 0.0\r1.0 1.0 1.0\r";
        ParsedCubeLut lut_cr;
        CubeParseStatus st_cr = ParseText(text_cr, "cronly.cube", lut_cr);
        Check(st_cr == CubeParseStatus::kOk && lut_cr.dimension == 2u, "Classic Mac CR-only line endings parsed cleanly");

        // 6. 1D Shaper + 3D LUT 混合拦截
        const std::string text_shaper = "LUT_1D_SIZE 4\r\nLUT_3D_SIZE 2\r\n";
        ParsedCubeLut lut_shaper;
        CubeParseStatus st_shaper = ParseText(text_shaper, "mixed.cube", lut_shaper);
        Check(st_shaper == CubeParseStatus::kErrUnsupportedShaper && lut_shaper.dimension == 0u, "1D+3D mixed size declarations blocked");

        // 7. 正号浮点数与 Locale 免疫
        const std::string text_locale = "LUT_3D_SIZE 2\r\n+0.500000 +0.250000 -0.000000\r\n0 0 0\n0 0 0\n0 0 0\n0 0 0\n0 0 0\n0 0 0\n0 0 0\n";
        const char* old_locale = std::setlocale(LC_NUMERIC, "de_DE.UTF-8");
        ParsedCubeLut lut_locale;
        CubeParseStatus st_locale = ParseText(text_locale, "plus.cube", lut_locale);
        if (old_locale) {
            std::setlocale(LC_NUMERIC, "C");
        }
        Check(st_locale == CubeParseStatus::kOk &&
              std::fabs(lut_locale.grid[0].r - 0.5f) < 1e-6f &&
              std::fabs(lut_locale.grid[0].g - 0.25f) < 1e-6f &&
              std::signbit(lut_locale.grid[0].b), "positive float and negative zero parsed");

        using lut_engine::color::detail::ParseAsciiFloatLocaleIndependent;
        using lut_engine::color::detail::TokenParseResult;
        const struct {
            const char* token;
            float expected;
        } decimals[] = {
            {"+.5E+0", 0.5f}, {"1.", 1.0f}, {"-0E-9999", -0.0f},
            {"00000.000123456789e+1", 0.00123456789f}, {"-314159265358979323846e-20", -3.141592653589793f},
            {"3.4028235e38", 3.4028235e38f}, {"1.17549435e-38", 1.17549435e-38f},
            {"1e-45", 1e-45f},
            {"1.000000059604644775390625", 1.0f},
            {"1.00000005960464477539062500000000001", 1.00000011920928955078125f},
            {"1.000000178813934326171875", 1.0000002384185791015625f},
            {"340282356779733661637539395458142568447", 3.4028235e38f},
            {"7.006492321624085354618647916449581e-46", 1e-45f},
        };
        std::setlocale(LC_NUMERIC, "de-DE");
        for (const auto& test : decimals) {
            const char* end = test.token + std::strlen(test.token);
            float value = 0.0f;
            bool matches = ParseAsciiFloatLocaleIndependent(test.token, end, value) == TokenParseResult::kOk &&
                value == test.expected && std::signbit(value) == std::signbit(test.expected);
#if LUT_COLOR_HAS_FLOAT_FROM_CHARS
            const char* begin = *test.token == '+' ? test.token + 1 : test.token;
            float native = 0.0f;
            const auto parsed = std::from_chars(begin, end, native, std::chars_format::general);
            matches = matches && parsed.ec == std::errc{} && parsed.ptr == end &&
                value == native && std::signbit(value) == std::signbit(native);
#endif
            CheckMsg(matches, "ASCII decimal conversion agrees with reference", test.token);
        }
        std::setlocale(LC_NUMERIC, "C");
        for (const char* token : {"", ".", "1,5", "0x1.8p0", "--1", "+-1", "2e", "1e+",
                                  "1e9999junk", "1.2.3"}) {
            float value = 0.0f;
            CheckMsg(ParseAsciiFloatLocaleIndependent(token, token + std::strlen(token), value) ==
                     TokenParseResult::kBadToken, "invalid ASCII decimal rejected", token);
        }
        for (const char* token : {"NaN", "NaN(payload)", "+iNf", "-INFINITY", "3.5e38", "1e-99",
                                  "340282356779733661637539395458142568448",
                                  "7.0064923216240853546186479164495806e-46"}) {
            float value = 0.0f;
            CheckMsg(ParseAsciiFloatLocaleIndependent(token, token + std::strlen(token), value) ==
                     TokenParseResult::kNotFinite, "non-finite or out-of-range token rejected", token);
        }

        // 8. 跨品牌相机色域显式识别、曲线默认假设与来源置信状态 (DR-008 / F02)
        const std::string id_cube_2 =
            "LUT_3D_SIZE 2\r\n"
            "0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n";
        const std::string tech_cube_2 =
            "LUT_3D_SIZE 2\r\n"
            "0 0 0\n0.9 0 0\n0 0.9 0\n0.9 0.9 0\n0 0 0.9\n0.9 0 0.9\n0 0.9 0.9\n0.95 0.95 0.95\n";

        using lut_engine::color::CameraGamutId;
        using lut_engine::color::GamutDetectSource;
        using lut_engine::color::ResolveBaseLutInputGamut;

        ParsedCubeLut lut_sg3c;
        Check(ParseText(id_cube_2, "Sony_SGamut3Cine_SLog3_to_709.cube", lut_sg3c) == CubeParseStatus::kOk &&
              lut_sg3c.detected_curve_id == KnownLogCurveId::kSonySLog3 &&
              lut_sg3c.detected_input_gamut == CameraGamutId::kSGamut3Cine &&
              lut_sg3c.detected_gamut_source == GamutDetectSource::kExplicitKeyword,
              "explicit S-Gamut3.Cine S-Log3 tagged as kExplicitKeyword");

        ParsedCubeLut lut_sg3;
        Check(ParseText(id_cube_2, "Sony_SGamut3_SLog3_to_709.cube", lut_sg3) == CubeParseStatus::kOk &&
              lut_sg3.detected_curve_id == KnownLogCurveId::kSonySLog3 &&
              lut_sg3.detected_input_gamut == CameraGamutId::kSGamut3 &&
              lut_sg3.detected_gamut_source == GamutDetectSource::kExplicitKeyword,
              "explicit S-Gamut3 S-Log3 tagged as kExplicitKeyword (distinct from Cine)");

        ParsedCubeLut lut_slog3_default;
        Check(ParseText(id_cube_2, "Generic_SLog3_Film.cube", lut_slog3_default) == CubeParseStatus::kOk &&
              lut_slog3_default.detected_curve_id == KnownLogCurveId::kSonySLog3 &&
              lut_slog3_default.detected_input_gamut == CameraGamutId::kSGamut3Cine &&
              lut_slog3_default.detected_gamut_source == GamutDetectSource::kCurveDefaultAssumption,
              "curve-only S-Log3 records default gamut as kCurveDefaultAssumption");

        GamutDetectSource override_src = GamutDetectSource::kUnknownFallback;
        const CameraGamutId overridden = ResolveBaseLutInputGamut(
            lut_slog3_default, CameraGamutId::kSGamut3, &override_src);
        Check(overridden == CameraGamutId::kSGamut3 && override_src == GamutDetectSource::kUserOverride,
              "user override supersedes curve default assumption");

        ParsedCubeLut lut_flog2c;
        Check(ParseText(id_cube_2, "Fuji_FLog2C_to_709.cube", lut_flog2c) == CubeParseStatus::kOk &&
              lut_flog2c.detected_curve_id == KnownLogCurveId::kFujiFLog2 &&
              lut_flog2c.detected_input_gamut == CameraGamutId::kFGamutC &&
              lut_flog2c.detected_gamut_source == GamutDetectSource::kExplicitKeyword,
              "Fuji F-Log2C maps to FLog2 curve + explicit F-Gamut C");

        ParsedCubeLut lut_apple;
        Check(ParseText(id_cube_2, "AppleLog_Base.cube", lut_apple) == CubeParseStatus::kOk &&
              lut_apple.detected_curve_id == KnownLogCurveId::kAppleLog &&
              lut_apple.detected_input_gamut == CameraGamutId::kBt2020 &&
              lut_apple.detected_gamut_source == GamutDetectSource::kCurveDefaultAssumption,
              "Apple Log defaults to BT.2020 with kCurveDefaultAssumption");

        // 无关键词纯特征判定为技术 LUT 时保持 kUnknownFallback 并解析为 kVGamut
        ParsedCubeLut lut_wild;
        lut_wild.dimension = 2u;
        lut_wild.detected_role = LutRoleType::kTechnicalBaseLog;
        lut_wild.detected_curve_id = KnownLogCurveId::kUnknownWild;
        lut_wild.detected_input_gamut = CameraGamutId::kAutoOrUnknown;
        lut_wild.detected_gamut_source = GamutDetectSource::kUnknownFallback;
        GamutDetectSource wild_src = GamutDetectSource::kExplicitKeyword;
        const CameraGamutId wild_gamut = ResolveBaseLutInputGamut(
            lut_wild, CameraGamutId::kAutoOrUnknown, &wild_src);
        Check(wild_gamut == CameraGamutId::kVGamut && wild_src == GamutDetectSource::kUnknownFallback,
              "unknown wild technical LUT resolves to V-Gamut fallback");
        (void)tech_cube_2;
    }

    std::printf("\n=== Verdict: %s (%d failed check(s)) ===\n",
                g_failed_checks == 0 ? "ACCEPTED" : "REJECTED", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}
