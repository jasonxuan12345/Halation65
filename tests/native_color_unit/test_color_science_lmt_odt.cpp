/**
 * @file test_color_science_lmt_odt.cpp
 * @brief M1 Step 4 验收压测：LMT 电影色彩科学四件套与可插拔 ODT 全套数学门禁
 */
#include "color_science.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <limits>
#include <vector>

namespace {

using lut_engine::color::ApplyDualIlluminantWarmDamp;
using lut_engine::color::ApplyGentleHighlightShoulder709;
using lut_engine::color::ApplyHkSubtractiveDensity;
using lut_engine::color::ApplyPluggableOdt;
using lut_engine::color::ApplySandwichSkinProtection;
using lut_engine::color::BlendOklab;
using lut_engine::color::CameraGamutId;
using lut_engine::color::ColorSpaceId;
using lut_engine::color::ComputeBaseLogLookupCoordinate;
using lut_engine::color::DualLutRecipeParams;
using lut_engine::color::EvaluateFullColorPipelinePoint;
using lut_engine::color::EvaluateLmtAndOdtFromSceneLinear;
using lut_engine::color::GamutCompressConstantHue2020;
using lut_engine::color::GamutCompressConstantHue709;
using lut_engine::color::GamutDetectSource;
using lut_engine::color::GetColorSpaceMatrix;
using lut_engine::color::HlgInverseOetf;
using lut_engine::color::IdtBaseplateMode;
using lut_engine::color::IdtTargetGamut;
using lut_engine::color::IsRecipeCombinationSupported;
using lut_engine::color::KnownLogCurveId;
using lut_engine::color::Linear709ToOklab;
using lut_engine::color::LinearToVLog;
using lut_engine::color::LutRoleType;
using lut_engine::color::Mat3f;
using lut_engine::color::OdtOutputMode;
using lut_engine::color::OklabToLinear709;
using lut_engine::color::OklabToOklch;
using lut_engine::color::Oklch;
using lut_engine::color::OklchToOklab;
using lut_engine::color::ParsedCubeLut;
using lut_engine::color::PrecomputeCat16WbMatrix;
using lut_engine::color::Bt1886ToLinear;
using lut_engine::color::LinearToBt1886;
using lut_engine::color::TransformGamutVGamutToRec709;
using lut_engine::color::Vec3f;
using lut_engine::color::VLogToLinear;

constexpr float kPi = 3.14159265358979323846f;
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

bool IsFiniteVec3(const Vec3f& v) noexcept {
    return std::isfinite(v.r) && std::isfinite(v.g) && std::isfinite(v.b);
}

float MaxChannelSpread(const Vec3f& v) noexcept {
    const float max_v = (std::max)(v.r, (std::max)(v.g, v.b));
    const float min_v = (std::min)(v.r, (std::min)(v.g, v.b));
    return max_v - min_v;
}

// 构造测试用合成 V-Log -> Rec.709 中性还原 LUT (纯中性，检验零偏色红线)
ParsedCubeLut BuildNeutralVLogTo709BaseLut(uint32_t dim = 33u) {
    ParsedCubeLut lut{};
    lut.dimension = dim;
    lut.detected_role = LutRoleType::kTechnicalBaseLog;
    lut.detected_curve_id = KnownLogCurveId::kPanasonicVLog;
    lut.detected_mid_grey_pivot = 0.4233f;
    lut.UpdateDomainInvSpan();
    lut.grid.resize(static_cast<size_t>(dim) * dim * dim);

    auto tone_channel = [](float vlog_code) -> float {
        const float lin = VLogToLinear(vlog_code);
        // 标准轻软肩色调映射（单通道相同曲线，保证中性灰绝对零偏色）
        const float mapped = lin / (1.0f + 0.35f * lin);
        const float clamped = mapped < 0.0f ? 0.0f : (mapped > 1.0f ? 1.0f : mapped);
        return LinearToBt1886(clamped);
    };

    for (uint32_t ib = 0u; ib < dim; ++ib) {
        const float b = static_cast<float>(ib) / static_cast<float>(dim - 1u);
        for (uint32_t ig = 0u; ig < dim; ++ig) {
            const float g = static_cast<float>(ig) / static_cast<float>(dim - 1u);
            for (uint32_t ir = 0u; ir < dim; ++ir) {
                const float r = static_cast<float>(ir) / static_cast<float>(dim - 1u);
                const size_t idx = (static_cast<size_t>(ib) * dim + ig) * dim + ir;
                lut.grid[idx] = Vec3f(tone_channel(r), tone_channel(g), tone_channel(b));
            }
        }
    }
    return lut;
}

// 构造测试用暖调青橙风格 Rec.709 Look LUT（暗部与中间调注入正 Δa, Δb 暖黄，检验双照度解耦与肤色保护）
ParsedCubeLut BuildWarmCreativeLook709Lut(uint32_t dim = 33u) {
    ParsedCubeLut lut{};
    lut.dimension = dim;
    lut.detected_role = LutRoleType::kCreativeLook709;
    lut.UpdateDomainInvSpan();
    lut.grid.resize(static_cast<size_t>(dim) * dim * dim);

    for (uint32_t ib = 0u; ib < dim; ++ib) {
        const float b = static_cast<float>(ib) / static_cast<float>(dim - 1u);
        for (uint32_t ig = 0u; ig < dim; ++ig) {
            const float g = static_cast<float>(ig) / static_cast<float>(dim - 1u);
            for (uint32_t ir = 0u; ir < dim; ++ir) {
                const float r = static_cast<float>(ir) / static_cast<float>(dim - 1u);
                const Vec3f lin(Bt1886ToLinear(r), Bt1886ToLinear(g), Bt1886ToLinear(b));
                Vec3f lab = Linear709ToOklab(lin);
                // 增强暗部/中暗部暖橙偏置 + 适度 S 反差 + 略微偏橙色相
                const float shadow_factor = 1.0f - std::min(1.0f, std::max(0.0f, lab.r));
                lab.r = std::clamp(lab.r + 0.05f * std::sin(kPi * std::clamp(lab.r, 0.0f, 1.0f)) * (lab.r - 0.5f), 0.0f, 1.0f);
                lab.g += 0.045f * (0.35f + 0.65f * shadow_factor);
                lab.b += 0.075f * (0.35f + 0.65f * shadow_factor);
                const Vec3f out_lin = GamutCompressConstantHue709(OklabToLinear709(lab));
                const size_t idx = (static_cast<size_t>(ib) * dim + ig) * dim + ir;
                lut.grid[idx] = Vec3f(
                    LinearToBt1886(out_lin.r),
                    LinearToBt1886(out_lin.g),
                    LinearToBt1886(out_lin.b));
            }
        }
    }
    return lut;
}

// ---------------------------------------------------------------------------
// Gate 1: CIE CAT16 2D 白平衡矩阵预合成校验
// ---------------------------------------------------------------------------
void RunGate1Cat16WhiteBalance() {
    std::printf("\n[Gate 1] CIE CAT16 2D White Balance Matrix Pre-synthesis\n");
    char detail[256]{};

    const ColorSpaceId spaces[] = {
        ColorSpaceId::kLinearRec709,
        ColorSpaceId::kLinearVGamut,
        ColorSpaceId::kLinearBt2020,
    };

    float max_id_err = 0.0f;
    for (ColorSpaceId sp : spaces) {
        const Mat3f id = PrecomputeCat16WbMatrix(0.0f, 0.0f, sp);
        for (int i = 0; i < 9; ++i) {
            const float expected = (i % 4 == 0) ? 1.0f : 0.0f;
            max_id_err = std::max(max_id_err, std::fabs(id.m[i] - expected));
        }
    }
    std::snprintf(detail, sizeof(detail), "zero-offset identity max err = %.2e", max_id_err);
    CheckMsg(max_id_err == 0.0f, "G1.1 Zero WB offsets produce exact identity", detail);

    // 全网格亮度守恒与线性性
    float max_luma_drift = 0.0f;
    for (ColorSpaceId sp : spaces) {
        const Mat3f& to_xyz = GetColorSpaceMatrix(sp, ColorSpaceId::kCieXyzD65);
        for (int iab = -4; iab <= 4; ++iab) {
            for (int igm = -4; igm <= 4; ++igm) {
                const float ab = static_cast<float>(iab) * 0.25f;
                const float gm = static_cast<float>(igm) * 0.25f;
                const Mat3f m_wb = PrecomputeCat16WbMatrix(ab, gm, sp);
                const Vec3f white_wb = m_wb.Apply(Vec3f(1.0f, 1.0f, 1.0f));
                const Vec3f xyz = to_xyz.Apply(white_wb);
                max_luma_drift = std::max(max_luma_drift, std::fabs(xyz.g - 1.0f));
            }
        }
    }
    std::snprintf(detail, sizeof(detail), "max white luminance drift = %.2e", max_luma_drift);
    CheckMsg(max_luma_drift < 1e-5f, "G1.2 Luminance normalization holds Y=1.0 across [-1,1]^2", detail);

    // 方向性检验（Rec.709 白点偏移物理方向）
    const Vec3f white_amber = PrecomputeCat16WbMatrix(+1.0f, 0.0f, ColorSpaceId::kLinearRec709).Apply({1.0f, 1.0f, 1.0f});
    const Vec3f white_blue  = PrecomputeCat16WbMatrix(-1.0f, 0.0f, ColorSpaceId::kLinearRec709).Apply({1.0f, 1.0f, 1.0f});
    const Vec3f white_mag   = PrecomputeCat16WbMatrix(0.0f, +1.0f, ColorSpaceId::kLinearRec709).Apply({1.0f, 1.0f, 1.0f});
    const Vec3f white_grn   = PrecomputeCat16WbMatrix(0.0f, -1.0f, ColorSpaceId::kLinearRec709).Apply({1.0f, 1.0f, 1.0f});

    Check(white_amber.r > white_amber.g && white_amber.g > white_amber.b,
          "G1.3 +AB (Amber) boosts R and attenuates B");
    Check(white_blue.b > white_blue.g && white_blue.g > white_blue.r,
          "G1.4 -AB (Blue) boosts B and attenuates R");
    Check(white_mag.r > white_mag.g && white_mag.b > white_mag.g,
          "G1.5 +GM (Magenta) reduces G relative to R & B");
    Check(white_grn.g > white_grn.r && white_grn.g > white_grn.b,
          "G1.6 -GM (Green) boosts G relative to R & B");

    // 跨色域物理一致性: M(709->VG) * M_WB(709) * M(VG->709) == M_WB(VG)
    const Mat3f wb_709 = PrecomputeCat16WbMatrix(0.6f, -0.4f, ColorSpaceId::kLinearRec709);
    const Mat3f wb_vg  = PrecomputeCat16WbMatrix(0.6f, -0.4f, ColorSpaceId::kLinearVGamut);
    const Mat3f& m_vg_to_709 = GetColorSpaceMatrix(ColorSpaceId::kLinearVGamut, ColorSpaceId::kLinearRec709);
    const Mat3f& m_709_to_vg = GetColorSpaceMatrix(ColorSpaceId::kLinearRec709, ColorSpaceId::kLinearVGamut);
    const Mat3f wb_vg_via_709 = lut_engine::color::MatMul3(m_709_to_vg, lut_engine::color::MatMul3(wb_709, m_vg_to_709));
    float max_space_diff = 0.0f;
    for (int i = 0; i < 9; ++i) {
        max_space_diff = std::max(max_space_diff, std::fabs(wb_vg.m[i] - wb_vg_via_709.m[i]));
    }
    std::snprintf(detail, sizeof(detail), "Rec.709 vs V-Gamut CAT16 equivalence max diff = %.2e", max_space_diff);
    CheckMsg(max_space_diff < 2e-6f, "G1.7 CAT16 adaptation is invariant across working spaces", detail);
}

// ---------------------------------------------------------------------------
// Gate 2: 中性灰零偏色红线 (wb=0, 无色偏 LUT -> Steps 1~7 max|RGB diff| < 1e-5)
// ---------------------------------------------------------------------------
void RunGate2NeutralGreyZeroTint() {
    std::printf("\n[Gate 2] Neutral Grey Zero-Tint Red Line & HLG HDR Round-Trip\n");
    char detail[256]{};

    const ParsedCubeLut neutral_base = BuildNeutralVLogTo709BaseLut(33u);

    const IdtBaseplateMode idt_modes[] = {
        IdtBaseplateMode::kMaster10BitHlg,
        IdtBaseplateMode::kArctic8Bit709,
        IdtBaseplateMode::kMaster10BitAppleLog,
    };
    const OdtOutputMode odt_modes[] = {
        OdtOutputMode::kSdrRec709Filmic,
        OdtOutputMode::kSdrSrgbFilmic,
        OdtOutputMode::kHdrRec2020Hlg,
        OdtOutputMode::kPureVLog10Bit,
    };

    float worst_spread = 0.0f;
    for (int with_base = 0; with_base <= 1; ++with_base) {
        for (IdtBaseplateMode idt : idt_modes) {
            for (OdtOutputMode odt : odt_modes) {
                DualLutRecipeParams p{};
                p.idt_mode = idt;
                p.odt_mode = odt;
                p.base_lut = (with_base != 0) ? &neutral_base : nullptr;
                p.base_opacity = (with_base != 0) ? 0.85f : 1.0f;
                p.wb_ab_offset = 0.0f;
                p.wb_gm_offset = 0.0f;

                for (int i = 0; i <= 256; ++i) {
                    const float g = static_cast<float>(i) / 256.0f;
                    const Vec3f out = EvaluateFullColorPipelinePoint(Vec3f(g, g, g), p);
                    const float spread = MaxChannelSpread(out);
                    if (spread > worst_spread) {
                        worst_spread = spread;
                    }
                }
            }
        }
    }
    std::snprintf(detail, sizeof(detail), "worst RGB channel spread = %.2e (limit < 1e-5)", worst_spread);
    CheckMsg(worst_spread < 1e-5f, "G2.1 Neutral grey across all IDT/ODT/Base modes stays achromatic", detail);

    // 验证 Path A -> Neutral LMT (no Base LUT) -> kHdrRec2020Hlg 端到端 HLG 往返一致性
    DualLutRecipeParams hdr_p{};
    hdr_p.idt_mode = IdtBaseplateMode::kMaster10BitHlg;
    hdr_p.odt_mode = OdtOutputMode::kHdrRec2020Hlg;
    hdr_p.hk_density_strength = 0.25f; // 中性灰下 C=0，H-K 必须零影响
    float max_hdr_rt_err = 0.0f;
    for (int i = 0; i <= 100; ++i) {
        const float e = static_cast<float>(i) / 100.0f;
        const Vec3f out = EvaluateFullColorPipelinePoint(Vec3f(e, e, e), hdr_p);
        max_hdr_rt_err = std::max(max_hdr_rt_err, std::fabs(out.r - e));
        max_hdr_rt_err = std::max(max_hdr_rt_err, std::fabs(out.g - e));
        max_hdr_rt_err = std::max(max_hdr_rt_err, std::fabs(out.b - e));
    }
    std::snprintf(detail, sizeof(detail), "max HLG round-trip error = %.2e", max_hdr_rt_err);
    CheckMsg(max_hdr_rt_err < 1e-5f, "G2.2 Path A -> Neutral LMT -> HLG ODT preserves full 0..1 HDR range", detail);
}

// ---------------------------------------------------------------------------
// Gate 3: OKLab 混合、轻柔高光软肩与双 LUT 组合控制
// ---------------------------------------------------------------------------
void RunGate3OklabBlendAndShoulder() {
    std::printf("\n[Gate 3] OKLab Blending & Gentle Highlight Shoulder\n");
    char detail[256]{};

    // 轻柔高光软肩 [0, 0.75] 1.0x 严格线性，>0.75 单调 C1/C2 平滑收敛至 <1.0
    float max_lin_err = 0.0f;
    for (int i = 0; i <= 75; ++i) {
        const float v = static_cast<float>(i) * 0.01f;
        const Vec3f input(v, v * 0.7f, v * 0.4f);
        const Vec3f out = ApplyGentleHighlightShoulder709(input);
        max_lin_err = std::max(max_lin_err, std::fabs(out.r - input.r));
        max_lin_err = std::max(max_lin_err, std::fabs(out.g - input.g));
        max_lin_err = std::max(max_lin_err, std::fabs(out.b - input.b));
    }
    std::snprintf(detail, sizeof(detail), "max deviation below 0.75 = %.2e", max_lin_err);
    CheckMsg(max_lin_err == 0.0f, "G3.1 Gentle shoulder is exact identity in [0, 0.75]", detail);

    float prev = 0.75f;
    bool mono_ok = true;
    for (int i = 76; i <= 500; ++i) {
        const float v = static_cast<float>(i) * 0.01f;
        const Vec3f out = ApplyGentleHighlightShoulder709(Vec3f(v, v, v));
        if (!(out.r > prev && out.r < 1.0f) || MaxChannelSpread(out) > 1e-7f) {
            mono_ok = false;
            break;
        }
        prev = out.r;
    }
    Check(mono_ok, "G3.2 Gentle shoulder is strictly monotonic, bounded < 1.0, and neutral");

    // 接缝连续性 (0.75 ± eps)
    const Vec3f s_lo = ApplyGentleHighlightShoulder709(Vec3f(0.75f - 1e-4f, 0.5f, 0.3f));
    const Vec3f s_mid = ApplyGentleHighlightShoulder709(Vec3f(0.75f, 0.5f, 0.3f));
    const Vec3f s_hi = ApplyGentleHighlightShoulder709(Vec3f(0.75f + 1e-4f, 0.5f, 0.3f));
    const float slope_lo = (s_mid.r - s_lo.r) / 1e-4f;
    const float slope_hi = (s_hi.r - s_mid.r) / 1e-4f;
    std::snprintf(detail, sizeof(detail), "slope_lo=%.6f, slope_hi=%.6f", slope_lo, slope_hi);
    CheckMsg(std::fabs(slope_lo - slope_hi) < 1e-3f, "G3.3 Gentle shoulder is C1 continuous at 0.75", detail);

    // BlendOklab 边界与插值
    const Vec3f a(0.3f, 0.02f, -0.04f);
    const Vec3f b(0.7f, 0.10f, 0.08f);
    const Vec3f b0 = BlendOklab(a, b, 0.0f);
    const Vec3f b1 = BlendOklab(a, b, 1.0f);
    const Vec3f bm = BlendOklab(a, b, 0.25f);
    Check(std::fabs(b0.r - a.r) == 0.0f && std::fabs(b1.r - b.r) == 0.0f &&
              std::fabs(bm.r - 0.4f) < 1e-6f && std::fabs(bm.b - (-0.01f)) < 1e-6f,
          "G3.4 BlendOklab interpolates linearly with exact endpoints");
}

// ---------------------------------------------------------------------------
// Gate 4: 红枫原色 CCT 双照度暗部暖偏解耦 (2800K vs 5500K 衰减 30%~50%)
// ---------------------------------------------------------------------------
void RunGate4DualIlluminantWarmDamp() {
    std::printf("\n[Gate 4] Red Maple CCT Dual-Illuminant Warm Bias Decoupling\n");
    char detail[256]{};

    const ParsedCubeLut warm_look = BuildWarmCreativeLook709Lut(33u);

    // 直接测试核心阻尼算子在暗部至中暗部 (L_b ∈ [0.05, 0.25]) 的衰减率
    const Vec3f lab_base_dark(0.15f, 0.01f, 0.02f);
    const Vec3f lab_look_warm(0.16f, 0.06f, 0.10f); // Δa=+0.05, Δb=+0.08

    const Vec3f out_5500 = ApplyDualIlluminantWarmDamp(lab_base_dark, lab_look_warm, 5500.0f);
    const Vec3f out_2800 = ApplyDualIlluminantWarmDamp(lab_base_dark, lab_look_warm, 2800.0f);

    const float db_5500 = out_5500.b - lab_base_dark.b;
    const float db_2800 = out_2800.b - lab_base_dark.b;
    const float atten_pct = (1.0f - db_2800 / db_5500) * 100.0f;

    std::snprintf(detail, sizeof(detail), "L_b=0.15 warm Δb attenuation = %.2f%% (expected 30%%~50%%)", atten_pct);
    CheckMsg(atten_pct >= 30.0f && atten_pct <= 50.0f && out_2800.g > lab_base_dark.g && out_2800.b > lab_base_dark.b,
             "G4.1 2800K dark warm bias attenuates 30%~50% without cyan inversion", detail);

    // 验证高光区 (L_b = 0.90) 几乎不受影响且不泛青
    const Vec3f lab_base_hi(0.90f, 0.00f, 0.01f);
    const Vec3f lab_look_hi(0.91f, 0.02f, 0.05f);
    const Vec3f hi_2800 = ApplyDualIlluminantWarmDamp(lab_base_hi, lab_look_hi, 2800.0f);
    const float hi_ratio = (hi_2800.b - lab_base_hi.b) / (lab_look_hi.b - lab_base_hi.b);
    std::snprintf(detail, sizeof(detail), "highlight retain ratio = %.4f", hi_ratio);
    CheckMsg(hi_ratio > 0.98f && hi_2800.b > lab_base_hi.b,
             "G4.2 Highlights remain untouched and free of cyan tint", detail);

    // 验证冷调暗部 (Teal shadows: Δa < 0, Δb < 0) 在 2700K 下 100% 不受干扰
    const Vec3f lab_look_cool(0.15f, -0.04f, -0.06f);
    const Vec3f cool_2700 = ApplyDualIlluminantWarmDamp(lab_base_dark, lab_look_cool, 2700.0f);
    Check(cool_2700.g == lab_look_cool.g && cool_2700.b == lab_look_cool.b,
          "G4.3 Cool shadow split-toning is completely preserved at 2700K");

    // 验证 Δa=0 边界连续性（无突变悬崖）
    const Vec3f look_pos(0.15f, +1e-4f, +0.08f);
    const Vec3f look_neg(0.15f, -1e-4f, +0.08f);
    const Vec3f d_pos = ApplyDualIlluminantWarmDamp(Vec3f(0.15f, 0.0f, 0.0f), look_pos, 2800.0f);
    const Vec3f d_neg = ApplyDualIlluminantWarmDamp(Vec3f(0.15f, 0.0f, 0.0f), look_neg, 2800.0f);
    Check(std::fabs(d_pos.b - d_neg.b) < 1e-5f && std::fabs(d_pos.g - d_neg.g) < 2e-4f,
          "G4.4 Damping is continuous across Δa=0 sign boundary");

    // 端到端 CCT=2800K vs CCT=5500K 接入强暖 Look LUT 验证暗部暖黄增量下降 30%~50%
    DualLutRecipeParams p_5500{};
    p_5500.look_lut = &warm_look;
    p_5500.ambient_cct_kelvin = 5500.0f;
    p_5500.skin_protect_strength = 0.0f; // 隔离测试纯双照度解耦
    p_5500.hk_density_strength = 0.0f;

    DualLutRecipeParams p_2800 = p_5500;
    p_2800.ambient_cct_kelvin = 2800.0f;

    DualLutRecipeParams p_nolook = p_5500;
    p_nolook.look_lut = nullptr;

    const Vec3f dark_hlg(0.09f, 0.09f, 0.09f); // 暗部场景输入 (L_b ≈ 0.217, 落入暗部至中暗部解耦窗口)
    const Vec3f out_ref = EvaluateFullColorPipelinePoint(dark_hlg, p_nolook);
    const Vec3f out_lut_5500 = EvaluateFullColorPipelinePoint(dark_hlg, p_5500);
    const Vec3f out_lut_2800 = EvaluateFullColorPipelinePoint(dark_hlg, p_2800);

    const Vec3f lab_e_ref  = Linear709ToOklab(Vec3f(Bt1886ToLinear(out_ref.r), Bt1886ToLinear(out_ref.g), Bt1886ToLinear(out_ref.b)));
    const Vec3f lab_e_5500 = Linear709ToOklab(Vec3f(Bt1886ToLinear(out_lut_5500.r), Bt1886ToLinear(out_lut_5500.g), Bt1886ToLinear(out_lut_5500.b)));
    const Vec3f lab_e_2800 = Linear709ToOklab(Vec3f(Bt1886ToLinear(out_lut_2800.r), Bt1886ToLinear(out_lut_2800.g), Bt1886ToLinear(out_lut_2800.b)));

    const float e2e_atten = (1.0f - (lab_e_2800.b - lab_e_ref.b) / (lab_e_5500.b - lab_e_ref.b)) * 100.0f;
    std::snprintf(detail, sizeof(detail), "E2E dark warm Δb attenuation = %.2f%%", e2e_atten);
    CheckMsg(e2e_atten >= 30.0f && e2e_atten <= 50.0f,
             "G4.5 End-to-end 2800K warm Look LUT achieves 30%~50% shadow warm damping", detail);
}

// ---------------------------------------------------------------------------
// Gate 5: 夹心式自然肤色保护连续性与明度保真校验
// ---------------------------------------------------------------------------
void RunGate5SandwichSkinProtection() {
    std::printf("\n[Gate 5] Sandwich Skin Protection Continuity & Contrast Preservation\n");
    char detail[256]{};

    // 1. 中心锚点检验 (L=0.68, C=0.09, h=42°)
    const Oklch base_center{0.68f, 0.09f, 42.0f * kPi / 180.0f};
    const Vec3f lab_base_center = OklchToOklab(base_center);
    const Oklch look_shifted{0.74f, 0.16f, 80.0f * kPi / 180.0f};
    const Vec3f lab_look_shifted = OklchToOklab(look_shifted);

    const Vec3f prot_center = ApplySandwichSkinProtection(lab_base_center, lab_look_shifted, 0.75f);
    const Oklch prot_lch = OklabToOklch(prot_center);
    const float expected_c = 0.16f + 0.75f * (0.09f - 0.16f);
    const float expected_h = (80.0f + 0.75f * (42.0f - 80.0f)) * kPi / 180.0f;

    std::snprintf(detail, sizeof(detail), "L_prot=%.6f (L_look=%.6f), dC=%.2e, dh=%.2e",
                  prot_lch.l, look_shifted.l, std::fabs(prot_lch.c - expected_c), std::fabs(prot_lch.h - expected_h));
    CheckMsg(std::fabs(prot_lch.l - look_shifted.l) < 1e-6f &&
                 std::fabs(prot_lch.c - expected_c) < 1e-5f &&
                 std::fabs(prot_lch.h - expected_h) < 1e-5f,
             "G5.1 Skin center applies exact beta=0.75 chroma/hue protection & 100% preserves L_look", detail);

    // 2. 0° -> 360° 色相环全扫描连续性、C1 边界平滑度与跨 ±180° 分支环绕
    constexpr int kSteps = 3600; // 每步 0.1°
    float max_step_jump = 0.0f;
    float max_l_drift = 0.0f;
    float max_slope_jump = 0.0f;
    Vec3f prev_out{};
    Vec3f prev2_out{};

    for (int i = 0; i <= kSteps; ++i) {
        const float deg = (static_cast<float>(i) / static_cast<float>(kSteps)) * 360.0f;
        const float rad = deg * kPi / 180.0f;
        const Vec3f lab_b = OklchToOklab({0.68f, 0.09f, rad});
        // 创意色相整体偏移 +35° 并加高对比、高饱和
        const Vec3f lab_lk = OklchToOklab({0.62f, 0.15f, rad + 35.0f * kPi / 180.0f});
        const Vec3f out = ApplySandwichSkinProtection(lab_b, lab_lk, 0.80f);
        max_l_drift = std::max(max_l_drift, std::fabs(out.r - lab_lk.r));

        if (i >= 1) {
            const float step_dist = std::sqrt(
                (out.g - prev_out.g) * (out.g - prev_out.g) +
                (out.b - prev_out.b) * (out.b - prev_out.b));
            max_step_jump = std::max(max_step_jump, step_dist);
        }
        if (i >= 2) {
            // 二阶有限差分：检验 0.1° 步长下无折角（C1 连续性）
            const float d2_a = out.g - 2.0f * prev_out.g + prev2_out.g;
            const float d2_b = out.b - 2.0f * prev_out.b + prev2_out.b;
            const float d2_mag = std::sqrt(d2_a * d2_a + d2_b * d2_b);
            max_slope_jump = std::max(max_slope_jump, d2_mag);
        }
        prev2_out = prev_out;
        prev_out = out;
    }
    std::snprintf(detail, sizeof(detail), "max_L_drift=%.2e, max_0.1deg_step=%.2e, max_d2=%.2e",
                  max_l_drift, max_step_jump, max_slope_jump);
    CheckMsg(max_l_drift < 1e-6f && max_step_jump < 1e-3f && max_slope_jump < 5e-5f,
             "G5.2 0..360 deg hue sweep is C1 continuous with zero branch-cut jump", detail);

    // 3. 纯灰奇点防护 (C_look = 0 黑白风格 LUT 叠加在肤色上)
    const Vec3f bw_look(0.65f, 0.0f, 0.0f);
    const Vec3f prot_bw = ApplySandwichSkinProtection(lab_base_center, bw_look, 0.75f);
    const Oklch prot_bw_lch = OklabToOklch(prot_bw);
    Check(IsFiniteVec3(prot_bw) &&
              std::fabs(prot_bw_lch.c - 0.75f * 0.09f) < 1e-5f &&
              std::fabs(prot_bw_lch.h - 42.0f * kPi / 180.0f) < 1e-4f,
          "G5.3 Zero-chroma Look LUT uses singularity-free Cartesian blend preserving skin hue");

    // 4. 红队对抗用例: C_look 跨过 1e-4 以及 0..0.03 平滑门控无阶跃跳变
    const Vec3f look_lo = OklchToOklab({0.68f, 0.999e-4f, 200.0f * kPi / 180.0f});
    const Vec3f look_hi = OklchToOklab({0.68f, 1.001e-4f, 200.0f * kPi / 180.0f});
    const Vec3f prot_lo = ApplySandwichSkinProtection(lab_base_center, look_lo, 0.75f);
    const Vec3f prot_hi = ApplySandwichSkinProtection(lab_base_center, look_hi, 0.75f);
    const float jump_1e4 = std::hypot(prot_hi.g - prot_lo.g, prot_hi.b - prot_lo.b);

    float max_c_scan_step = 0.0f;
    Vec3f prev_c_out = ApplySandwichSkinProtection(lab_base_center, Vec3f(0.68f, 0.0f, 0.0f), 0.75f);
    for (int i = 1; i <= 300; ++i) {
        const float c_val = static_cast<float>(i) * 1e-4f; // 1e-4 .. 0.03
        const Vec3f lk = OklchToOklab({0.68f, c_val, 200.0f * kPi / 180.0f});
        const Vec3f cur = ApplySandwichSkinProtection(lab_base_center, lk, 0.75f);
        max_c_scan_step = std::max(max_c_scan_step, std::hypot(cur.g - prev_c_out.g, cur.b - prev_c_out.b));
        prev_c_out = cur;
    }
    std::snprintf(detail, sizeof(detail), "jump@1e-4=%.2e, max_step_0..0.03=%.2e", jump_1e4, max_c_scan_step);
    CheckMsg(jump_1e4 < 1e-5f && max_c_scan_step < 1e-3f,
             "G5.4 Low-chroma C_look crossing 1e-4..0.03 is strictly continuous (zero jump)", detail);

    // 5. 红队对抗用例: 120° 满血保色度 + 170°..190° 跨反相 (±180°) 无翻转跳变
    const Vec3f look_120 = OklchToOklab({0.68f, 0.09f, (42.0f + 120.0f) * kPi / 180.0f});
    const Vec3f prot_120 = ApplySandwichSkinProtection(lab_base_center, look_120, 0.75f);
    const Oklch prot_120_lch = OklabToOklch(prot_120);

    float max_anti_step = 0.0f;
    Vec3f prev_anti{};
    for (int i = 0; i <= 200; ++i) {
        const float dh_deg = 170.0f + static_cast<float>(i) * 0.1f; // 170°..190°
        const Vec3f lk = OklchToOklab({0.68f, 0.09f, (42.0f + dh_deg) * kPi / 180.0f});
        const Vec3f cur = ApplySandwichSkinProtection(lab_base_center, lk, 0.75f);
        if (i >= 1) {
            max_anti_step = std::max(max_anti_step, std::hypot(cur.g - prev_anti.g, cur.b - prev_anti.b));
        }
        prev_anti = cur;
    }
    std::snprintf(detail, sizeof(detail), "C@120deg=%.4f (expected 0.0900), max_anti_0.1deg_step=%.2e",
                  prot_120_lch.c, max_anti_step);
    CheckMsg(std::fabs(prot_120_lch.c - 0.09f) < 1e-4f && max_anti_step < 5e-4f,
             "G5.5 Preserves full chroma at 120 deg and crosses 180 deg antipode without flip", detail);

    // 6. F03 归一化单侧一阶导数与步长减半收敛检验（验证 C1 连续性：肤色椭球边界 L=0.96, C=0.165, h=70° 与软肩 0.75）
    auto measure_max_slope_gap = [](auto&& eval_fn, float x0, float step) -> float {
        const Vec3f ym = eval_fn(x0 - step);
        const Vec3f y0 = eval_fn(x0);
        const Vec3f yp = eval_fn(x0 + step);
        const float dl = (yp.r - y0.r) - (y0.r - ym.r);
        const float da = (yp.g - y0.g) - (y0.g - ym.g);
        const float db = (yp.b - y0.b) - (y0.b - ym.b);
        return std::sqrt(dl * dl + da * da + db * db) / step; // 归一化单侧一阶导数差 |f'_+ - f'_-|
    };

    const Vec3f look_diff = OklchToOklab({0.64f, 0.16f, 80.0f * kPi / 180.0f});
    auto eval_l_bound = [&](float l_val) {
        return ApplySandwichSkinProtection(OklchToOklab({l_val, 0.09f, 42.0f * kPi / 180.0f}), look_diff, 0.75f);
    };
    auto eval_c_bound = [&](float c_val) {
        return ApplySandwichSkinProtection(OklchToOklab({0.68f, c_val, 42.0f * kPi / 180.0f}), look_diff, 0.75f);
    };
    auto eval_h_bound = [&](float h_deg) {
        return ApplySandwichSkinProtection(OklchToOklab({0.68f, 0.09f, h_deg * kPi / 180.0f}), look_diff, 0.75f);
    };
    auto eval_shoulder_bound = [](float peak_val) {
        return ApplyGentleHighlightShoulder709(Vec3f(peak_val, 0.50f, 0.30f));
    };

    const float gap_l_coarse = measure_max_slope_gap(eval_l_bound, 0.96f, 2e-3f);
    const float gap_l_fine   = measure_max_slope_gap(eval_l_bound, 0.96f, 1e-3f);
    const float gap_c_coarse = measure_max_slope_gap(eval_c_bound, 0.165f, 1e-3f);
    const float gap_c_fine   = measure_max_slope_gap(eval_c_bound, 0.165f, 5e-4f);
    const float gap_h_coarse = measure_max_slope_gap(eval_h_bound, 70.0f, 0.2f);
    const float gap_h_fine   = measure_max_slope_gap(eval_h_bound, 70.0f, 0.1f);
    const float gap_s_coarse = measure_max_slope_gap(eval_shoulder_bound, 0.75f, 1e-3f);
    const float gap_s_fine   = measure_max_slope_gap(eval_shoulder_bound, 0.75f, 5e-4f);

    const bool c1_converged =
        (gap_l_fine < gap_l_coarse * 0.65f && gap_l_fine < 0.10f) &&
        (gap_c_fine < gap_c_coarse * 0.65f && gap_c_fine < 0.25f) &&
        (gap_h_fine < gap_h_coarse * 0.65f && gap_h_fine < 5e-4f) &&
        (gap_s_fine < gap_s_coarse * 0.65f && gap_s_fine < 5e-3f);
    std::snprintf(detail, sizeof(detail),
                  "d_slope(L/C/h/sh): %.3e->%.3e / %.3e->%.3e / %.3e->%.3e / %.3e->%.3e",
                  gap_l_coarse, gap_l_fine, gap_c_coarse, gap_c_fine,
                  gap_h_coarse, gap_h_fine, gap_s_coarse, gap_s_fine);
    CheckMsg(c1_converged, "G5.6 Normalized one-sided derivative gaps converge linearly to 0 (C1 verified)", detail);
}

// ---------------------------------------------------------------------------
// Gate 6: H-K 减色法染料密度 & 三模式可插拔 ODT + 恒定色相色域压缩
// ---------------------------------------------------------------------------
void RunGate6HkAndPluggableOdt() {
    std::printf("\n[Gate 6] H-K Subtractive Dye Density & Pluggable 3-Mode ODT\n");
    char detail[256]{};

    // 1. H-K 减色法: 中性灰零改变; 高饱和蓝/品红沉降幅度 > 黄/肤色
    const Vec3f hk_grey = ApplyHkSubtractiveDensity(Vec3f(0.55f, 0.0f, 0.0f), 0.25f);
    Check(std::fabs(hk_grey.r - 0.55f) == 0.0f, "G6.1 H-K density leaves neutral grey untouched");

    const Vec3f lab_blue = OklchToOklab({0.60f, 0.22f, 264.0f * kPi / 180.0f});
    const Vec3f lab_yel  = OklchToOklab({0.60f, 0.22f, 100.0f * kPi / 180.0f});
    const Vec3f lab_skin = OklchToOklab({0.68f, 0.09f,  42.0f * kPi / 180.0f});

    const Vec3f d_blue = ApplyHkSubtractiveDensity(lab_blue, 0.35f);
    const Vec3f d_yel  = ApplyHkSubtractiveDensity(lab_yel,  0.35f);
    const Vec3f d_skin = ApplyHkSubtractiveDensity(lab_skin, 0.35f);

    const float drop_blue = lab_blue.r - d_blue.r;
    const float drop_yel  = lab_yel.r  - d_yel.r;
    const float drop_skin = (lab_skin.r - d_skin.r) / lab_skin.r;
    std::snprintf(detail, sizeof(detail), "blue_drop=%.4f > yel_drop=%.4f, skin_rel_drop=%.2f%%",
                  drop_blue, drop_yel, drop_skin * 100.0f);
    CheckMsg(drop_blue > drop_yel && drop_yel > 0.0f && drop_skin < 0.01f,
             "G6.2 H-K deepens vivid blue more than yellow while keeping skin translucent", detail);

    // 2. 恒定色相色域压缩: 域内无损，域外保持亮度 Y 与 Rec.709 色相比例 (c - Y)
    const Vec3f in_gamut(0.42f, 0.65f, 0.19f);
    const Vec3f in_pass = GamutCompressConstantHue709(in_gamut);
    Check(in_pass.r == in_gamut.r && in_pass.g == in_gamut.g && in_pass.b == in_gamut.b,
          "G6.3 Constant-hue gamut compression is bit-exact passthrough inside [0,1]^3");

    const Vec3f oob(-0.18f, 0.85f, 0.95f);
    const float y_orig = 0.2126390059f * oob.r + 0.7151686788f * oob.g + 0.0721923154f * oob.b;
    const Vec3f comp = GamutCompressConstantHue709(oob);
    const float y_comp = 0.2126390059f * comp.r + 0.7151686788f * comp.g + 0.0721923154f * comp.b;
    // 检验等色相共线性: (comp - Y) 与 (oob - Y) 平行
    const float scale_g = (comp.g - y_comp) / (oob.g - y_orig);
    const float scale_b = (comp.b - y_comp) / (oob.b - y_orig);
    Check(comp.r >= 0.0f && comp.r <= 1.0f && comp.g <= 1.0f && comp.b <= 1.0f &&
              std::fabs(y_comp - y_orig) < 1e-5f && std::fabs(scale_g - scale_b) < 1e-5f,
          "G6.4 Out-of-gamut color compresses into [0,1]^3 with constant hue and luminance");

    // 3. ODT 软肩归白脱色 [T_knee=0.82, 1.0]
    DualLutRecipeParams p_sdr{};
    p_sdr.odt_mode = OdtOutputMode::kSdrRec709Filmic;
    p_sdr.highlight_knee_t = 0.82f;
    p_sdr.highlight_desat_eta = 0.65f;

    const Vec3f mid_col = OklchToOklab({0.65f, 0.08f, 30.0f * kPi / 180.0f});
    const Vec3f hi_col  = OklchToOklab({0.95f, 0.08f, 30.0f * kPi / 180.0f});

    const Vec3f out_mid = ApplyPluggableOdt(mid_col, p_sdr);
    const Vec3f out_hi  = ApplyPluggableOdt(hi_col,  p_sdr);
    const Oklch back_mid = OklabToOklch(Linear709ToOklab(Vec3f(
        Bt1886ToLinear(out_mid.r), Bt1886ToLinear(out_mid.g), Bt1886ToLinear(out_mid.b))));
    const Oklch back_hi = OklabToOklch(Linear709ToOklab(Vec3f(
        Bt1886ToLinear(out_hi.r), Bt1886ToLinear(out_hi.g), Bt1886ToLinear(out_hi.b))));

    std::snprintf(detail, sizeof(detail), "C_mid=%.4f (expected 0.0800), C_hi=%.4f < 0.0800", back_mid.c, back_hi.c);
    CheckMsg(std::fabs(back_mid.c - 0.08f) < 1e-4f && back_hi.c < 0.055f && back_hi.c > 0.02f,
             "G6.5 Filmic SDR ODT preserves chroma below T_knee and desaturates highlights toward white", detail);

    // 4. V2.0 纯净 V-Log 模式短路 Steps 4~7 校验
    DualLutRecipeParams p_vlog{};
    p_vlog.idt_mode = IdtBaseplateMode::kMaster10BitHlg;
    p_vlog.odt_mode = OdtOutputMode::kPureVLog10Bit;
    const float hlg_mid = 0.378259f; // BT.2408 18% 灰对应 HLG 电平 -> V-Log(0.18) = 0.423311
    const Vec3f vlog_mid = EvaluateFullColorPipelinePoint(Vec3f(hlg_mid, hlg_mid, hlg_mid), p_vlog);
    std::snprintf(detail, sizeof(detail), "V-Log mid-grey out = %.6f (expected 0.423311)", vlog_mid.r);
    CheckMsg(std::fabs(vlog_mid.r - 0.423311f) < 2e-5f,
             "G6.6 Pure V-Log ODT short-circuits LMT and outputs exact 0.4233 mid-grey", detail);

    // 5. H-K 无查表魔数 C^1.6 与 Pade[3/3] exp(-x) 对撞 double std::pow/std::exp 参考值
    double max_hk_err = 0.0;
    const double peak_rad = 275.0 * 3.14159265358979323846 / 180.0;
    const float ks[] = {0.0f, 0.25f, 0.60f, 1.50f};
    const float cs[] = {1e-5f, 1e-3f, 0.02f, 0.09f, 0.22f, 0.35f, 0.45f};
    for (float k : ks) {
        for (float c : cs) {
            for (int ih = 0; ih < 36; ++ih) {
                const double h = static_cast<double>(ih) * (3.14159265358979323846 / 18.0);
                const float a = static_cast<float>(c * std::cos(h));
                const float b = static_cast<float>(c * std::sin(h));
                const Vec3f out = ApplyHkSubtractiveDensity(Vec3f(0.65f, a, b), k);
                const double c_real = std::hypot(static_cast<double>(a), static_cast<double>(b));
                const double h_real = std::atan2(static_cast<double>(b), static_cast<double>(a));
                const double w_hue_ref = 1.0 + 0.25 * std::cos(h_real - peak_rad);
                const double l_ref = 0.65 * std::exp(-static_cast<double>(k) * std::pow(c_real, 1.6) * w_hue_ref);
                max_hk_err = std::max(max_hk_err, std::fabs(static_cast<double>(out.r) - l_ref));
            }
        }
    }
    std::snprintf(detail, sizeof(detail), "max algebraic H-K err vs double pow/exp = %.2e", max_hk_err);
    CheckMsg(max_hk_err < 1e-6,
             "G6.7 Algebraic H-K (x^(-1/5) + Pade[3/3]) matches double pow/exp within 1e-6", detail);
}

// ---------------------------------------------------------------------------
// Gate 7: NaN/Inf 混沌注入防御 & 33^3 Step 4 耗时预估微基准
// ---------------------------------------------------------------------------
void RunGate7ChaosAndThroughputPreview() {
    std::printf("\n[Gate 7] NaN/Inf Chaos Defense & 33^3 LMT+ODT Throughput Preview\n");
    char detail[256]{};

    const float nan_v = std::numeric_limits<float>::quiet_NaN();
    const float inf_v = std::numeric_limits<float>::infinity();

    DualLutRecipeParams chaos{};
    chaos.wb_ab_offset = nan_v;
    chaos.wb_gm_offset = -inf_v;
    chaos.ambient_cct_kelvin = nan_v;
    chaos.skin_protect_strength = inf_v;
    chaos.hk_density_strength = nan_v;
    chaos.highlight_knee_t = -inf_v;
    chaos.highlight_desat_eta = nan_v;
    chaos.base_opacity = inf_v;
    chaos.look_opacity = nan_v;

    const Vec3f c_nan(nan_v, inf_v, -inf_v);
    const Vec3f r_out = EvaluateFullColorPipelinePoint(c_nan, chaos);
    const Vec3f r_d   = ApplyDualIlluminantWarmDamp(c_nan, c_nan, nan_v);
    const Vec3f r_s   = ApplySandwichSkinProtection(c_nan, Vec3f(0.6f, 0.05f, 0.05f), nan_v);
    const Vec3f r_hk  = ApplyHkSubtractiveDensity(c_nan, nan_v);
    const Vec3f r_odt = ApplyPluggableOdt(c_nan, chaos);

    const bool all_finite = IsFiniteVec3(r_out) && IsFiniteVec3(r_d) &&
                            IsFiniteVec3(r_s) && IsFiniteVec3(r_hk) && IsFiniteVec3(r_odt);
    Check(all_finite, "G7.1 Zero NaN/Inf leakage under full chaos parameter & input injection");

    // 33^3 晶格点 LMT+ODT 吞吐基准 (无外部 LUT 直通路, 供 Step 5 < 1.2ms 预算预估)
    DualLutRecipeParams perf_p{};
    perf_p.idt_mode = IdtBaseplateMode::kMaster10BitHlg;
    perf_p.odt_mode = OdtOutputMode::kSdrRec709Filmic;
    perf_p.wb_ab_offset = 0.25f;
    perf_p.wb_gm_offset = -0.15f;
    perf_p.ambient_cct_kelvin = 3200.0f;

    std::vector<Vec3f> grid_in(35937u);
    for (uint32_t ib = 0u; ib < 33u; ++ib) {
        const float b = static_cast<float>(ib) / 32.0f;
        for (uint32_t ig = 0u; ig < 33u; ++ig) {
            const float g = static_cast<float>(ig) / 32.0f;
            for (uint32_t ir = 0u; ir < 33u; ++ir) {
                const float r = static_cast<float>(ir) / 32.0f;
                const size_t idx = (static_cast<size_t>(ib) * 33u + ig) * 33u + ir;
                grid_in[idx] = Vec3f(HlgInverseOetf(r) * 3.7741f,
                                     HlgInverseOetf(g) * 3.7741f,
                                     HlgInverseOetf(b) * 3.7741f);
            }
        }
    }

    const Mat3f m_wb = PrecomputeCat16WbMatrix(perf_p.wb_ab_offset, perf_p.wb_gm_offset, ColorSpaceId::kLinearRec709);
    const Mat3f m_2020_to_709 = GetColorSpaceMatrix(ColorSpaceId::kLinearBt2020, ColorSpaceId::kLinearRec709);
    const Mat3f m_merged = lut_engine::color::MatMul3(m_wb, m_2020_to_709);

    volatile float sink = 0.0f;
    std::vector<double> run_ms;
    for (int round = 0; round < 11; ++round) {
        const auto t0 = std::chrono::steady_clock::now();
        float acc = 0.0f;
        for (const Vec3f& lin2020 : grid_in) {
            const Vec3f c_wb = m_merged.Apply(lin2020);
            const Vec3f ref709 = ApplyGentleHighlightShoulder709(c_wb);
            const Vec3f lab_base = Linear709ToOklab(ref709);
            const Vec3f lab_damped = ApplyDualIlluminantWarmDamp(lab_base, lab_base, perf_p.ambient_cct_kelvin);
            const Vec3f lab_prot = ApplySandwichSkinProtection(lab_base, lab_damped, perf_p.skin_protect_strength);
            const Vec3f lab_dense = ApplyHkSubtractiveDensity(lab_prot, perf_p.hk_density_strength);
            const Vec3f out = ApplyPluggableOdt(lab_dense, perf_p);
            acc += out.r + out.g + out.b;
        }
        const auto t1 = std::chrono::steady_clock::now();
        sink = acc;
        run_ms.push_back(std::chrono::duration<double, std::milli>(t1 - t0).count());
    }
    std::sort(run_ms.begin(), run_ms.end());
    const double median_ms = run_ms[run_ms.size() / 2u];
    (void)sink;
    std::snprintf(detail, sizeof(detail), "median 35,937-node LMT+ODT = %.3f ms (Sanity limit < 100 ms)", median_ms);
    CheckMsg(median_ms < 100.0, "G7.2 33^3 LMT+ODT throughput benchmark completed cleanly", detail);
}

// ---------------------------------------------------------------------------
// Gate 8: F02 跨品牌相机色域独立彩色 Oracle + 官方负值 Toe 回归门禁
// ---------------------------------------------------------------------------
void RunGate8CrossBrandCameraGamutOracle() {
    std::printf("\n[Gate 8] Cross-Brand Camera Gamut Color Oracle & Vendor Negative Toes\n");
    char detail[256]{};

    struct Primaries {
        double rx, ry, gx, gy, bx, by;
    };
    auto invert3x3 = [](const double m[9], double out[9]) {
        const double a = m[0], b = m[1], c = m[2];
        const double d = m[3], e = m[4], f = m[5];
        const double g = m[6], h = m[7], k = m[8];
        const double A = e * k - f * h, B = -(d * k - f * g), C = d * h - e * g;
        const double D = -(b * k - c * h), E = a * k - c * g, F = -(a * h - b * g);
        const double G = b * f - c * e, H = -(a * f - c * d), K = a * e - b * d;
        const double inv_det = 1.0 / (a * A + b * B + c * C);
        out[0] = A * inv_det; out[1] = D * inv_det; out[2] = G * inv_det;
        out[3] = B * inv_det; out[4] = E * inv_det; out[5] = H * inv_det;
        out[6] = C * inv_det; out[7] = F * inv_det; out[8] = K * inv_det;
    };
    auto rgb_to_xyz = [&](const Primaries& p, double out[9]) {
        const double base[9] = {
            p.rx / p.ry, p.gx / p.gy, p.bx / p.by,
            1.0, 1.0, 1.0,
            (1.0 - p.rx - p.ry) / p.ry, (1.0 - p.gx - p.gy) / p.gy, (1.0 - p.bx - p.by) / p.by
        };
        double inv[9]{};
        invert3x3(base, inv);
        const double wx = 0.3127 / 0.3290, wy = 1.0, wz = (1.0 - 0.3127 - 0.3290) / 0.3290;
        const double s[3] = {
            inv[0] * wx + inv[1] * wy + inv[2] * wz,
            inv[3] * wx + inv[4] * wy + inv[5] * wz,
            inv[6] * wx + inv[7] * wy + inv[8] * wz
        };
        for (int r = 0; r < 3; ++r) {
            for (int c = 0; c < 3; ++c) {
                out[r * 3 + c] = base[r * 3 + c] * s[c];
            }
        }
    };
    auto convert_rgb = [&](const Primaries& src_p, const Primaries& dst_p, const double v[3], double out[3]) {
        double src_xyz[9]{}, dst_xyz[9]{}, xyz_dst[9]{};
        rgb_to_xyz(src_p, src_xyz);
        rgb_to_xyz(dst_p, dst_xyz);
        invert3x3(dst_xyz, xyz_dst);
        double xyz[3]{};
        for (int i = 0; i < 3; ++i) {
            xyz[i] = src_xyz[i * 3 + 0] * v[0] + src_xyz[i * 3 + 1] * v[1] + src_xyz[i * 3 + 2] * v[2];
        }
        for (int i = 0; i < 3; ++i) {
            out[i] = xyz_dst[i * 3 + 0] * xyz[0] + xyz_dst[i * 3 + 1] * xyz[1] + xyz_dst[i * 3 + 2] * xyz[2];
        }
    };

    constexpr Primaries kVGamutP  = {0.7300, 0.2800, 0.1650, 0.8400, 0.1000, -0.0300};
    constexpr Primaries kSG3CineP = {0.7660, 0.2750, 0.2250, 0.8000, 0.0890, -0.0870};
    constexpr Primaries kSG3P     = {0.7300, 0.2800, 0.1400, 0.8550, 0.1000, -0.0500};
    constexpr Primaries kBt2020P  = {0.7080, 0.2920, 0.1700, 0.7970, 0.1310,  0.0460};
    constexpr Primaries kFGamutCP = {0.7347, 0.2653, 0.0263, 0.9737, 0.1173, -0.0224};
    constexpr Primaries kAwg3P    = {0.6840, 0.3130, 0.2210, 0.8480, 0.0861, -0.1020};
    constexpr Primaries kAwg4P    = {0.7347, 0.2653, 0.1424, 0.8576, 0.0991, -0.0308};
    constexpr Primaries kDGamutP  = {0.7100, 0.3100, 0.2100, 0.8800, 0.0900, -0.0800};

    auto oracle_encode = [](double x, KnownLogCurveId id) -> double {
        auto cl01 = [](double v) { return v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v); };
        switch (id) {
            case KnownLogCurveId::kPanasonicVLog:
                return cl01(x < 0.01 ? (5.6 * x + 0.125) : (0.241514 * std::log10(x + 0.00873) + 0.598206));
            case KnownLogCurveId::kSonySLog3:
                return cl01(x >= 0.01125 ? ((420.0 + std::log10((x + 0.01) / 0.19) * 261.5) / 1023.0)
                                         : ((x * (171.2102946929 - 95.0) / 0.01125 + 95.0) / 1023.0));
            case KnownLogCurveId::kFujiFLog2:
                return cl01(x >= 0.000889 ? (0.245281 * std::log10(5.555556 * x + 0.064829) + 0.384316)
                                          : (8.799461 * x + 0.092864));
            case KnownLogCurveId::kArriLogC4: {
                const double kA = (262144.0 - 16.0) / 117.45;
                const double kB = (1023.0 - 95.0) / 1023.0;
                const double kC = 95.0 / 1023.0;
                const double kT = (std::pow(2.0, 6.0 - 14.0 * kC / kB) - 64.0) / kA;
                return x < kT ? 0.0 : cl01(((std::log2(kA * x + 64.0) - 6.0) / 14.0) * kB + kC);
            }
            case KnownLogCurveId::kArriLogC3:
                return cl01(x > 0.010591 ? (0.247190 * std::log10(5.555556 * x + 0.052272) + 0.385537)
                                         : (5.367655 * x + 0.092809));
            case KnownLogCurveId::kAppleLog:
                if (x >= 0.01) return cl01(0.08550479 * std::log2(x + 0.00964052) + 0.69336945);
                if (x >= -0.05641088) return cl01(47.28711236 * (x + 0.05641088) * (x + 0.05641088));
                return 0.0;
            case KnownLogCurveId::kDjiDLog:
                return cl01(x > 0.0078 ? (0.256663 * std::log10(0.9892 * x + 0.0108) + 0.584555)
                                       : (6.025 * x + 0.0929));
            case KnownLogCurveId::kNikonNLog:
                if (x < -0.0075) return 0.0;
                return cl01(x < 0.328 ? (650.0 * std::cbrt(x + 0.0075) / 1023.0)
                                      : ((150.0 * std::log(x) + 619.0) / 1023.0));
            default:
                return 0.0;
        }
    };

