/**
 * @file test_idt_scene_linearization.cpp
 * @brief M1 Step 3 验收压测 (1/2)：IDT 双路径场景线性化
 *
 * 测试设计原则【接近现实，拒绝理想化】：
 *  1. 黄金锚点取自真实标准公开事实（BT.2100 的 E'(0.5)=1/12、HLG 分段常数 C1 设计、
 *     V-Log 官方白皮书 0.18 -> 0.4233、BT.709 发布常数在 0.018 处的 ~2.3e-4 固有接缝），
 *     不以实现反推实现；
 *  2. 全部曲线以独立 double 精度参考实现交叉验证（捕获常数抄错/行主序转置类错误）；
 *  3. 【反证红线】显式构造"如果叠加了 OOTF 会得到什么"的对照值，证明纯净性；
 *  4. 真实场景注入：18% 灰卡、90% 漫反射白、10-bit Limited Range 码值入口、
 *     单通道削顶伪色（去饱和保护）、肤色中间调不被软膝误伤；
 *  5. 色域矩阵做"中性轴映射不变 / D65 白点保持"的物理不变量校验（矩阵行和恒 1）。
 */
#include "cst_transform.h"

#include <cmath>
#include <cstdio>

namespace {

using lut_engine::color::ApplyIdtPathA_10BitHlg;
using lut_engine::color::ApplyIdtPathB_8BitFallback;
using lut_engine::color::ColorCalibrationConfig;
using lut_engine::color::HlgInverseOetf;
using lut_engine::color::IdtTargetGamut;
using lut_engine::color::LinearToVLog;
using lut_engine::color::Rec709InverseOetf;
using lut_engine::color::Rec709Oetf;
using lut_engine::color::TransformGamutBt2020ToRec709;
using lut_engine::color::TransformGamutBt2020ToVGamut;
using lut_engine::color::TransformGamutRec709ToVGamut;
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

float MaxChannelDiff(const Vec3f& a, const Vec3f& b) noexcept {
    const float dr = std::fabs(a.r - b.r);
    const float dg = std::fabs(a.g - b.g);
    const float db = std::fabs(a.b - b.b);
    return dr > dg ? (dr > db ? dr : db) : (dg > db ? dg : db);
}

float Luma709(const Vec3f& v) noexcept {
    return 0.2126f * v.r + 0.7152f * v.g + 0.0722f * v.b;
}

// ---- 独立 double 参考实现（与被测实现零共享代码，用于交叉验证） ----

double RefHlgInverse(double e) noexcept {
    constexpr double kA = 0.17883277;
    constexpr double kB = 0.28466892;
    constexpr double kC = 0.55991073;
    if (e <= 0.0) {
        return 0.0;
    }
    if (e > 1.0) {
        e = 1.0;
    }
    if (e <= 0.5) {
        return (e * e) / 3.0;
    }
    return (std::exp((e - kC) / kA) + kB) / 12.0;
}

double RefVLog(double x) noexcept {
    constexpr double kC = 0.241514;
    constexpr double kD = 0.598206;
    constexpr double kB = 0.00873;
    if (x < 0.01) {
        return 5.6 * x + 0.125;
    }
    return kC * std::log10(x + kB) + kD;
}

double Ref709Oetf(double x) noexcept {
    if (x <= 0.0) {
        return 0.0;
    }
    if (x < 0.018) {
        return 4.5 * x;
    }
    return 1.099 * std::pow(x, 0.45) - 0.099;
}

// 10-bit Limited Range 码值 -> Full Range 归一化（真实相机入口）
float Code10bitLimitedToFull(int code) noexcept {
    const float clamped =
        static_cast<float>(code < 64 ? 64 : (code > 940 ? 940 : code));
    return (clamped - 64.0f) / (940.0f - 64.0f);
}

} // namespace

