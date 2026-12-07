/**
 * @file test_idt_scene_linearization.cpp
 * @brief M1 Step 3 验收压测：IDT 场景线性化全套严苛数学门禁 (G1 ~ G7, G9, PerfPreview)
 */
#include "cst_transform.h"
#include "tetrahedral_ref.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <iterator>
#include <vector>

namespace {

using lut_engine::color::ApplyIdtPathA_10BitHlg;
using lut_engine::color::ApplyIdtPathB_8BitFallback;
using lut_engine::color::ColorCalibrationConfig;
using lut_engine::color::ColorSpaceId;
using lut_engine::color::EvalIdtPathACurve1D;
using lut_engine::color::EvalIdtPathBFlatten1D;
using lut_engine::color::GetColorSpaceMatrix;
using lut_engine::color::HlgInverseOetf;
using lut_engine::color::IdtTargetGamut;
using lut_engine::color::LinearToVLog;
using lut_engine::color::Mat3f;
using lut_engine::color::ParsedCubeLut;
using lut_engine::color::PathBKneeContext;
using lut_engine::color::PreparePathBKneeContext;
using lut_engine::color::Rec709InverseOetf;
using lut_engine::color::Rec709Oetf;
using lut_engine::color::ResolvePathAKappa;
using lut_engine::color::SampleLutTetrahedral;
using lut_engine::color::TransformGamutBt2020ToRec709;
using lut_engine::color::TransformGamutBt2020ToVGamut;
using lut_engine::color::TransformGamutRec709ToVGamut;
using lut_engine::color::TransformGamutVGamutToRec709;
using lut_engine::color::Vec3f;

int g_failed_checks = 0;

double Linear709Luma(double r, double g, double b) noexcept {
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

// 直接计算默认标定下的场景线性光与对数软膝，供四面体查表误差测试使用。
Vec3f AnalyticPathB(const Vec3f& signal, const ColorCalibrationConfig& calib) {
    constexpr double kGrey = 0.18;
    const double exponent = 2.4 * (1.0 - calib.inv_s_contrast);
    const double mid_signal = calib.path_b_mid_grey_signal;
    const double r = kGrey * std::pow(signal.r / mid_signal, exponent);
    const double g = kGrey * std::pow(signal.g / mid_signal, exponent);
    const double b = kGrey * std::pow(signal.b / mid_signal, exponent);
    const double luma = Linear709Luma(r, g, b);
    const double white = kGrey * std::pow(1.0 / mid_signal, exponent);
    const double knee = kGrey + (white - kGrey) * (calib.soft_knee_tk - kGrey) / (1.0 - kGrey);
    if (luma <= knee) {
        return Vec3f(static_cast<float>(r), static_cast<float>(g), static_cast<float>(b));
    }

    const double t = (std::min)(std::log(luma / knee) / std::log(white / knee), 1.0);
    const double w = t * t * t * (10.0 + t * (-15.0 + 6.0 * t));
    const double peak = (std::max)(static_cast<double>(calib.soft_knee_max_lin), white);
    const double scene_luma = (1.0 - w) * luma + w * knee * std::pow(peak / knee, t);
    const double chroma = std::hypot(r - luma, g - luma, b - luma);
    const double neutral = (1.0 - w) + w * (1.0 - 0.35 * w) / (1.0 + 2.0 * chroma / luma);
    const double scale = scene_luma / luma * neutral;
    return Vec3f(static_cast<float>(scene_luma + (r - luma) * scale),
                 static_cast<float>(scene_luma + (g - luma) * scale),
                 static_cast<float>(scene_luma + (b - luma) * scale));
}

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
// 独立 double 精度色彩科学推导工具（用于 G1 交叉校验，不抄任何实现常数）
// ---------------------------------------------------------------------------

struct DoubleMat3 {
    double m[9];

    DoubleMat3 Invert() const noexcept {
        const double a = m[0], b = m[1], c = m[2];
        const double d = m[3], e = m[4], f = m[5];
        const double g = m[6], h = m[7], k = m[8];

        const double A = e * k - f * h;
        const double B = -(d * k - f * g);
        const double C = d * h - e * g;
        const double D = -(b * k - c * h);
        const double E = a * k - c * g;
        const double F = -(a * h - b * g);
        const double G = b * f - c * e;
        const double H = -(a * f - c * d);
        const double K = a * e - b * d;

        const double det = a * A + b * B + c * C;
        DoubleMat3 inv{};
        if (std::fabs(det) < 1e-12) return inv;
        const double inv_det = 1.0 / det;

        inv.m[0] = A * inv_det; inv.m[1] = D * inv_det; inv.m[2] = G * inv_det;
        inv.m[3] = B * inv_det; inv.m[4] = E * inv_det; inv.m[5] = H * inv_det;
        inv.m[6] = C * inv_det; inv.m[7] = F * inv_det; inv.m[8] = K * inv_det;
        return inv;
    }

    DoubleMat3 Multiply(const DoubleMat3& o) const noexcept {
        DoubleMat3 res{};
        for (int r = 0; r < 3; ++r) {
            for (int c = 0; c < 3; ++c) {
                res.m[r * 3 + c] = m[r * 3 + 0] * o.m[0 * 3 + c]
                                 + m[r * 3 + 1] * o.m[1 * 3 + c]
                                 + m[r * 3 + 2] * o.m[2 * 3 + c];
            }
        }
        return res;
    }
};

DoubleMat3 ChromaticityToXyzMatrix(
    double rx, double ry,
    double gx, double gy,
    double bx, double by,
    double wx, double wy) noexcept {
    const double Xr = rx / ry, Yr = 1.0, Zr = (1.0 - rx - ry) / ry;
    const double Xg = gx / gy, Yg = 1.0, Zg = (1.0 - gx - gy) / gy;
    const double Xb = bx / by, Yb = 1.0, Zb = (1.0 - bx - by) / by;

    const double Xw = wx / wy, Yw = 1.0, Zw = (1.0 - wx - wy) / wy;

    DoubleMat3 P{{
        Xr, Xg, Xb,
        Yr, Yg, Yb,
        Zr, Zg, Zb
    }};
    DoubleMat3 P_inv = P.Invert();

    const double Sr = P_inv.m[0] * Xw + P_inv.m[1] * Yw + P_inv.m[2] * Zw;
    const double Sg = P_inv.m[3] * Xw + P_inv.m[4] * Yw + P_inv.m[5] * Zw;
    const double Sb = P_inv.m[6] * Xw + P_inv.m[7] * Yw + P_inv.m[8] * Zw;

    DoubleMat3 M{{
        Sr * Xr, Sg * Xg, Sb * Xb,
        Sr * Yr, Sg * Yg, Sb * Yb,
        Sr * Zr, Sg * Zg, Sb * Zb
    }};
    return M;
}

} // namespace

int main() {
    std::printf("=== Halation65 M1 Step 3 Acceptance: IDT scene linearization ===\n\n");

    // ---------------------------------------------------------------
    // [Gate G1] 色域矩阵独立双精度原色推导交叉校验 (解决 F1 / P1-1)
    // ---------------------------------------------------------------
    std::printf("[Gate G1] Gamut matrices derivation & full 16-pair roundtrip\n");
    {
        // CIE 1931 D65 白点
        constexpr double wx = 0.3127, wy = 0.3290;

        // ITU-R BT.709 原色
        const DoubleMat3 m_709_to_xyz = ChromaticityToXyzMatrix(
            0.64, 0.33, 0.30, 0.60, 0.15, 0.06, wx, wy);
        // ITU-R BT.2020 原色
        const DoubleMat3 m_2020_to_xyz = ChromaticityToXyzMatrix(
            0.708, 0.292, 0.170, 0.797, 0.131, 0.046, wx, wy);
        // Panasonic V-Gamut 官方白皮书原色
        const DoubleMat3 m_vgamut_to_xyz = ChromaticityToXyzMatrix(
            0.730, 0.280, 0.165, 0.840, 0.100, -0.030, wx, wy);

        const DoubleMat3 m_xyz_to_709 = m_709_to_xyz.Invert();
        const DoubleMat3 m_xyz_to_2020 = m_2020_to_xyz.Invert();
        const DoubleMat3 m_xyz_to_vgamut = m_vgamut_to_xyz.Invert();

        // 导出转换矩阵
        const DoubleMat3 m_2020_to_vgamut = m_xyz_to_vgamut.Multiply(m_2020_to_xyz);
        const DoubleMat3 m_2020_to_709 = m_xyz_to_709.Multiply(m_2020_to_xyz);
        const DoubleMat3 m_709_to_vgamut = m_xyz_to_vgamut.Multiply(m_709_to_xyz);
        const DoubleMat3 m_vgamut_to_709 = m_xyz_to_709.Multiply(m_vgamut_to_xyz);

        auto check_mat_diff = [](const Mat3f& act, const DoubleMat3& ref, const char* name, double tol) -> bool {
            double max_d = 0.0;
            for (int i = 0; i < 9; ++i) {
                const double d = std::fabs(static_cast<double>(act.m[i]) - ref.m[i]);
                if (d > max_d) max_d = d;
            }
            char detail[96];
            std::snprintf(detail, sizeof(detail), "max elem diff: %.2e (tol %.2e)", max_d, tol);
            CheckMsg(max_d <= tol, name, detail);
            return max_d <= tol;
        };

        check_mat_diff(GetColorSpaceMatrix(ColorSpaceId::kLinearBt2020, ColorSpaceId::kLinearVGamut),
                       m_2020_to_vgamut, "BT.2020 -> V-Gamut matches pure derivation", 2e-6);
        check_mat_diff(GetColorSpaceMatrix(ColorSpaceId::kLinearBt2020, ColorSpaceId::kLinearRec709),
                       m_2020_to_709, "BT.2020 -> Rec.709 matches pure derivation", 2e-6);
        check_mat_diff(GetColorSpaceMatrix(ColorSpaceId::kLinearRec709, ColorSpaceId::kLinearVGamut),
                       m_709_to_vgamut, "Rec.709 -> V-Gamut matches pure derivation", 2e-6);
        check_mat_diff(GetColorSpaceMatrix(ColorSpaceId::kLinearVGamut, ColorSpaceId::kLinearRec709),
                       m_vgamut_to_709, "V-Gamut -> Rec.709 matches pure derivation", 2e-6);

        // 1. 全 16 对互逆门禁：MatMul3(M(a, b), M(b, a)) == I（绝对差 < 1e-6f）
        constexpr ColorSpaceId kAllSpaces[] = {
            ColorSpaceId::kLinearBt2020, ColorSpaceId::kLinearVGamut,
            ColorSpaceId::kLinearRec709, ColorSpaceId::kCieXyzD65
        };
        bool all_inv_ok = true;
        float worst_inv_err = 0.0f;
        for (ColorSpaceId a : kAllSpaces) {
            for (ColorSpaceId b : kAllSpaces) {
                const Mat3f m_ab = GetColorSpaceMatrix(a, b);
                const Mat3f m_ba = GetColorSpaceMatrix(b, a);
                const Mat3f prod = lut_engine::color::MatMul3(m_ab, m_ba);
                for (int r = 0; r < 3; ++r) {
                    for (int c = 0; c < 3; ++c) {
                        const float expect = (r == c) ? 1.0f : 0.0f;
                        const float diff = std::fabs(prod.m[r * 3 + c] - expect);
                        if (diff > worst_inv_err) worst_inv_err = diff;
                        if (diff >= 1e-6f) all_inv_ok = false;
                    }
                }
            }
        }
        char inv_detail[96];
        std::snprintf(inv_detail, sizeof(inv_detail), "worst inverse err: %.2e (tol 1e-6)", static_cast<double>(worst_inv_err));
        CheckMsg(all_inv_ok, "All 16 matrix pairs M(a,b)*M(b,a) == I", inv_detail);

        // 2. 全三元传递链门禁：M(b, c) * M(a, b) == M(a, c)（绝对差 < 2e-6f）
        bool all_chain_ok = true;
        float worst_chain_err = 0.0f;
        for (ColorSpaceId a : kAllSpaces) {
            for (ColorSpaceId b : kAllSpaces) {
                for (ColorSpaceId c : kAllSpaces) {
                    const Mat3f m_ab = GetColorSpaceMatrix(a, b);
                    const Mat3f m_bc = GetColorSpaceMatrix(b, c);
                    const Mat3f m_ac = GetColorSpaceMatrix(a, c);
                    const Mat3f composed = lut_engine::color::MatMul3(m_bc, m_ab);
                    for (int i = 0; i < 9; ++i) {
                        const float diff = std::fabs(composed.m[i] - m_ac.m[i]);
                        if (diff > worst_chain_err) worst_chain_err = diff;
                        if (diff >= 2e-6f) all_chain_ok = false;
                    }
                }
            }
        }
        char chain_detail[96];
        std::snprintf(chain_detail, sizeof(chain_detail), "worst chain err: %.2e (tol 2e-6)", static_cast<double>(worst_chain_err));
        CheckMsg(all_chain_ok, "All 64 triplet chains M(b,c)*M(a,b) == M(a,c)", chain_detail);

        // 松下白皮书印刷对照 (V-Gamut -> Rec.709 6位精度比对)
        const float panasonic_paper_vg_709[9] = {
             1.806576f, -0.695697f, -0.110879f,
            -0.170090f,  1.305955f, -0.135865f,
            -0.025206f, -0.154468f,  1.179674f
        };
        const Mat3f& act_vg_709 = GetColorSpaceMatrix(ColorSpaceId::kLinearVGamut, ColorSpaceId::kLinearRec709);
        float paper_diff = 0.0f;
        for (int i = 0; i < 9; ++i) {
            const float d = std::fabs(act_vg_709.m[i] - panasonic_paper_vg_709[i]);
            if (d > paper_diff) paper_diff = d;
        }
        CheckMsg(paper_diff <= 1e-6f, "Panasonic V-Gamut -> Rec.709 matches whitepaper print", "error <= 1e-6");
    }

    // ---------------------------------------------------------------
    // [Gate G2] 路径 B 非中性色跨阈值 C2 连续性 (解决 F2)
    // ---------------------------------------------------------------
    std::printf("[Gate G2] Path B non-neutral C2 continuity across threshold\n");
    {
        ColorCalibrationConfig calib{};
        const PathBKneeContext ctx = PreparePathBKneeContext(calib);
        const float tk = ctx.tk_eff;
        const float eps = 1e-3f;

        const Vec3f chromatic_dirs[3] = {
            Vec3f( 1.0f, -0.2126f / 0.7152f, 0.0f),
            Vec3f( 0.0f,  1.0f, -0.7152f / 0.0722f),
            Vec3f(-0.0722f / 0.2126f, 0.0f, 1.0f)
        };
        const float sat_levels[] = {0.05f, 0.10f, 0.20f, 0.40f};

        bool c2_ok = true;
        float worst_dev = 0.0f;
        for (const Vec3f& raw_dir : chromatic_dirs) {
            const float len = std::sqrt(raw_dir.r * raw_dir.r + raw_dir.g * raw_dir.g + raw_dir.b * raw_dir.b);
            const Vec3f dir = (1.0f / len) * raw_dir;

            for (const float s : sat_levels) {
                const Vec3f center = Vec3f(tk, tk, tk) + (s * tk) * dir;
                const Vec3f minus  = Vec3f(tk - eps, tk - eps, tk - eps) + (s * (tk - eps)) * dir;
                const Vec3f plus   = Vec3f(tk + eps, tk + eps, tk + eps) + (s * (tk + eps)) * dir;

                const Vec3f out_c = lut_engine::color::ApplyIdtPathBHighlightKnee(center, ctx);
                const Vec3f out_m = lut_engine::color::ApplyIdtPathBHighlightKnee(minus, ctx);
                const Vec3f out_p = lut_engine::color::ApplyIdtPathBHighlightKnee(plus, ctx);

                const Vec3f interp = 0.5f * (out_m + out_p);
                const float dev_r = std::fabs(interp.r - out_c.r);
                const float dev_g = std::fabs(interp.g - out_c.g);
                const float dev_b = std::fabs(interp.b - out_c.b);
                const float max_dev = (std::max)({dev_r, dev_g, dev_b});
                if (max_dev > worst_dev) worst_dev = max_dev;
                if (max_dev > 1e-4f) {
                    c2_ok = false;
                }
            }
        }
        char detail[96];
        std::snprintf(detail, sizeof(detail), "worst midpoint dev: %.2e (tol 1e-4)", static_cast<double>(worst_dev));
        CheckMsg(c2_ok, "Path B non-neutral across-knee C2 smoothness", detail);
    }

    // ---------------------------------------------------------------
    // [Gate G3] 8-bit 全码阶扫描与分带物理定律门禁 (解决 F3 / P1-6)
    // ---------------------------------------------------------------
    std::printf("[Gate G3] 8-bit full-range code-by-code physical bounds (16..235)\n");
    {
        auto check_full_range = [](float max_lin, float tol_ev_hi, const char* name) -> bool {
            ColorCalibrationConfig calib{};
            calib.soft_knee_max_lin = max_lin;

            float max_ev_step_hi = 0.0f;
            float max_abs_step_mid = 0.0f;
            bool monotone_positive = true;
            float prev_y = -1.0f;

            for (int code = 16; code <= 235; ++code) {
                const float sig = static_cast<float>(code - 16) / (235.0f - 16.0f);
                const Vec3f out = ApplyIdtPathB_8BitFallback(
                    Vec3f(sig, sig, sig), calib, IdtTargetGamut::kLinearRec709);

                if (prev_y >= 0.0f) {
                    const float delta_lin = out.r - prev_y;
                    if (code > 16 && !(delta_lin > 0.0f)) {
                        monotone_positive = false;
                    }

                    if (code <= 199) {
                        // 16..199: 暗部至中间调段线性绝对增量 <= 0.025f
                        if (delta_lin > max_abs_step_mid) max_abs_step_mid = delta_lin;
                    } else {
                        // 200..235: 高光段相对步长验证
                        const float ev_step = std::log2(out.r / prev_y);
                        if (ev_step > max_ev_step_hi) max_ev_step_hi = ev_step;
                    }
                }
                prev_y = out.r;
            }

            char detail[128];
            std::snprintf(detail, sizeof(detail), "hi EV step: %.4f (tol %.2f), mid delta: %.4f (tol 0.025)",
                          static_cast<double>(max_ev_step_hi), static_cast<double>(tol_ev_hi),
                          static_cast<double>(max_abs_step_mid));
            const bool pass = monotone_positive && (max_ev_step_hi <= tol_ev_hi) && (max_abs_step_mid <= 0.025f);
            CheckMsg(pass, name, detail);
            return pass;
        };

        check_full_range(2.0f, 0.15f, "Default max_lin=2.0 -> Full-range codes 16..235 bounded");
        check_full_range(4.0f, 0.25f, "Configured max_lin=4.0 -> Full-range codes 16..235 bounded");
    }

    // ---------------------------------------------------------------
    // [Gate G4] 33^3 真实四面体采样与解析场景线性光对照
    // ---------------------------------------------------------------
    std::printf("[Gate G4] 33^3 tetrahedral fold fidelity (grey and colour diagonals)\n");
    {
        const ColorCalibrationConfig calib{};
        constexpr uint32_t kN = 33u;
        ParsedCubeLut lut;
        lut.dimension = kN;
        lut.grid.reserve(kN * kN * kN);
        for (uint32_t ib = 0u; ib < kN; ++ib) {
            for (uint32_t ig = 0u; ig < kN; ++ig) {
                for (uint32_t ir = 0u; ir < kN; ++ir) {
                    const Vec3f signal(
                        static_cast<float>(ir) / 32.0f,
                        static_cast<float>(ig) / 32.0f,
                        static_cast<float>(ib) / 32.0f);
                    lut.grid.push_back(ApplyIdtPathB_8BitFallback(signal, calib, IdtTargetGamut::kLinearRec709));
                }
            }
        }

        double worst_fold_ev = 0.0;
        double worst_dark_abs_err = 0.0;
        double worst_dark_code_err = 0.0;
        bool fold_ok = true;
        for (int i = 0; i < 32; ++i) {
            const float high = (static_cast<float>(i) + 0.5f) / 32.0f;
            const float mid = (static_cast<float>((std::max)(i - 3, 0)) + 0.5f) / 32.0f;
            const float low = (static_cast<float>((std::max)(i - 7, 0)) + 0.5f) / 32.0f;
            // 灰轴、三条彩色对角线及原有的红轴探针。
            const Vec3f probes[] = {{high, high, high}, {high, mid, low},
                                    {low, high, mid}, {mid, low, high}, {high, 0.0f, 0.0f}};
            for (const Vec3f& signal : probes) {
                const Vec3f sampled = SampleLutTetrahedral(lut, signal);
                const Vec3f expected = AnalyticPathB(signal, calib);
                const double actual_y = Linear709Luma(sampled.r, sampled.g, sampled.b);
                const double expected_y = Linear709Luma(expected.r, expected.g, expected.b);
                if (expected_y >= 0.02) {
                    const double ev = std::fabs(std::log2(actual_y / expected_y));
                    worst_fold_ev = (std::max)(worst_fold_ev, ev);
                    fold_ok = fold_ok && ev <= 0.10;
                } else {
                    const float actual[] = {sampled.r, sampled.g, sampled.b};
                    const float truth[] = {expected.r, expected.g, expected.b};
                    for (size_t channel = 0u; channel < 3u; ++channel) {
                        const double abs_err = std::fabs(actual[channel] - truth[channel]);
                        const double code_err = std::fabs(Rec709Oetf(actual[channel]) - Rec709Oetf(truth[channel]));
                        worst_dark_abs_err = (std::max)(worst_dark_abs_err, abs_err);
                        worst_dark_code_err = (std::max)(worst_dark_code_err, code_err);
                    }
                }
            }
        }
        char detail_hi[96];
        std::snprintf(detail_hi, sizeof(detail_hi), "mid-tone/highlight worst luma fold: %.4f EV (tol 0.10 EV)",
                      worst_fold_ev);
        CheckMsg(fold_ok, "33^3 mid-to-shoulder fold <= 0.10 EV", detail_hi);

        char detail_dark[128];
        std::snprintf(detail_dark, sizeof(detail_dark), "luma < 0.02 abs: %.2e (tol 1.5e-3), code: %.2e (tol 4e-3)",
                      worst_dark_abs_err, worst_dark_code_err);
        CheckMsg(worst_dark_abs_err < 1.5e-3 && worst_dark_code_err < 4e-3,
                 "33^3 dark noise floor cells bounded within ~1 LSB", detail_dark);
    }

    // ---------------------------------------------------------------
    // [Gate G5] 路径 A / B 场景 18% 灰曝光一致性 (解决 F6)
    // ---------------------------------------------------------------
    std::printf("[Gate G5] Path A / B scene 18%% grey exposure consistency\n");
    {
        ColorCalibrationConfig calib{};
        const float rec709_mid_grey_sig = Rec709Oetf(0.18f); // ≈ 0.409008
        const Vec3f out_b = ApplyIdtPathB_8BitFallback(
            Vec3f(rec709_mid_grey_sig, rec709_mid_grey_sig, rec709_mid_grey_sig),
            calib, IdtTargetGamut::kLinearRec709);

        const float err = std::fabs(out_b.r - 0.18f);
        char detail[96];
        std::snprintf(detail, sizeof(detail), "Path B 18%% grey out: %.6f (err %.2e, tol 1e-4)",
                      static_cast<double>(out_b.r), static_cast<double>(err));
        CheckMsg(err < 1e-4f, "Path B output matches scene 0.18 within 1e-4", detail);
    }

    // ---------------------------------------------------------------
    // [Gate G6] BT.2408 基准与 kappa_override 双模式核验 (解决 F4)
    // ---------------------------------------------------------------
    std::printf("[Gate G6] BT.2408 diffuse white anchor & kappa_override dual mode\n");
    {
        ColorCalibrationConfig calib_default{};
        const float out_white = EvalIdtPathACurve1D(0.75f, calib_default);
        const float out_grey_38 = EvalIdtPathACurve1D(0.378259f, calib_default);
        const float out_grey_exact38 = EvalIdtPathACurve1D(0.38f, calib_default);

        CheckMsg(std::fabs(out_white - 1.0f) < 1e-5f, "E'=0.75 yields exact 1.0 scene linear", "diffuse white");
        CheckMsg(std::fabs(out_grey_38 - 0.18f) < 1e-5f, "E'=0.378259 yields exact 0.18 scene linear", "BT.2408 mid-grey");
        CheckMsg(std::fabs(out_grey_exact38 - 0.1817f) < 1e-3f, "E'=0.38 nominal lands at ~0.1817", "tolerance check");

        ColorCalibrationConfig calib_override{};
        calib_override.kappa_override = 2.16f;
        const float out_half = EvalIdtPathACurve1D(0.50f, calib_override);
        CheckMsg(std::fabs(out_half - 0.18f) < 1e-5f, "kappa_override=2.16 preserves legacy E'=0.50 -> 0.18 anchor", "legacy mode");
    }

    // ---------------------------------------------------------------
    // [Gate G7] gamma_calib 保中灰锚点不变性 (解决 F5)
    // ---------------------------------------------------------------
    std::printf("[Gate G7] gamma_calib mid-grey anchor invariance\n");
    {
        const float test_gammas[] = {0.95f, 0.98f, 1.0f, 1.02f, 1.05f};
        bool invariant_ok = true;
        for (const float g : test_gammas) {
            ColorCalibrationConfig calib{};
            calib.gamma_calib = g;
            const float mid_in = 0.378259f;
            const float lin_out = EvalIdtPathACurve1D(mid_in, calib);
            const float vlog_out = LinearToVLog(lin_out);
            if (std::fabs(vlog_out - 0.423311f) > 1e-5f) {
                invariant_ok = false;
            }
        }
        CheckMsg(invariant_ok, "gamma_calib preserves 18% grey anchor (LinearToVLog == 0.423311)", "zero drift");
    }

    // ---------------------------------------------------------------
    // [Gate G9] 标定参数全字段 NaN / +-Inf 混沌注入防御 (解决 F11)
    // ---------------------------------------------------------------
    std::printf("[Gate G9] Chaos injection: all calibration fields NaN/Inf\n");
    {
        constexpr float kChaosValues[] = {
            NAN, INFINITY, -INFINITY, 1e20f, -1e20f
        };
        bool all_finite = true;
        for (const float chaos : kChaosValues) {
            ColorCalibrationConfig calib{};
            calib.gamma_calib = chaos;
            calib.hlg_diffuse_white_signal = chaos;
            calib.kappa_override = chaos;
            calib.inv_s_contrast = chaos;
            calib.path_b_mid_grey_signal = chaos;
            calib.soft_knee_tk = chaos;
            calib.soft_knee_max_lin = chaos;

            const Vec3f in(0.5f, 0.5f, 0.5f);
            const Vec3f out_a = ApplyIdtPathA_10BitHlg(in, calib, IdtTargetGamut::kLinearVGamut);
            const Vec3f out_b = ApplyIdtPathB_8BitFallback(in, calib, IdtTargetGamut::kLinearRec709);

            if (!std::isfinite(out_a.r) || !std::isfinite(out_a.g) || !std::isfinite(out_a.b) ||
                !std::isfinite(out_b.r) || !std::isfinite(out_b.g) || !std::isfinite(out_b.b)) {
                all_finite = false;
            }
        }
        CheckMsg(all_finite, "NaN/Inf chaos injection fully sanitized, outputs 100% finite", "no NaN leak");
    }

    // ---------------------------------------------------------------
    // [Gate PerfPreview] Step 5 正向烘焙微基准
    // ---------------------------------------------------------------
    std::printf("[Gate PerfPreview] Step 5 33^3 forward lattice baking benchmark\n");
    {
        const ColorCalibrationConfig calib{};
        const PathBKneeContext ctx = PreparePathBKneeContext(calib);
        constexpr uint32_t kN = 33u;
        constexpr size_t kTotalNodes = kN * kN * kN;
        std::vector<Vec3f> test_grid(kTotalNodes);
        double times_ms[21]{};
        volatile double observed_checksum = 0.0;

        for (double& duration_ms : times_ms) {
            const auto start = std::chrono::steady_clock::now();
            float path_b_1d_lut[kN];
            for (uint32_t i = 0u; i < kN; ++i) {
                path_b_1d_lut[i] = EvalIdtPathBFlatten1D(static_cast<float>(i) / 32.0f, ctx);
            }
            for (uint32_t ib = 0u; ib < kN; ++ib) {
                for (uint32_t ig = 0u; ig < kN; ++ig) {
                    for (uint32_t ir = 0u; ir < kN; ++ir) {
                        const Vec3f flat(path_b_1d_lut[ir], path_b_1d_lut[ig], path_b_1d_lut[ib]);
                        const Vec3f knee = lut_engine::color::ApplyIdtPathBHighlightKnee(flat, ctx);
                        test_grid[(ib * kN + ig) * kN + ir] = lut_engine::color::Linear709ToOklab(knee);
                    }
                }
            }
            duration_ms = std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - start).count();

            // 在计时结束后读取所有输出，确保 LTO 保留每轮计算。
            double checksum = 0.0;
            for (const Vec3f& node : test_grid) {
                checksum += static_cast<double>(node.r) + node.g + node.b;
            }
            observed_checksum = checksum;
        }

        std::sort(std::begin(times_ms), std::end(times_ms));
        const double median_ms = times_ms[10];
#if defined(__SANITIZE_ADDRESS__)
#define LUT_ENGINE_HAS_ASAN 1
#elif defined(__has_feature)
#if __has_feature(address_sanitizer)
#define LUT_ENGINE_HAS_ASAN 1
#else
#define LUT_ENGINE_HAS_ASAN 0
#endif
#else
#define LUT_ENGINE_HAS_ASAN 0
#endif
#if defined(NDEBUG) && !LUT_ENGINE_HAS_ASAN
        constexpr double kBudgetMs = 1.0;
#else
        constexpr double kBudgetMs = 50.0;
#endif
#undef LUT_ENGINE_HAS_ASAN
        char perf_detail[128];
        std::snprintf(perf_detail, sizeof(perf_detail),
                      "35937-node median of 21 runs: %.3f ms (budget < %.1f ms)", median_ms, kBudgetMs);
        bool within_budget = median_ms < kBudgetMs;
#if defined(M0_VIRTUALIZED_TIMING_WAIVER)
        if (!within_budget) {
            std::printf("[WAIVED virtualized CI throughput only] forward bake: median %.3f ms (limit %.3f ms)\n",
                        median_ms, kBudgetMs);
        }
        within_budget = true;
#endif
        CheckMsg(within_budget && std::isfinite(observed_checksum) && observed_checksum > 0.0,
                 "33^3 forward bake within budget", perf_detail);
    }

    std::printf("\n=== Verdict: %s (%d failed check(s)) ===\n",
                g_failed_checks == 0 ? "ACCEPTED" : "REJECTED", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}
