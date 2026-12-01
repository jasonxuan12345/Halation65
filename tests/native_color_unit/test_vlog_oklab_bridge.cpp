/**
 * @file test_vlog_oklab_bridge.cpp
 * @brief M1 Step 3 验收压测 (2/2)：V-Log 桥接与 OKLab/OKLCh 基元
 *
 * 测试设计原则【接近现实，拒绝理想化】：
 *  1. V-Log 全域往返采用【现实曝光分布】采样：摄影场景线性动态集中在 [0.001, 4.0]，
 *     按 log 域均匀取点（每 EV 等权），而非理想化的线性均匀——后者会虚高暗部权重、
 *     漏掉高光端真实误差；
 *  2. 边界注入真实信号：V-Log 分段切换点 x=0.01 (y=0.181) 附近 ±1 LSB(10-bit) 的
 *     码值抖动、黑位 y=0.125 以下钳制区、V-Gamut 越界负值线性；
 *  3. OKLab 采用独立 double 参考实现全域交叉验证 + Ottosson 结构不变量
 *     （中性轴 a=b=0、L 对灰轴的单调性）+ [0,4]^3 越界域往返；
 *  4. OKLCh 极坐标做 C=0 退化、h 角连续性（跨 ±pi 分支）等现实陷阱用例。
 */
#include "cst_transform.h"

#include <cmath>
#include <cstdio>

namespace {

using lut_engine::color::Linear709ToOklab;
using lut_engine::color::LinearToVLog;
using lut_engine::color::OklabToLinear709;
using lut_engine::color::OklabToOklch;
using lut_engine::color::OklchToOklab;
using lut_engine::color::Rec709InverseOetf;
using lut_engine::color::Rec709Oetf;
using lut_engine::color::Vec3f;
using lut_engine::color::VLogToLinear;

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

// ---- 独立 double 参考实现 ----

double RefVLog(double x) noexcept {
    if (x < 0.01) {
        return 5.6 * x + 0.125;
    }
    return 0.241514 * std::log10(x + 0.00873) + 0.598206;
}

double RefVLogInv(double v) noexcept {
    if (v <= 0.125) {
        return 0.0;
    }
    if (v < 0.181) {
        return (v - 0.125) / 5.6;
    }
    return std::pow(10.0, (v - 0.598206) / 0.241514) - 0.00873;
}

struct Double3 {
    double x = 0.0;
    double y = 0.0;
    double z = 0.0;
};

Double3 RefOklab(double r, double g, double b) noexcept {
    const double l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
    const double m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
    const double s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;
    const double lp = l > 0.0 ? std::cbrt(l) : 0.0;
    const double mp = m > 0.0 ? std::cbrt(m) : 0.0;
    const double sp = s > 0.0 ? std::cbrt(s) : 0.0;
    return Double3{
        0.2104542553 * lp + 0.7936177850 * mp - 0.0040720468 * sp,
        1.9779984951 * lp - 2.4285922050 * mp + 0.4505937099 * sp,
        0.0259040371 * lp + 0.7827717662 * mp - 0.8086757660 * sp,
    };
}

} // namespace