int main() {
    std::printf("=== Halation65 M1 Step 3 Acceptance: IDT scene linearization ===\n\n");

    // ---------------------------------------------------------------
    // [Gate 1] HLG 逆 OETF：标准公开锚点 + C1 分段接缝 + 单调性
    // ---------------------------------------------------------------
    std::printf("[Gate 1] HLG inverse OETF (BT.2100)\n");
    {
        // BT.2100 公开事实：E'(0.5) = 1/12
        const float half = HlgInverseOetf(0.5f);
        CheckMsg(std::fabs(half - 1.0f / 12.0f) < 1e-6f,
                 "E'(0.5) == 1/12 (BT.2100 lattice golden fact)",
                 "value diff vs 1/12");

        // 边界：0 -> 0，1 -> 1
        Check(HlgInverseOetf(0.0f) == 0.0f, "E'(0) == 0");
        Check(std::fabs(HlgInverseOetf(1.0f) - 1.0f) < 1e-6f, "E'(1) == 1");

        // 与独立 double 参考全域交叉验证（真实分布采样：暗部密、高光对数疏）
        bool cross_ok = true;
        double worst = 0.0;
        for (int i = 0; i <= 2000; ++i) {
            // 现实采样分布：50% 暗部线性 + 50% 高光对数
            double e = i <= 1000
                ? 0.5 * static_cast<double>(i) / 1000.0
                : 0.5 + 0.5 * (1.0 - std::pow(1.0 - static_cast<double>(i - 1000) / 1000.0, 3.0));
            float got = HlgInverseOetf(static_cast<float>(e));
            double ref = RefHlgInverse(e);
            double diff = std::fabs(static_cast<double>(got) - ref);
            if (diff > worst) {
                worst = diff;
            }
            if (diff > 5e-7) {
                cross_ok = false;
            }
        }
        char detail[96];
        std::snprintf(detail, sizeof(detail), "worst |float-double| = %.3e", worst);
        CheckMsg(cross_ok, "cross-check vs independent double reference", detail);

        // 分段接缝 C1：±ε 的值差必须精确等于 f'(0.5)*2ε = 2ε/3（光滑延续的数学签名，
        // 若分段不连续则该值差会显著偏离斜率预测）；一阶导差 < 2e-2
        const float eps = 2e-4f;
        const float left = HlgInverseOetf(0.5f - eps);
        const float right = HlgInverseOetf(0.5f + eps);
        const float gap = right - left;
        const float expected_gap = (1.0f / 3.0f) * 2.0f * eps;
        const float d_left = (HlgInverseOetf(0.5f) - left) / eps;
        const float d_right = (right - HlgInverseOetf(0.5f)) / eps;
        std::snprintf(detail, sizeof(detail), "gap %.3e vs slope-predict %.3e, deriv gap %.2e",
                      static_cast<double>(gap), static_cast<double>(expected_gap),
                      static_cast<double>(std::fabs(d_left - d_right)));
        CheckMsg(std::fabs(gap - expected_gap) < 1e-5f
                     && std::fabs(d_left - d_right) < 2e-2f,
                 "piecewise junction C1 smooth at E'=0.5", detail);

        // 全域单调递增
        bool monotonic = true;
        float prev = -1.0f;
        for (int i = 0; i <= 4000; ++i) {
            const float e = static_cast<float>(i) / 4000.0f;
            const float v = HlgInverseOetf(e);
            if (v < prev - 1e-7f) {
                monotonic = false;
            }
            prev = v;
        }
        Check(monotonic, "strictly monotonic over [0,1]");

        // 【反证红线】纯净性：E'(0.25) 必须 == 0.25^2/3；若叠加了 OOTF（Y^(1.2-1)），
        // 结果会变成 0.020833*0.020833^0.2 = 0.009687 —— 显式验证未发生
        const float got25 = HlgInverseOetf(0.25f);
        const float pure = 0.25f * 0.25f / 3.0f;
        const float ootf_polluted = pure * std::pow(pure, 0.2f);
        std::snprintf(detail, sizeof(detail), "pure %.7f vs ootf-polluted %.7f",
                      static_cast<double>(pure),
                      static_cast<double>(ootf_polluted));
        CheckMsg(std::fabs(got25 - pure) < 1e-6f && std::fabs(got25 - ootf_polluted) > 1e-3f,
                 "RED LINE: no display OOTF (Y^0.2) applied", detail);

        // 暗部实证：E'(0.2) == 0.2^2/3（若含 gamma=1.2 压暗则严重偏离）
        const float got20 = HlgInverseOetf(0.2f);
        Check(std::fabs(got20 - (0.2f * 0.2f / 3.0f)) < 1e-6f,
              "shadow E'(0.2) unmodified by gamma 1.2");
    }

    // ---------------------------------------------------------------
    // [Gate 2] 路径 A 端到端：真实 10-bit Limited 码值 -> 场景线性 -> V-Log 锚链
    // ---------------------------------------------------------------
    std::printf("[Gate 2] Path A end-to-end realistic anchors\n");
    {
        ColorCalibrationConfig calib; // M0 默认：gamma=1.0, kappa=2.16

        // 系统级黄金链：HLG 中灰 E'=0.5 -> 场景 1/12 -> kappa 2.16 -> 0.18 -> V-Log 0.4233
        const Vec3f mid =
            ApplyIdtPathA_10BitHlg(Vec3f(0.5f, 0.5f, 0.5f), calib, IdtTargetGamut::kLinearVGamut);
        const float mid_err = MaxChannelDiff(mid, Vec3f(0.18f, 0.18f, 0.18f));
        char detail[128];
        std::snprintf(detail, sizeof(detail), "E'(0.5) -> lin %.6f (want 0.18)",
                      static_cast<double>(mid.r));
        CheckMsg(mid_err < 1e-5f, "HLG mid-grey chain lands exactly at 0.18 scene linear",
                 detail);

        // 0.18 场景线性 -> V-Log == 官方 0.4233（42.3% IRE，白皮书数学值）
        const float vlog_mid = LinearToVLog(mid.r);
        const double ref_vlog_mid = RefVLog(0.18);
        std::snprintf(detail, sizeof(detail), "V-Log(0.18) = %.6f (official %.6f)",
                      static_cast<double>(vlog_mid), ref_vlog_mid);
        CheckMsg(std::fabs(vlog_mid - static_cast<float>(ref_vlog_mid)) < 1e-5f,
                 "scene 0.18 -> V-Log official anchor 0.4233", detail);

        // 峰值：E'(1.0) -> 2.16 场景线性（HLG 定义域极限）
        const Vec3f peak =
            ApplyIdtPathA_10BitHlg(Vec3f(1.0f, 1.0f, 1.0f), calib, IdtTargetGamut::kLinearRec709);
        CheckMsg(MaxChannelDiff(peak, Vec3f(2.16f, 2.16f, 2.16f)) < 1e-5f,
                 "HLG peak E'(1.0) -> 2.16 scene linear (highlight headroom)",
                 "peak anchor");

        // 真实 10-bit 码值入口：项目管线中灰锚 E'=0.5 精确对应 Limited 10-bit 码值 502
        //（HLG E'(0.5) = 1/12 为 BT.2100 晶格黄金分割锚，经 kappa=2.16 对齐 0.18 场景中灰；
        //  64..940 Limited -> Full 归一化），黑位码值 64 -> 0
        const float full_mid = Code10bitLimitedToFull(502);
        const Vec3f cam_mid = ApplyIdtPathA_10BitHlg(
            Vec3f(full_mid, full_mid, full_mid), calib, IdtTargetGamut::kLinearVGamut);
        std::snprintf(detail, sizeof(detail), "code 502 -> E' %.5f -> lin %.5f",
                      static_cast<double>(full_mid), static_cast<double>(cam_mid.r));
        CheckMsg(cam_mid.r > 0.17f && cam_mid.r < 0.19f && cam_mid.r == cam_mid.g
                     && cam_mid.g == cam_mid.b,
                 "10-bit limited code 502 lands on 18%-grey anchor", detail);

        const Vec3f cam_black = ApplyIdtPathA_10BitHlg(
            Vec3f(Code10bitLimitedToFull(64), Code10bitLimitedToFull(64),
                Code10bitLimitedToFull(64)),
            calib, IdtTargetGamut::kLinearVGamut);
        CheckMsg(MaxChannelDiff(cam_black, Vec3f(0.0f, 0.0f, 0.0f)) < 1e-9f,
                 "10-bit limited code 64 (black) -> exact 0",
                 "black anchor");

        // kappa 链数学一致性：0.18 = 2.16 * (1/12) 精确成立（无累积漂移）
        Check(std::fabs(2.16f * (1.0f / 12.0f) - 0.18f) < 1e-7f,
              "kappa identity 2.16 * 1/12 == 0.18 exact");
    }

    // ---------------------------------------------------------------
    // [Gate 3] gamma_calib 微调分支（M0 回填模拟）
    // ---------------------------------------------------------------
    std::printf("[Gate 3] gamma_calib calibration branch\n");
    {
        ColorCalibrationConfig calib;
        calib.gamma_calib = 1.04f; // 模拟 M0 实测原厂反差偏移
        const Vec3f tuned =
            ApplyIdtPathA_10BitHlg(Vec3f(0.5f, 0.5f, 0.5f), calib, IdtTargetGamut::kLinearRec709);
        // E=1/12 -> E^1.04 * 2.16
        const double expect = std::pow(1.0 / 12.0, 1.04) * 2.16;
        char detail[96];
        std::snprintf(detail, sizeof(detail), "got %.6f want %.6f",
                      static_cast<double>(tuned.r), expect);
        CheckMsg(std::fabs(tuned.r - static_cast<float>(expect)) < 1e-5f,
                 "gamma_calib 1.04 pow applied before kappa", detail);

        ColorCalibrationConfig unity;
        const Vec3f a =
            ApplyIdtPathA_10BitHlg(Vec3f(0.3f, 0.6f, 0.9f), unity, IdtTargetGamut::kLinearRec709);
        const Vec3f b = ApplyIdtPathA_10BitHlg(
            Vec3f(0.3f, 0.6f, 0.9f), ColorCalibrationConfig(), IdtTargetGamut::kLinearRec709);
        Check(MaxChannelDiff(a, b) == 0.0f, "default gamma 1.0 identical output");
    }

    // ---------------------------------------------------------------
    // [Gate 4] 色域矩阵物理不变量：D65 白点保持 + 中性轴不变 + 采样交叉验证
    // ---------------------------------------------------------------
    std::printf("[Gate 4] Gamut matrices physical invariants\n");
    {
        const Vec3f white(1.0f, 1.0f, 1.0f);
        bool neutral_ok = true;
        for (float t = 0.0f; t <= 2.0f; t += 0.125f) {
            const Vec3f grey(t, t, t);
            const Vec3f vg = TransformGamutBt2020ToVGamut(grey);
            const Vec3f s709 = TransformGamutBt2020ToRec709(grey);
            const Vec3f vg2 = TransformGamutRec709ToVGamut(grey);
            if (std::fabs(vg.r - t) > 2e-4f || std::fabs(vg.g - t) > 2e-4f
                || std::fabs(vg.b - t) > 2e-4f
                || std::fabs(s709.r - t) > 2e-4f || std::fabs(s709.g - t) > 2e-4f
                || std::fabs(s709.b - t) > 2e-4f
                || std::fabs(vg2.r - t) > 2e-4f || std::fabs(vg2.g - t) > 2e-4f
                || std::fabs(vg2.b - t) > 2e-4f) {
                neutral_ok = false;
            }
        }
        Check(neutral_ok, "neutral axis maps onto itself (D65 white preserving, rows sum 1)");

        // 24 色卡近似真实色点跨矩阵往返一致（2020->VGamut 与 2020->709 的一致性由
        // Step 5 达芬奇基准覆盖，此处验证矩阵非线性污染：单色向量不产生 NaN）
        bool finite_ok = true;
        const Vec3f macbeth[6] = {
            Vec3f(0.352f, 0.213f, 0.201f), Vec3f(0.601f, 0.517f, 0.483f),
            Vec3f(0.425f, 0.455f, 0.628f), Vec3f(0.325f, 0.521f, 0.313f),
            Vec3f(0.507f, 0.416f, 0.566f), Vec3f(0.718f, 0.584f, 0.365f),
        };
        for (const Vec3f& c : macbeth) {
            const Vec3f a = TransformGamutBt2020ToVGamut(c);
            const Vec3f b = TransformGamutBt2020ToRec709(c);
            if (!std::isfinite(a.r + a.g + a.b) || !std::isfinite(b.r + b.g + b.b)) {
                finite_ok = false;
            }
        }
        Check(finite_ok, "Macbeth-like patches -> finite outputs");
    }

    // ---------------------------------------------------------------
    // [Gate 5] 路径 B：反 S 中和不动点 + 软膝重归一域（DR-003）
    // ---------------------------------------------------------------
    std::printf("[Gate 5] Path B flatten & renormalized soft knee\n");
    {
        ColorCalibrationConfig calib; // beta_s=0.22, T_k=0.78, max_lin=4.0
        const double m = 0.18;
        const double beta = 0.22;
        const double y_max = std::pow(m, beta); // 压平后白位 = m^beta_s ≈ 0.6857
        const double tk_eff = m + (y_max - m) * ((0.78 - m) / (1.0 - m));

        // 不动点（显示线性域语义）：压平公式的不动点是显示线性 0.18，
        // 对应 709 信号 0.18^(1/2.4) = 0.4894（BT.1886 解码后精确 0.18）。
        // 注意场景 18% 灰的 OETF 信号 0.4087 解码为显示线性 0.117——
        // 路径 B 是显示参照管线，两者本就不应混淆。
        const float signal_disp18 = std::pow(0.18f, 1.0f / 2.4f);
        const Vec3f fixed = ApplyIdtPathB_8BitFallback(
            Vec3f(signal_disp18, signal_disp18, signal_disp18), calib,
            IdtTargetGamut::kLinearRec709);
        char detail[128];
        std::snprintf(detail, sizeof(detail), "signal %.5f -> out %.6f want 0.180000",
                      static_cast<double>(signal_disp18), static_cast<double>(fixed.r));
        CheckMsg(std::fabs(fixed.r - 0.18f) < 2e-4f,
                 "display-linear 18% mid-grey is exact fixed point", detail);

        // DR-003 验证：按规格字面 T_k=0.78，压平后白位 0.686 不可达（死分支）；
        // 重归一后 100% 白削顶（码值 940）必须延展至 max_lin = 4.0
        const Vec3f white_clip = ApplyIdtPathB_8BitFallback(
            Vec3f(1.0f, 1.0f, 1.0f), calib, IdtTargetGamut::kLinearRec709);
        std::snprintf(detail, sizeof(detail), "white clip -> lin %.5f (want 4.0)",
                      static_cast<double>(white_clip.r));
        CheckMsg(MaxChannelDiff(white_clip, Vec3f(4.0f, 4.0f, 4.0f)) < 1e-4f,
                 "DR-003: clipped 100% white extends to max_lin 4.0", detail);

        // 软膝延展穿过 1.0：某个近白电平的输出应跨过 scene 1.0（虚拟线性光区间真实可达）
        bool crosses_one = false;
        for (int code = 800; code <= 940; code += 4) {
            const float c = Code10bitLimitedToFull(code);
            const Vec3f o = ApplyIdtPathB_8BitFallback(
                Vec3f(c, c, c), calib, IdtTargetGamut::kLinearRec709);
            if (o.r > 1.0f && o.r < 4.0f) {
                crosses_one = true;
            }
        }
        Check(crosses_one, "virtual linear range (1.0, 4.0) genuinely reachable");

        // C2 接缝数值探针：在 tk_eff 处一阶/二阶差分无不连续跳变
        {
            const float step = 1e-3f;
            auto path_luma = [&](float t) noexcept -> float {
                const Vec3f o = ApplyIdtPathB_8BitFallback(
                    Vec3f(t, t, t), calib, IdtTargetGamut::kLinearRec709);
                return o.r;
            };
            // 用压平后域的真实等效 8-bit 电平近似 tk_eff：反解 flatten(c_disp) = tk_eff
            const double disp_at_tk = m * std::pow(tk_eff / m, 1.0 / (1.0 - beta));
            const double code_at_tk = std::pow(disp_at_tk, 1.0 / 2.4);
            const float t0 = static_cast<float>(code_at_tk);
            const float d0 = path_luma(t0);
            const float d1 = path_luma(t0 + step);
            const float dm = path_luma(t0 - step);
            const float slope_l = (d0 - dm) / step;
            const float slope_r = (d1 - d0) / step;
            const float curv_l = slope_l - (dm - path_luma(t0 - 2.0f * step)) / step;
            const float curv_r = (path_luma(t0 + 2.0f * step) - d1) / step - slope_r;
            std::snprintf(detail, sizeof(detail),
                          "slope gap %.2e, curvature gap %.2e at T_k'",
                          static_cast<double>(std::fabs(slope_r - slope_l)),
                          static_cast<double>(std::fabs(curv_r - curv_l)));
            CheckMsg(std::fabs(slope_r - slope_l) < 5e-2f && std::fabs(curv_r - curv_l) < 5e-2f,
                     "soft knee junction C1/C2 numeric probe", detail);
        }

        // 软膝以下（真实肤色中间调）不被误伤：压平后 Y ≈ 0.36 < T_k'，输出==压平值
        {
            const Vec3f skin709(0.665f, 0.471f, 0.382f); // 典型浅肤色 Rec.709 信号
            const Vec3f o = ApplyIdtPathB_8BitFallback(skin709, calib, IdtTargetGamut::kLinearRec709);
            const double exp_r = m * std::pow(std::pow(0.665, 2.4) / m, 1.0 - beta);
            std::snprintf(detail, sizeof(detail), "skin R got %.5f want %.5f",
                          static_cast<double>(o.r), exp_r);
            CheckMsg(std::fabs(o.r - static_cast<float>(exp_r)) < 2e-4f,
                     "mid-tone skin below knee passes flatten unchanged", detail);
        }
    }

    // ---------------------------------------------------------------
    // [Gate 6] 路径 B 单通道削顶伪色去饱和保护（真实事故注入）
    // ---------------------------------------------------------------
    std::printf("[Gate 6] Path B highlight chroma desaturation\n");
    {
        ColorCalibrationConfig calib;
        // 真实事故：蓝通道天空削顶 (B=940 码值满幅, R/G 接近满幅) -> 近白高光偏蓝
        const Vec3f clipped_sky(0.97f, 0.95f, 1.0f);
        const Vec3f out = ApplyIdtPathB_8BitFallback(clipped_sky, calib, IdtTargetGamut::kLinearRec709);

        const double m = 0.18;
        const double beta = 0.22;
        const double y_max = std::pow(m, beta);
        const double tk_eff = m + (y_max - m) * ((0.78 - m) / (1.0 - m));
        const double dr = 0.18 * std::pow(std::pow(0.97, 2.4) / m, 1.0 - beta) - 0.0;
        const double dg = 0.18 * std::pow(std::pow(0.95, 2.4) / m, 1.0 - beta);
        const double db = y_max;
        const double y_in = 0.2126 * dr + 0.7152 * dg + 0.0722 * db;
        const double chroma_in = std::sqrt((dr - y_in) * (dr - y_in) + (dg - y_in) * (dg - y_in)
            + (db - y_in) * (db - y_in));
        const double u = (y_in - tk_eff) / (y_max - tk_eff);
        const double s0 = (y_max - tk_eff) / (4.0 - tk_eff);
        // 软膝核（与实现同式的 double 参考）
        const double k = s0 * (u * u + u) / (1.0 + u + 2.0 * (s0 - 1.0) * u * u);
        const double scene_y = tk_eff + (4.0 - tk_eff) * k;
        const double chroma_amplified = chroma_in * (scene_y / y_in);
        const double rel_sat = chroma_in / y_in;
        const double neutral_w = 1.0 / (1.0 + 2.0 * rel_sat);
        const double chroma_expect = chroma_amplified * neutral_w;
        const double y_out = Luma709(out);
        const double chroma_out = std::sqrt(
            (out.r - y_out) * (out.r - y_out)
            + (out.g - y_out) * (out.g - y_out)
            + (out.b - y_out) * (out.b - y_out));

        char detail[160];
        std::snprintf(detail, sizeof(detail),
                      "chroma out %.6f vs expect(damped) %.6f vs amplified %.6f",
                      chroma_out, chroma_expect, chroma_amplified);
        const bool damped = chroma_out < chroma_amplified * 0.999f;
        const bool accurate = std::fabs(chroma_out - chroma_expect) < 3e-4f;
        const bool luma_anchor = std::fabs(Luma709(out) - scene_y) < 3e-4f;
        CheckMsg(damped && accurate && luma_anchor,
                 "clipped-sky chroma damped by neutral weight, luma anchored to knee",
                 detail);

        // 亮度精确锚定 + 输出有限且被延展域包含
        const bool bounded = out.r > 0.0f && out.r < 4.0f + 1e-3f
            && out.g > 0.0f && out.g < 4.0f + 1e-3f && out.b > 0.0f && out.b < 4.0f + 1e-3f
            && std::isfinite(out.r + out.g + out.b);
        Check(bounded, "output finite within (0, max_lin] envelope");

        // beta_s = 0 时软膝行为退化为规格字面域（白位 1.0，T_k 直接可达）
        {
            ColorCalibrationConfig no_beta;
            no_beta.inv_s_contrast = 0.0f;
            const Vec3f w = ApplyIdtPathB_8BitFallback(
                Vec3f(1.0f, 1.0f, 1.0f), no_beta, IdtTargetGamut::kLinearRec709);
            CheckMsg(std::fabs(w.r - 4.0f) < 1e-4f && std::fabs(w.g - 4.0f) < 1e-4f,
                     "beta_s=0 degenerates to literal spec domain (white -> 4.0)",
                     "white anchor");
        }
    }

    // ---------------------------------------------------------------
    // [Gate 7] Rec.709 OETF：发布常数现实接缝 + 交叉验证
    // ---------------------------------------------------------------
    std::printf("[Gate 7] Rec.709 OETF published-constant reality\n");
    {
        // 公开事实锚点：OETF(0.18) ≈ 0.4087
        const double ref18 = Ref709Oetf(0.18);
        CheckMsg(std::fabs(Rec709Oetf(0.18f) - static_cast<float>(ref18)) < 1e-6f
                     && std::fabs(Rec709Oetf(0.18f) - 0.4087f) < 5e-4f,
                 "OETF(0.18) == 0.4087 (public anchor + double cross-check)",
                 "18% grey encode");

        // 现实接缝：BT.709 发布常数（4.5 / 1.099 / 0.099）在 0.018 处有 ~2.3e-4 固有缝隙，
        // 理想化断言（<1e-6）是错的——按现实容差 5e-4 断言
        const float seam = std::fabs(Rec709Oetf(0.018f) - 4.5f * 0.018f);
        char detail[96];
        std::snprintf(detail, sizeof(detail), "published seam = %.2e (known, < 5e-4)",
                      static_cast<double>(seam));
        CheckMsg(seam < 5e-4f && seam > 1e-5f,
                 "OETF junction seam matches published-constant reality", detail);

        // 逆变换往返 [0,1]：发布常数双分支阈值（0.018 线性 / 0.081 信号）不对称，
        // 接缝带 [0.0805, 0.0815] 内 encode∘decode 存在 ~2.5e-4 固有偏差——
        // 现实断言：带外 < 1e-5，带内 < 5e-4 绝对误差
        bool rt_ok = true;
        float worst = 0.0f;
        float seam_worst = 0.0f;
        for (int i = 1; i <= 2000; ++i) {
            const float v = static_cast<float>(i) / 2000.0f;
            const float lin = Rec709InverseOetf(v);
            const float err = std::fabs(Rec709Oetf(lin) - v);
            if (v > 0.0805f && v < 0.0815f) {
                if (err > seam_worst) {
                    seam_worst = err;
                }
                if (err > 5e-4f) {
                    rt_ok = false;
                }
            } else {
                if (err > worst) {
                    worst = err;
                }
                if (err > 1e-5f) {
                    rt_ok = false;
                }
            }
        }
        std::snprintf(detail, sizeof(detail), "band %.3e / out-of-band %.3e",
                      static_cast<double>(seam_worst), static_cast<double>(worst));
        CheckMsg(rt_ok, "709 roundtrip: seam-band 5e-4, elsewhere 1e-5 (published reality)",
                 detail);
    }

    std::printf("\n=== Verdict: %s (%d failed check(s)) ===\n",
                g_failed_checks == 0 ? "ACCEPTED" : "REJECTED", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}