    const Vec3f sample_vg(0.40f, 0.08f, 0.02f);
    const double sample_vg_d[3] = {0.40, 0.08, 0.02};

    auto make_tech_lut = [](KnownLogCurveId curve, CameraGamutId gamut, GamutDetectSource src) {
        ParsedCubeLut lut{};
        lut.dimension = 2u;
        lut.detected_role = LutRoleType::kTechnicalBaseLog;
        lut.detected_curve_id = curve;
        lut.detected_input_gamut = gamut;
        lut.detected_gamut_source = src;
        lut.UpdateDomainInvSpan();
        return lut;
    };

    struct GamutOracleCase {
        const char* name;
        KnownLogCurveId curve;
        CameraGamutId gamut;
        GamutDetectSource src;
        Primaries prim;
    };
    const GamutOracleCase cases[] = {
        {"Panasonic V-Log / V-Gamut",     KnownLogCurveId::kPanasonicVLog, CameraGamutId::kVGamut,         GamutDetectSource::kExplicitKeyword,        kVGamutP},
        {"Sony S-Log3 / S-Gamut3.Cine",   KnownLogCurveId::kSonySLog3,     CameraGamutId::kSGamut3Cine,    GamutDetectSource::kExplicitKeyword,        kSG3CineP},
        {"Sony S-Log3 / S-Gamut3",        KnownLogCurveId::kSonySLog3,     CameraGamutId::kSGamut3,        GamutDetectSource::kExplicitKeyword,        kSG3P},
        {"Fuji F-Log2 / BT.2020",         KnownLogCurveId::kFujiFLog2,     CameraGamutId::kBt2020,         GamutDetectSource::kCurveDefaultAssumption, kBt2020P},
        {"Fuji F-Log2 C / F-Gamut C",     KnownLogCurveId::kFujiFLog2,     CameraGamutId::kFGamutC,        GamutDetectSource::kExplicitKeyword,        kFGamutCP},
        {"ARRI LogC3 / AWG3",             KnownLogCurveId::kArriLogC3,     CameraGamutId::kArriWideGamut3, GamutDetectSource::kCurveDefaultAssumption, kAwg3P},
        {"ARRI LogC4 / AWG4",             KnownLogCurveId::kArriLogC4,     CameraGamutId::kArriWideGamut4, GamutDetectSource::kCurveDefaultAssumption, kAwg4P},
        {"Apple Log / BT.2020",           KnownLogCurveId::kAppleLog,      CameraGamutId::kBt2020,         GamutDetectSource::kCurveDefaultAssumption, kBt2020P},
        {"Nikon N-Log / BT.2020",         KnownLogCurveId::kNikonNLog,     CameraGamutId::kBt2020,         GamutDetectSource::kCurveDefaultAssumption, kBt2020P},
        {"DJI D-Log / D-Gamut",           KnownLogCurveId::kDjiDLog,       CameraGamutId::kDGamut,         GamutDetectSource::kCurveDefaultAssumption, kDGamutP},
    };

