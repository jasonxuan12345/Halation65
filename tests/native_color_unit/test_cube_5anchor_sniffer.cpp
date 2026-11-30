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
#include "tetrahedral_ref.h"

#include <cmath>
#include <cstdio>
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
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.421f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.421f},
            {"Sony_SLog3_SGamut3Cine.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.410f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.410f},
            {"Sony_SLog2_Legacy.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.320f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.320f},
            {"Fujifilm_FLog2_WhiteClip.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.390f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.390f},
            {"Fuji_FLog_Standard.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.459f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.459f},
            {"ARRI_LogC4_Alexa35.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.278f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.278f},
            {"ARRI_LogC3_AlexaMini.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.391f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.391f},
            {"AppleLog_iPhone_Academy.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.480f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.480f},
            {"DJI_DLog_Mavic3.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.398f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.398f},
            {"Nikon_NLog_Z9.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.352f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
             LutRoleType::kTechnicalBaseLog, 0.352f},
            // 无名技术 LUT（三特征联合判决路径；pivot 走 Level 2 自由探测）
            {"archive_transfer_curve.cube",
             [](const Vec3f& c) noexcept { LogRenderCurve cur(0.421f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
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
                 && std::fabs(lut.detected_mid_grey_pivot - 0.390f) < 1e-6f,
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
    // [Gate 4] 1D LUT 升维采样为 33^3
    // ---------------------------------------------------------------
    std::printf("[Gate 4] 1D LUT expansion to 33^3\n");
    {
        // 恒等 1D：t[i] = i/32
        std::string text = "LUT_1D_SIZE 33\r\n";
        char row[64];
        for (uint32_t i = 0u; i < 33u; ++i) {
            std::snprintf(row, sizeof(row), "%.6f\r\n", static_cast<double>(i) / 32.0);
            text += row;
        }
        for (uint32_t i = 0u; i < 33u; ++i) {
            std::snprintf(row, sizeof(row), "%.6f\r\n", static_cast<double>(i) / 32.0);
            text += row;
        }
        for (uint32_t i = 0u; i < 33u; ++i) {
            std::snprintf(row, sizeof(row), "%.6f\r\n", static_cast<double>(i) / 32.0);
            text += row;
        }
        ParsedCubeLut lut;
        const CubeParseStatus st = ParseText(text, "identity_1d.cube", lut);
        const Vec3f out = SampleLutTetrahedral(lut, Vec3f(0.5f, 0.5f, 0.5f));
        CheckMsg(st == CubeParseStatus::kOk && lut.dimension == 33u
                 && std::fabs(out.r - 0.5f) < 1e-6f && std::fabs(out.g - 0.5f) < 1e-6f
                 && std::fabs(out.b - 0.5f) < 1e-6f,
                 "1D identity expands to 33^3 diagonal identity",
                 CubeParseStatusToString(st));

        // gamma 0.5 1D（节点精确命中处零误差）
        std::string text_g = "LUT_1D_SIZE 33\r\n";
        for (uint32_t pass = 0u; pass < 3u; ++pass) {
            for (uint32_t i = 0u; i < 33u; ++i) {
                const float v = std::sqrt(static_cast<float>(i) / 32.0f);
                std::snprintf(row, sizeof(row), "%.6f\r\n", static_cast<double>(v));
                text_g += row;
            }
        }
        ParsedCubeLut lut_g;
        const CubeParseStatus st_g = ParseText(text_g, "gamma_1d.cube", lut_g);
        const Vec3f out_g = SampleLutTetrahedral(lut_g, Vec3f(0.25f, 0.25f, 0.25f));
        CheckMsg(st_g == CubeParseStatus::kOk && std::fabs(out_g.r - 0.5f) < 1e-6f,
                 "1D gamma 0.5 node-accurate (0.25 -> 0.5)",
                 CubeParseStatusToString(st_g));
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
                    [](const Vec3f& c) noexcept { LogRenderCurve cur(0.410f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); },
                    opt);
                std::fwrite(text.data(), 1u, text.size(), f);
                std::fclose(f);
            }
        }
        ParsedCubeLut lut;
        const CubeParseStatus st = ParseCubeFromFile(tmp_path, lut);
        const bool pass = st == CubeParseStatus::kOk
            && lut.detected_role == LutRoleType::kTechnicalBaseLog
            && std::fabs(lut.detected_mid_grey_pivot - 0.410f) < 1e-6f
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
            33u, [](const Vec3f& c) noexcept { LogRenderCurve cur(0.421f, 0.30f, 2.4f, 0.11f); return WrapChannel(cur, c); });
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

    std::printf("\n=== Verdict: %s (%d failed check(s)) ===\n",
                g_failed_checks == 0 ? "ACCEPTED" : "REJECTED", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}