int main() {
    std::printf("=== Halation65 M1 Step 3 Acceptance: V-Log & OKLab bridge ===\n\n");

    // ---------------------------------------------------------------
    // [Gate 1] V-Log 公开锚点 + 白皮书数学核验
    // ---------------------------------------------------------------
    std::printf("[Gate 1] V-Log official anchors\n");
    {
        char detail[128];
        // 中灰锚点（验收标准：锚点核验；官方白皮书数学值 0.4233，见 DR-002）
        const double ref_mid = RefVLog(0.18);
        const float got_mid = LinearToVLog(0.18f);
        std::snprintf(detail, sizeof(detail), "got %.7f, double-ref %.7f, official 0.4233",
                      static_cast<double>(got_mid), ref_mid);
        CheckMsg(std::fabs(got_mid - static_cast<float>(ref_mid)) < 1e-6f
                     && std::fabs(got_mid - 0.4233f) < 5e-4f,
                 "LinearToVLog(0.18) == official 0.4233 anchor (DR-002)", detail);

        // 黑位：x=0 -> 0.125（V-Log 白皮书定义）
        Check(std::fabs(LinearToVLog(0.0f) - 0.125f) < 1e-7f, "V-Log(0) == 0.125 black definition");
        // 负值钳制：现实信号 glitch（去马赛克负涟波）
        Check(std::fabs(LinearToVLog(-0.03f) - 0.125f) < 1e-7f, "negative linear clamped to black");

        // 90% 漫反射白（现实曝光参考位）：V-Log ≈ 0.588
        const double ref90 = RefVLog(0.9);
        std::snprintf(detail, sizeof(detail), "V-Log(0.9) = %.6f", ref90);
        CheckMsg(std::fabs(LinearToVLog(0.9f) - static_cast<float>(ref90)) < 1e-6f,
                 "V-Log(90% white) matches double reference", detail);

        // 分段切换点 x=0.01：y 理论 0.181，发布常数实际存在 ~7e-6 固有接缝（现实值）
        const double at_cut = RefVLog(0.01);
        const float seam = std::fabs(LinearToVLog(0.01f) - 0.181f);
        std::snprintf(detail, sizeof(detail), "y(0.01) = %.7f, seam vs 0.181 = %.2e",
                      at_cut, static_cast<double>(seam));
        CheckMsg(seam < 1e-5f, "x=0.01 cut seam matches published-constant reality (< 1e-5)",
                 detail);

        // 4.0 线性高光（V-Log 定义上限区）：真实摄影 4 档高光位
        const double ref40 = RefVLog(4.0);
        std::snprintf(detail, sizeof(detail), "V-Log(4.0) = %.6f (4-stop highlight)",
                      ref40);
        CheckMsg(std::fabs(LinearToVLog(4.0f) - static_cast<float>(ref40)) < 1e-6f,
                 "V-Log(4.0) 4-stop highlight anchor", detail);
    }

    // ---------------------------------------------------------------
    // [Gate 2] V-Log 往返：现实曝光分布采样 + 分段边界抖动注入
    // ---------------------------------------------------------------
    std::printf("[Gate 2] V-Log roundtrip (realistic exposure distribution)\n");
    {
        bool rt_ok = true;
        bool near_cut_ok = true;
        double worst = 0.0;
        char detail[128];

        // 现实分布：80% 采样点按 log 域均匀铺 [0.001, 4.0]（每 EV 等权），
        // 20% 加密覆盖暗部脚 [0.0005, 0.01]（阴影噪声底层真实活动区）
        for (int i = 0; i < 20000; ++i) {
            double x;
            if (i < 16000) {
                const double t = static_cast<double>(i) / 16000.0;
                x = std::pow(10.0, -3.0 + t * (std::log10(4.0) + 3.0));
            } else {
                const double t = static_cast<double>(i - 16000) / 4000.0;
                x = 0.0005 + t * 0.0095;
            }
            const float v = LinearToVLog(static_cast<float>(x));
            const float back = VLogToLinear(v);
            const double rel = std::fabs(static_cast<double>(back) - x) / x;
            if (rel > worst) {
                worst = rel;
            }
            if (rel > 1e-5) {
                rt_ok = false;
            }
        }
        std::snprintf(detail, sizeof(detail), "worst relative roundtrip err %.3e", worst);
        CheckMsg(rt_ok, "log-distributed roundtrip [0.0005, 4.0] relative < 1e-5", detail);

        // 10-bit 码值粒度抖动注入：y=0.181 附近 ±1/1024 的码值抖动必须稳定落在
        // 同一分支内且往返连续（真实 ISP 量化噪声）
        const float step10 = 1.0f / 1024.0f;
        for (int k = -3; k <= 3; ++k) {
            const float v = 0.181f + static_cast<float>(k) * step10;
            const double lin = static_cast<double>(VLogToLinear(v));
            const double ref = RefVLogInv(static_cast<double>(v));
            if (lin <= 0.0 || std::fabs(lin - ref) / ref > 1e-4) {
                near_cut_ok = false;
            }
        }
        Check(near_cut_ok, "cut-point ±1 LSB(10bit) quantized inputs decode stably");

        // 黑位以下（码值 < 0.125）：现实 10-bit 超黑码值注入 -> 精确 0
        bool black_ok = true;
        for (int k = 0; k < 20; ++k) {
            const float v = 0.125f - static_cast<float>(k + 1) * (0.125f / 20.0f);
            if (VLogToLinear(v) != 0.0f) {
                black_ok = false;
            }
        }
        Check(black_ok, "sub-black codes decode to exact 0");

        // 超白（y>0.74 以上，超出 V-Log 4.0 定义域的现实过曝码值）解码有界
        const float over = VLogToLinear(0.85f);
        Check(over > 4.0f && std::isfinite(over), "over-range code decodes finite beyond 4.0");
    }

    // ---------------------------------------------------------------
    // [Gate 3] Rec.709 OETF/逆：现实 RGB 工作流往返
    // ---------------------------------------------------------------
    std::printf("[Gate 3] Rec.709 bridge roundtrip\n");
    {
        bool ok = true;
        double worst = 0.0;
        char detail[128];
        for (int i = 1; i < 4096; ++i) {
            const double lin = std::pow(10.0, -4.0 + 4.0 * static_cast<double>(i) / 4096.0);
            if (lin > 1.0) {
                break;
            }
            const float code = Rec709Oetf(static_cast<float>(lin));
            const float back = Rec709InverseOetf(code);
            const double rel = std::fabs(static_cast<double>(back) - lin) / lin;
            if (rel > worst) {
                worst = rel;
            }
            if (rel > 1e-5) {
                ok = false;
            }
        }
        std::snprintf(detail, sizeof(detail), "worst relative %.3e over log-distributed [1e-4,1]",
                      worst);
        CheckMsg(ok, "709 encode/decode log-distributed roundtrip < 1e-5", detail);
    }

    // ---------------------------------------------------------------
    // [Gate 4] OKLab：结构不变量 + 独立 double 全域交叉验证
    // ---------------------------------------------------------------
    std::printf("[Gate 4] OKLab structural invariants & cross-check\n");
    {
        char detail[128];
        // Ottosson 构造不变量：中性灰轴 -> a == b == 0（M2 行和恒等的数学结果）
        bool neutral_ok = true;
        for (int i = 0; i <= 40; ++i) {
            const float t = static_cast<float>(i) / 40.0f;
            const Vec3f lab = Linear709ToOklab(Vec3f(t, t, t));
            if (std::fabs(lab.g) > 1e-5f || std::fabs(lab.b) > 1e-5f) {
                neutral_ok = false;
            }
            // L 沿灰轴解析等于 cbrt(t)：M1 行和恒 1 的直接推论
            if (std::fabs(lab.r - std::cbrt(static_cast<double>(t))) > 1e-5f) {
                neutral_ok = false;
            }
        }
        Check(neutral_ok, "neutral axis -> a=b=0 and L == cbrt(t) exactly");

        // 独立 double 参考：真实色相环采样（Macbeth + 肤色 + 高饱和面料近似色）
        bool cross_ok = true;
        double worst = 0.0;
        const Double3 probes[] = {
            RefOklab(0.352, 0.213, 0.201), RefOklab(0.601, 0.517, 0.483),
            RefOklab(0.425, 0.455, 0.628), RefOklab(0.325, 0.521, 0.313),
            RefOklab(0.507, 0.416, 0.566), RefOklab(0.718, 0.584, 0.365),
            RefOklab(0.78, 0.56, 0.48), // 浅肤色
            RefOklab(0.12, 0.08, 0.05), // 深肤色
            RefOklab(0.9, 0.1, 0.1),    // 高饱和红
            RefOklab(0.05, 0.5, 0.9),   // 高饱和蓝
            RefOklab(2.0, 1.5, 0.5),    // 越界高光
        };
        const Vec3f inputs[] = {
            Vec3f(0.352f, 0.213f, 0.201f), Vec3f(0.601f, 0.517f, 0.483f),
            Vec3f(0.425f, 0.455f, 0.628f), Vec3f(0.325f, 0.521f, 0.313f),
            Vec3f(0.507f, 0.416f, 0.566f), Vec3f(0.718f, 0.584f, 0.365f),
            Vec3f(0.78f, 0.56f, 0.48f),
            Vec3f(0.12f, 0.08f, 0.05f),
            Vec3f(0.9f, 0.1f, 0.1f),
            Vec3f(0.05f, 0.5f, 0.9f),
            Vec3f(2.0f, 1.5f, 0.5f),
        };
        for (size_t i = 0; i < sizeof(probes) / sizeof(probes[0]); ++i) {
            const Vec3f got = Linear709ToOklab(inputs[i]);
            const double d = std::fabs(static_cast<double>(got.r) - probes[i].x)
                + std::fabs(static_cast<double>(got.g) - probes[i].y)
                + std::fabs(static_cast<double>(got.b) - probes[i].z);
            if (d > worst) {
                worst = d;
            }
            if (d > 2e-6) {
                cross_ok = false;
            }
        }
        std::snprintf(detail, sizeof(detail), "worst L1 diff %.3e over 11 real-world probes",
                      worst);
        CheckMsg(cross_ok, "independent double cross-check (real color probes)", detail);

        // 规格红线细节：Gamma 编码信号若未解码直接进 OKLab 是现实最常见事故——
        // 验证解码链正确性：OETF^-1(0.5) 应为线性 0.0908（(0.5+0.099)/1.099)^2.2222）
        const float lin_half = Rec709InverseOetf(0.5f);
        const double expect_half = std::pow((0.5 + 0.099) / 1.099, 1.0 / 0.45);
        std::snprintf(detail, sizeof(detail), "decode(0.5) = %.6f want %.6f",
                      static_cast<double>(lin_half), expect_half);
        CheckMsg(std::fabs(lin_half - static_cast<float>(expect_half)) < 1e-6f,
                 "gamma decode chain (most common real-world misuse guarded)", detail);
    }

    // ---------------------------------------------------------------
    // [Gate 5] OKLab 往返：[0,4]^3 越界域 + 负值域现实陷阱
    // ---------------------------------------------------------------
    std::printf("[Gate 5] OKLab roundtrip including out-of-gamut\n");
    {
        bool rt_ok = true;
        double worst = 0.0;
        char detail[128];

        // 现实越界域：Base LUT 输出可超 1（软膝延展至 4.0），采样 [0, 4]^3
        unsigned int rng = 0x5461u; // LCG 可复现
        for (int i = 0; i < 20000; ++i) {
            rng = rng * 1664525u + 1013904223u;
            const float r = static_cast<float>(rng & 0xFFFFu) / 16383.75f; // [0,4]
            rng = rng * 1664525u + 1013904223u;
            const float g = static_cast<float>(rng & 0xFFFFu) / 16383.75f;
            rng = rng * 1664525u + 1013904223u;
            const float b = static_cast<float>(rng & 0xFFFFu) / 16383.75f;
            const Vec3f lab = Linear709ToOklab(Vec3f(r, g, b));
            const Vec3f back = OklabToLinear709(lab);
            const double err = std::fabs(static_cast<double>(back.r) - r)
                + std::fabs(static_cast<double>(back.g) - g)
                + std::fabs(static_cast<double>(back.b) - b);
            if (err > worst) {
                worst = err;
            }
            if (err > 1e-4) {
                rt_ok = false;
            }
        }
        std::snprintf(detail, sizeof(detail), "worst L1 %.3e over 20k uniform [0,4]^3", worst);
        CheckMsg(rt_ok, "roundtrip [0,4]^3 (LUT headroom domain) L1 < 1e-4", detail);

        // 负值现实陷阱：OKLab 中 a/b 大负值（深绿外域）反解出负线性 -> 实现不崩溃
        const Vec3f extreme = OklabToLinear709(Vec3f(0.5f, -0.4f, -0.3f));
        Check(std::isfinite(extreme.r + extreme.g + extreme.b),
              "extreme negative a/b decodes finite (no NaN)");
    }

    // ---------------------------------------------------------------
    // [Gate 6] OKLCh 极坐标现实陷阱
    // ---------------------------------------------------------------
    std::printf("[Gate 6] OKLCh polar edge cases\n");
    {
        char detail[128];
        // C=0 退化：中性色 -> C==0 且 h 有定义值（atan2(0,0) 实现定义，不得 NaN）
        const lut_engine::color::Oklch grey = OklabToOklch(Vec3f(0.7f, 0.0f, 0.0f));
        std::snprintf(detail, sizeof(detail), "grey C=%.3e h=%.3e",
                      static_cast<double>(grey.c), static_cast<double>(grey.h));
        CheckMsg(grey.c == 0.0f && std::isfinite(grey.h),
                 "C=0 degenerate: finite hue, zero chroma", detail);

        // 跨 ±pi 分支往返：高品红角接近 atan2 分支线
        bool polar_ok = true;
        for (int k = 0; k < 24; ++k) {
            const float h = -3.14159f + (6.28318f * static_cast<float>(k) / 24.0f);
            const float c = 0.1f + 0.15f * static_cast<float>(k % 5);
            const Vec3f lab = OklchToOklab(lut_engine::color::Oklch{0.6f, c, h});
            const lut_engine::color::Oklch back = OklabToOklch(lab);
            // 色度往返精确；色相因 atan2 分支需按角度环差归一
            float dh = back.h - h;
            while (dh > 3.14159f) {
                dh -= 6.28318f;
            }
            while (dh < -3.14159f) {
                dh += 6.28318f;
            }
            if (std::fabs(back.c - c) > 1e-6f || std::fabs(dh) > 1e-5f
                || std::fabs(back.l - 0.6f) > 1e-6f) {
                polar_ok = false;
            }
        }
        Check(polar_ok, "24-angle polar roundtrip with branch wrap normalization");

        // 混合链：OKLab -> OKLCh -> OKLab -> Linear 全链与直接反解一致
        const Vec3f src(0.85f, 0.45f, 0.35f); // 现实浅肤色线性
        const Vec3f lab = Linear709ToOklab(src);
        const Vec3f via_lch = OklchToOklab(OklabToOklch(lab));
        const Vec3f direct = OklabToLinear709(lab);
        const Vec3f indirect = OklabToLinear709(via_lch);
        std::snprintf(detail, sizeof(detail), "max diff %.3e",
                      static_cast<double>(std::fabs(direct.r - indirect.r)
                          + std::fabs(direct.g - indirect.g)
                          + std::fabs(direct.b - indirect.b)));
        CheckMsg(direct.r == indirect.r && direct.g == indirect.g && direct.b == indirect.b,
                 "OKLab->OKLCh->OKLab is bit-transparent for full pipeline", detail);
    }

    std::printf("\n=== Verdict: %s (%d failed check(s)) ===\n",
                g_failed_checks == 0 ? "ACCEPTED" : "REJECTED", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}