    double worst_coord_err = 0.0;
    Vec3f coord_cine{}, coord_sg3{};
    for (const auto& tc : cases) {
        const ParsedCubeLut lut = make_tech_lut(tc.curve, tc.gamut, tc.src);
        const Vec3f actual = ComputeBaseLogLookupCoordinate(sample_vg, ColorSpaceId::kLinearVGamut, lut);
        double cam_d[3]{};
        convert_rgb(kVGamutP, tc.prim, sample_vg_d, cam_d);
        const double exp_r = oracle_encode(cam_d[0], tc.curve);
        const double exp_g = oracle_encode(cam_d[1], tc.curve);
        const double exp_b = oracle_encode(cam_d[2], tc.curve);
        const double err = (std::max)({std::fabs(actual.r - exp_r),
                                       std::fabs(actual.g - exp_g),
                                       std::fabs(actual.b - exp_b)});
        worst_coord_err = (std::max)(worst_coord_err, err);
        if (tc.gamut == CameraGamutId::kSGamut3Cine) coord_cine = actual;
        if (tc.gamut == CameraGamutId::kSGamut3)     coord_sg3 = actual;
    }
    const float cine_vs_sg3_diff = (std::max)({std::fabs(coord_cine.r - coord_sg3.r),
                                               std::fabs(coord_cine.g - coord_sg3.g),
                                               std::fabs(coord_cine.b - coord_sg3.b)});
    std::snprintf(detail, sizeof(detail), "worst oracle coord err=%.2e, SG3.Cine vs SG3 diff=%.4f",
                  worst_coord_err, cine_vs_sg3_diff);
    CheckMsg(worst_coord_err < 1e-5 && cine_vs_sg3_diff > 0.01f,
             "G8.1 All 10 camera curve+gamut combos match independent CIE xy oracle (<1e-5)", detail);

