/**
 * @file test_idt_scene_linearization.cpp
 * @brief M1 Step 3 验收压测：IDT 场景线性化全套严苛数学门禁 (G1 ~ G7, G9)
 */
#include "cst_transform.h"

#include <cmath>
#include <cstdio>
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
using lut_engine::color::PathBKneeContext;
using lut_engine::color::PreparePathBKneeContext;
using lut_engine::color::Rec709InverseOetf;
using lut_engine::color::Rec709Oetf;
using lut_engine::color::ResolvePathAKappa;
using lut_engine::color::TransformGamutBt2020ToRec709;
using lut_engine::color::TransformGamutBt2020ToVGamut;
using lut_engine::color::TransformGamutRec709ToVGamut;
using lut_engine::color::TransformGamutVGamutToRec709;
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
    // [Gate G1] 色域矩阵独立双精度原色推导交叉校验 (解决 F1)
    // ---------------------------------------------------------------
    std::printf("[Gate G1] Gamut matrices independent chromaticity derivation\n");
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

        // 导出间接转换矩阵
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

        // 互洽性检验：M_2020->VG * M_709->2020 == M_709->VG
        const Mat3f m_2020_vg = GetColorSpaceMatrix(ColorSpaceId::kLinearBt2020, ColorSpaceId::kLinearVGamut);
        const Mat3f m_709_2020 = GetColorSpaceMatrix(ColorSpaceId::kLinearRec709, ColorSpaceId::kLinearBt2020);
        const Mat3f m_709_vg_expected = GetColorSpaceMatrix(ColorSpaceId::kLinearRec709, ColorSpaceId::kLinearVGamut);
        const Mat3f m_709_vg_composed = lut_engine::color::MatMul3(m_2020_vg, m_709_2020);

        float max_compose_err = 0.0f;
        for (int i = 0; i < 9; ++i) {
            const float diff = std::fabs(m_709_vg_composed.m[i] - m_709_vg_expected.m[i]);
            if (diff > max_compose_err) max_compose_err = diff;
        }
        char comp_detail[96];
        std::snprintf(comp_detail, sizeof(comp_detail), "compose err: %.2e (tol 1e-5)", static_cast<double>(max_compose_err));
        CheckMsg(max_compose_err <= 1e-5f, "Gamut matrix composition consistency", comp_detail);

        // 松下白皮书印刷对照 (V-Gamut -> Rec.709 6位精度比对)
        // 印刷值：1.806576, -0.695697, -0.110879, -0.170090, 1.305955, -0.135865, -0.025206, -0.154468, 1.179674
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

        // 3 个亮度中性的正交色度方向 (dr*0.2126 + dg*0.7152 + db*0.0722 == 0)
        const Vec3f chromatic_dirs[3] = {
            Vec3f( 1.0f, -0.2126f / 0.7152f, 0.0f),                   // 红-绿对立
            Vec3f( 0.0f,  1.0f, -0.7152f / 0.0722f),                  // 绿-蓝对立
            Vec3f(-0.0722f / 0.2126f, 0.0f, 1.0f)                    // 蓝-红对立
        };
        const float sat_levels[] = {0.05f, 0.10f, 0.20f, 0.40f};

        bool c2_ok = true;
        float worst_dev = 0.0f;
        for (const Vec3f& raw_dir : chromatic_dirs) {
            // 归一化方向向量长度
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
    // [Gate G3] 8-bit 灰阶逐码 EV 上界 (解决 F3)
    // ---------------------------------------------------------------
    std::printf("[Gate G3] 8-bit grayscale code-by-code EV step bounds\n");
    {
        auto check_ev_step = [](float max_lin, float tol_ev, const char* name) -> bool {
            ColorCalibrationConfig calib{};
            calib.soft_knee_max_lin = max_lin;
            float max_ev_step = 0.0f;
            float prev_y = -1.0f;

            for (int code = 200; code <= 235; ++code) {
                const float sig = static_cast<float>(code - 16) / (235.0f - 16.0f);
                const Vec3f out = ApplyIdtPathB_8BitFallback(
                    Vec3f(sig, sig, sig), calib, IdtTargetGamut::kLinearRec709);
                if (prev_y > 0.0f) {
                    const float ev_step = std::log2(out.r / prev_y);
                    if (ev_step > max_ev_step) max_ev_step = ev_step;
                }
                prev_y = out.r;
            }
            char detail[96];
            std::snprintf(detail, sizeof(detail), "max step: %.4f EV/code (tol %.2f)",
                          static_cast<double>(max_ev_step), static_cast<double>(tol_ev));
            CheckMsg(max_ev_step <= tol_ev, name, detail);
            return max_ev_step <= tol_ev;
        };

        check_ev_step(2.0f, 0.15f, "Default max_lin=2.0 -> EV step <= 0.15 EV/code");
        check_ev_step(4.0f, 0.25f, "Configured max_lin=4.0 -> EV step <= 0.25 EV/code");
    }

    // ---------------------------------------------------------------
    // [Gate G4] 33^3 晶格折叠保真度 (解决 F3 / F18)
    // ---------------------------------------------------------------
    std::printf("[Gate G4] 33^3 lattice fold fidelity in highlight shoulder\n");
    {
        ColorCalibrationConfig calib{};
        const PathBKneeContext ctx = PreparePathBKneeContext(calib);

        float worst_fold_ev = 0.0f;
        for (uint32_t i = 8u; i < 32u; ++i) {
            const float c0 = static_cast<float>(i) / 32.0f;
            const float c1 = static_cast<float>(i + 1u) / 32.0f;
            const float cm = 0.5f * (c0 + c1);

            const float y0 = lut_engine::color::ApplyIdtPathBHighlightKnee(
                Vec3f(EvalIdtPathBFlatten1D(c0, ctx), 0, 0), ctx).r;
            const float y1 = lut_engine::color::ApplyIdtPathBHighlightKnee(
                Vec3f(EvalIdtPathBFlatten1D(c1, ctx), 0, 0), ctx).r;
            const float ym_true = lut_engine::color::ApplyIdtPathBHighlightKnee(
                Vec3f(EvalIdtPathBFlatten1D(cm, ctx), 0, 0), ctx).r;

            const float ym_interp = 0.5f * (y0 + y1);
            if (ym_true > 1e-4f && ym_interp > 1e-4f) {
                const float ev_diff = std::fabs(std::log2(ym_interp / ym_true));
                if (ev_diff > worst_fold_ev) worst_fold_ev = ev_diff;
            }
        }
        char detail[96];
        std::snprintf(detail, sizeof(detail), "worst cell fold diff: %.4f EV (tol 0.10 EV)",
                      static_cast<double>(worst_fold_ev));
        CheckMsg(worst_fold_ev <= 0.10f, "33^3 mid-to-shoulder lattice fold <= 0.10 EV", detail);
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
        // 模式 1：默认 BT.2408 漫反射白 (hlg_diffuse_white_signal = 0.75)
        ColorCalibrationConfig calib_default{};
        const float out_white = EvalIdtPathACurve1D(0.75f, calib_default);
        const float out_grey_38 = EvalIdtPathACurve1D(0.378259f, calib_default);
        const float out_grey_exact38 = EvalIdtPathACurve1D(0.38f, calib_default);

        CheckMsg(std::fabs(out_white - 1.0f) < 1e-5f, "E'=0.75 yields exact 1.0 scene linear", "diffuse white");
        CheckMsg(std::fabs(out_grey_38 - 0.18f) < 1e-5f, "E'=0.378259 yields exact 0.18 scene linear", "BT.2408 mid-grey");
        CheckMsg(std::fabs(out_grey_exact38 - 0.1817f) < 1e-3f, "E'=0.38 nominal lands at ~0.1817", "tolerance check");

        // 模式 2：显式覆写旧标定 kappa_override = 2.16f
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
            const float mid_in = 0.378259f; // 标称 18% 灰对应的 HLG 信号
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

    std::printf("\n=== Verdict: %s (%d failed check(s)) ===\n",
                g_failed_checks == 0 ? "ACCEPTED" : "REJECTED", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}