    // 验证显式覆写参数可将 S-Log3 默认假设 (Cine) 切换到 S-Gamut3
    const ParsedCubeLut slog3_default = make_tech_lut(
        KnownLogCurveId::kSonySLog3, CameraGamutId::kSGamut3Cine, GamutDetectSource::kCurveDefaultAssumption);
    const Vec3f overridden_coord = ComputeBaseLogLookupCoordinate(
        sample_vg, ColorSpaceId::kLinearVGamut, slog3_default, CameraGamutId::kSGamut3);
    Check(std::fabs(overridden_coord.r - coord_sg3.r) < 1e-6f &&
          std::fabs(overridden_coord.g - coord_sg3.g) < 1e-6f &&
          std::fabs(overridden_coord.b - coord_sg3.b) < 1e-6f,
          "G8.2 base_input_gamut_override cleanly switches S-Log3 gamut to S-Gamut3");

    // 验证官方负线性值 toe 语义（不再统一一刀切归零）
    using lut_engine::color::EncodeKnownLogCurve;
    const float apple_neg_in = EncodeKnownLogCurve(-0.02f, KnownLogCurveId::kAppleLog);
    const float apple_neg_lo = EncodeKnownLogCurve(-0.06f, KnownLogCurveId::kAppleLog);
    const float logc4_neg_in = EncodeKnownLogCurve(-0.01f, KnownLogCurveId::kArriLogC4);
    const float logc4_neg_lo = EncodeKnownLogCurve(-0.03f, KnownLogCurveId::kArriLogC4);
    const float slog3_neg    = EncodeKnownLogCurve(-0.01f, KnownLogCurveId::kSonySLog3);
    const float logc3_neg    = EncodeKnownLogCurve(-0.01f, KnownLogCurveId::kArriLogC3);
    const float nlog_neg_in  = EncodeKnownLogCurve(-0.005f, KnownLogCurveId::kNikonNLog);
    const float nlog_neg_lo  = EncodeKnownLogCurve(-0.01f, KnownLogCurveId::kNikonNLog);

    Check(std::fabs(apple_neg_in - static_cast<float>(oracle_encode(-0.02, KnownLogCurveId::kAppleLog))) < 1e-5f &&
          apple_neg_in > 0.0f && apple_neg_lo == 0.0f &&
          std::fabs(logc4_neg_in - static_cast<float>(oracle_encode(-0.01, KnownLogCurveId::kArriLogC4))) < 1e-5f &&
          logc4_neg_in > 0.0f && logc4_neg_lo == 0.0f &&
          std::fabs(slog3_neg - static_cast<float>(oracle_encode(-0.01, KnownLogCurveId::kSonySLog3))) < 1e-5f &&
          std::fabs(logc3_neg - static_cast<float>(oracle_encode(-0.01, KnownLogCurveId::kArriLogC3))) < 1e-5f &&
          std::fabs(nlog_neg_in - static_cast<float>(oracle_encode(-0.005, KnownLogCurveId::kNikonNLog))) < 1e-5f &&
          nlog_neg_in > 0.0f && nlog_neg_lo == 0.0f,
          "G8.3 Vendor-specific negative linear toes follow official whitepaper specifications");

    // Full-range anchors from the Sony S-Log2 transfer, with reflection input.
    for (auto encode : {EncodeKnownLogCurve, lut_engine::color::EncodeKnownLogCurveForBake}) {
        const auto slog2 = KnownLogCurveId::kSonySLog2;
        Check(encode(-0.1f, slog2) == 0.0f &&
              std::fabs(encode(-0.01f, slog2) - 0.054581258f) < 1e-7f &&
              std::fabs(encode(0.0f, slog2) - 0.088251292f) < 1e-7f &&
              std::fabs(encode(-1e-9f, slog2) - encode(2e-9f, slog2)) < 1e-7f,
              "G8.3 S-Log2 full-range black and signed toe are continuous");
    }
}

// ---------------------------------------------------------------------------
// Gate 9: F01 HDR 不透明度连续性 + O05 BT.2020 域外等亮度射线压缩
// ---------------------------------------------------------------------------
void RunGate9HdrContinuityAndBt2020GamutCompress() {
    std::printf("\n[Gate 9] HDR Opacity Continuity (F01) & BT.2020 Gamut Compression (O05)\n");
    char detail[256]{};

    // 构造 2x2x2 恒等 Rec.709 LUT 与 33^3 暖调 Look LUT
    ParsedCubeLut id_709_lut{};
    id_709_lut.dimension = 2u;
    id_709_lut.detected_role = LutRoleType::kCreativeLook709;
    id_709_lut.UpdateDomainInvSpan();
    id_709_lut.grid = {
        {0,0,0}, {1,0,0}, {0,1,0}, {1,1,0},
        {0,0,1}, {1,0,1}, {0,1,1}, {1,1,1}
    };
    const ParsedCubeLut warm_look = BuildWarmCreativeLook709Lut(33u);

    // 1. 组合支持契约检验
    DualLutRecipeParams p_sdr{};
    p_sdr.odt_mode = OdtOutputMode::kSdrRec709Filmic;
    p_sdr.base_lut = &id_709_lut;
    p_sdr.look_lut = &warm_look;

    DualLutRecipeParams p_hdr_plain{};
    p_hdr_plain.odt_mode = OdtOutputMode::kHdrRec2020Hlg;

    DualLutRecipeParams p_hdr_zero_op = p_hdr_plain;
    p_hdr_zero_op.base_lut = &id_709_lut;
    p_hdr_zero_op.base_opacity = 0.0f;
    p_hdr_zero_op.look_lut = &warm_look;
    p_hdr_zero_op.look_opacity = 0.0f;

    DualLutRecipeParams p_hdr_with_look = p_hdr_plain;
    p_hdr_with_look.look_lut = &id_709_lut;
    p_hdr_with_look.look_opacity = 0.5f;

    DualLutRecipeParams p_hdr_with_base = p_hdr_plain;
    p_hdr_with_base.base_lut = &id_709_lut;
    p_hdr_with_base.base_opacity = 0.5f;

    Check(IsRecipeCombinationSupported(p_sdr) &&
          IsRecipeCombinationSupported(p_hdr_plain) &&
          IsRecipeCombinationSupported(p_hdr_zero_op) &&
          !IsRecipeCombinationSupported(p_hdr_with_look) &&
          !IsRecipeCombinationSupported(p_hdr_with_base),
          "G9.1 IsRecipeCombinationSupported enforces V1.0 HDR display-LUT restriction");

    // 2. HDR 不透明度连续性扫描（覆盖无 Base / base_opacity=0 伴生路径 / 恒等 & 暖调 Look / 彩色高光）
    const float alphas[] = {0.0f, 1e-8f, 1e-6f, 1e-4f, 0.01f, 0.5f, 1.0f};
    const Vec3f hdr_inputs[] = {
        {1.0f, 1.0f, 1.0f},
        {1.0f, 0.6f, 0.2f},
        {0.3f, 0.3f, 0.3f},
    };
    const ParsedCubeLut* const looks[] = {&id_709_lut, &warm_look};
    float max_hdr_jump = 0.0f;
    for (const Vec3f& in_pt : hdr_inputs) {
        const Vec3f bypass = EvaluateFullColorPipelinePoint(in_pt, p_hdr_plain);
        for (int use_zero_base = 0; use_zero_base <= 1; ++use_zero_base) {
            for (const ParsedCubeLut* lk : looks) {
                for (float alpha : alphas) {
                    DualLutRecipeParams p_test = p_hdr_plain;
                    if (use_zero_base != 0) {
                        p_test.base_lut = &id_709_lut;
                        p_test.base_opacity = 0.0f;
                    }
                    p_test.look_lut = lk;
                    p_test.look_opacity = alpha;
                    const Vec3f out = EvaluateFullColorPipelinePoint(in_pt, p_test);
                    const float diff = (std::max)({std::fabs(out.r - bypass.r),
                                                   std::fabs(out.g - bypass.g),
                                                   std::fabs(out.b - bypass.b)});
                    max_hdr_jump = (std::max)(max_hdr_jump, diff);
                }
            }
        }
    }
    std::snprintf(detail, sizeof(detail), "max HDR opacity-sweep deviation from bypass = %.2e", max_hdr_jump);
    CheckMsg(max_hdr_jump < 1e-6f,
             "G9.2 HDR ODT has zero discontinuity across look_opacity sweep and base_opacity=0", detail);

    // 3. O05: BT.2020 等亮度射线压缩域内透传 & 域外保亮度保线性射线方向
    const Vec3f legal_2020(0.25f, 0.60f, 0.85f);
    const Vec3f pass_2020 = GamutCompressConstantHue2020(legal_2020);
    Check(pass_2020.r == legal_2020.r && pass_2020.g == legal_2020.g && pass_2020.b == legal_2020.b,
          "G9.3 GamutCompressConstantHue2020 is bit-exact passthrough inside [0,1]^3");

    // 与报告 O05 同款越界测试点 OKLCh(0.65, 0.40, 30 deg)
    const Vec3f oob_lab = OklchToOklab({0.65f, 0.40f, 30.0f * kPi / 180.0f});
    const Vec3f hlg_oob = ApplyPluggableOdt(oob_lab, p_hdr_plain);
    const float kappa = lut_engine::color::ResolvePathAKappa(p_hdr_plain.calib);
    const Vec3f lin2020_raw = lut_engine::color::TransformGamutRec709ToBt2020(OklabToLinear709(oob_lab));
    const Vec3f norm2020_raw(lin2020_raw.r / kappa, lin2020_raw.g / kappa, lin2020_raw.b / kappa);
    const Vec3f norm2020_out(
        HlgInverseOetf(hlg_oob.r), HlgInverseOetf(hlg_oob.g), HlgInverseOetf(hlg_oob.b));

    auto luma2020 = [](const Vec3f& v) {
        return 0.2627002120f * v.r + 0.6779980715f * v.g + 0.0593017165f * v.b;
    };
    const float y_in = luma2020(norm2020_raw);
    const float y_out = luma2020(norm2020_out);
    const float ray_scale_r = (norm2020_out.r - y_out) / (norm2020_raw.r - y_in);
    const float ray_scale_g = (norm2020_out.g - y_out) / (norm2020_raw.g - y_in);
    const float ray_scale_b = (norm2020_out.b - y_out) / (norm2020_raw.b - y_in);

    std::snprintf(detail, sizeof(detail), "hlg=(%.4f,%.4f,%.4f), dY=%.2e, ray_scales=(%.4f,%.4f,%.4f)",
                  hlg_oob.r, hlg_oob.g, hlg_oob.b, std::fabs(y_out - y_in),
                  ray_scale_r, ray_scale_g, ray_scale_b);
    CheckMsg(IsFiniteVec3(hlg_oob) &&
             hlg_oob.r >= 0.0f && hlg_oob.r <= 1.0f &&
             hlg_oob.g > 0.0f && hlg_oob.b >= 0.0f && hlg_oob.b <= 1.0f &&
             std::fabs(y_out - y_in) < 1e-5f &&
             std::fabs(ray_scale_r - ray_scale_g) < 1e-4f &&
             std::fabs(ray_scale_g - ray_scale_b) < 1e-4f,
             "G9.4 HDR ODT compresses out-of-BT.2020 color along constant-luma ray without channel clip", detail);
}

} // namespace

int main() {
    std::printf("================================================================\n");
    std::printf("Halation65 M1 Step 4: LMT Color Science & Pluggable ODT Suite\n");
    std::printf("================================================================\n");

    RunGate1Cat16WhiteBalance();
    RunGate2NeutralGreyZeroTint();
    RunGate3OklabBlendAndShoulder();
    RunGate4DualIlluminantWarmDamp();
    RunGate5SandwichSkinProtection();
    RunGate6HkAndPluggableOdt();
    RunGate7ChaosAndThroughputPreview();
    RunGate8CrossBrandCameraGamutOracle();
    RunGate9HdrContinuityAndBt2020GamutCompress();

    std::printf("\n----------------------------------------------------------------\n");
    if (g_failed_checks == 0) {
        std::printf("[SUMMARY] ALL STEP 4 GATES ACCEPTED (0 failures)\n");
        return 0;
    }
    std::printf("[SUMMARY] STEP 4 REJECTED (%d failed checks)\n", g_failed_checks);
    return 1;
}
