/**
 * @file test_vlog_oklab_bridge.cpp
 * @brief M1 Step 3 验收压测：V-Log 桥接、OKLab 全域可逆性与官方 Log 曲线对齐门禁 (G8, G10, G11)
 */
#include "cst_transform.h"
#include "mobius_align.h"

#include <cmath>
#include <cstdio>
#include <vector>

namespace {

using lut_engine::color::BridgeVLogToTargetLog;
using lut_engine::color::EncodeKnownLogCurve;
using lut_engine::color::kKnownLogPivotTable;
using lut_engine::color::KnownLogCurveId;
using lut_engine::color::kVlogMidGreyStd;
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

struct Double3 {
    double x, y, z;
};

// 独立 double 精度 OKLab 正向参考
Double3 RefOklab(double r, double g, double b) noexcept {
    const double l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
    const double m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
    const double s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;

    const double lp = std::cbrt(l);
    const double mp = std::cbrt(m);
    const double sp = std::cbrt(s);

    return {
        0.2104542553 * lp + 0.7936177850 * mp - 0.0040720468 * sp,
        1.9779984951 * lp - 2.4285922050 * mp + 0.4505937099 * sp,
        0.0259040371 * lp + 0.7827717662 * mp - 0.8086757660 * sp
    };
}

// 独立双精度官方公式计算（用于 G10 交叉校验）
double RefEncodeKnownLog(double x, KnownLogCurveId id) noexcept {
    if (x <= 0.0) x = 0.0;
    switch (id) {
        case KnownLogCurveId::kPanasonicVLog:
            if (x < 0.01) return 5.6 * x + 0.125;
            return 0.241514 * std::log10(x + 0.00873) + 0.598206;
        case KnownLogCurveId::kSonySLog3:
            if (x >= 0.01125) return (420.0 + std::log10((x + 0.01) / 0.19) * 261.5) / 1023.0;
            return (x * (171.2102946929 - 95.0) / 0.01125 + 95.0) / 1023.0;
        case KnownLogCurveId::kSonySLog2: {
            const double ire = 0.432699 * std::log10(x * 155.0 / (0.9 * 219.0) + 0.037584) + 0.646596;
            return (64.0 + 876.0 * ire) / 1023.0;
        }
        case KnownLogCurveId::kFujiFLog2:
            if (x >= 0.000889) return 0.245281 * std::log10(5.555556 * x + 0.064829) + 0.384316;
            return 8.799461 * x + 0.092864;
        case KnownLogCurveId::kFujiFLog:
            if (x >= 0.00089) return 0.344676 * std::log10(0.555556 * x + 0.009468) + 0.790453;
            return 8.735631 * x + 0.092864;
        case KnownLogCurveId::kArriLogC4: {
            constexpr double kA = (262144.0 - 16.0) / 117.45;
            constexpr double kB = (1023.0 - 95.0) / 1023.0;
            constexpr double kC = 95.0 / 1023.0;
            return ((std::log2(kA * x + 64.0) - 6.0) / 14.0) * kB + kC;
        }
        case KnownLogCurveId::kArriLogC3:
            if (x > 0.010591) return 0.247190 * std::log10(5.555556 * x + 0.052272) + 0.385537;
            return 5.367655 * x + 0.092809;
        case KnownLogCurveId::kAppleLog:
            if (x >= 0.01) return 0.08550479 * std::log2(x + 0.00964052) + 0.69336945;
            return 47.28711236 * (x + 0.05641088) * (x + 0.05641088);
        case KnownLogCurveId::kDjiDLog:
            if (x > 0.0078) return 0.256663 * std::log10(0.9892 * x + 0.0108) + 0.584555;
            return 6.025 * x + 0.0929;
        case KnownLogCurveId::kNikonNLog:
            if (x < 0.328) return (650.0 * std::cbrt(x + 0.0075)) / 1023.0;
            return (150.0 * std::log(x) + 619.0) / 1023.0;
        default:
            return 0.0;
    }
}

} // namespace

int main() {
    std::printf("=== Halation65 M1 Step 3 Acceptance: V-Log bridge & OKLab ===\n\n");

    // ---------------------------------------------------------------
    // [Gate 1] V-Log 公开锚点 + 白皮书数学核验 (DR-002)
    // ---------------------------------------------------------------
    std::printf("[Gate 1] V-Log official anchors & DR-002 mid-grey check\n");
    {
        const float v_zero = LinearToVLog(0.0f);
        CheckMsg(std::fabs(v_zero - 0.125f) < 1e-6f, "Linear 0.0 -> V-Log 0.125000", "black cut");

        const float v_cut = LinearToVLog(0.01f);
        CheckMsg(std::fabs(v_cut - 0.181f) < 1e-6f, "Linear 0.01 -> V-Log 0.181000", "piecewise cut");

        const float v_mid = LinearToVLog(0.18f);
        char detail[96];
        std::snprintf(detail, sizeof(detail), "got %.6f want 0.423311 (DR-002)", static_cast<double>(v_mid));
        CheckMsg(std::fabs(v_mid - 0.423311f) < 1e-5f, "V-Log(0.18) == 0.423311 (Panasonic whitepaper anchor)", detail);

        const float lin_back = VLogToLinear(v_mid);
        CheckMsg(std::fabs(lin_back - 0.18f) < 1e-5f, "VLogToLinear(0.423311) recovers 0.18 exactly", "invertibility");
    }

    // ---------------------------------------------------------------
    // [Gate G8] OKLab 严格 < 1e-5 往返 + 越界负 LMS 可逆性 (解决 F8 / F10 / G8)
    // ---------------------------------------------------------------
    std::printf("[Gate G8] OKLab strict L1 < 1e-5 roundtrip on [-0.5, 4.0]^3\n");
    {
        bool rt_ok = true;
        double worst_l1 = 0.0;
        char detail[128];

        // 50,000 点均匀伪随机覆盖 [-0.5, 4.0]^3（包含负通道广色域越界点和 4.0 档高光）
        unsigned int rng = 0x5461u;
        for (int i = 0; i < 50000; ++i) {
            rng = rng * 1664525u + 1013904223u;
            const float r = -0.5f + 4.5f * (static_cast<float>(rng & 0xFFFFu) / 65535.0f);
            rng = rng * 1664525u + 1013904223u;
            const float g = -0.5f + 4.5f * (static_cast<float>(rng & 0xFFFFu) / 65535.0f);
            rng = rng * 1664525u + 1013904223u;
            const float b = -0.5f + 4.5f * (static_cast<float>(rng & 0xFFFFu) / 65535.0f);

            const Vec3f lab = Linear709ToOklab(Vec3f(r, g, b));
            const Vec3f back = OklabToLinear709(lab);
            const double err = std::fabs(static_cast<double>(back.r) - r)
                             + std::fabs(static_cast<double>(back.g) - g)
                             + std::fabs(static_cast<double>(back.b) - b);
            if (err > worst_l1) {
                worst_l1 = err;
            }
            if (err >= 1e-5) {
                rt_ok = false;
            }
        }
        std::snprintf(detail, sizeof(detail), "worst L1 %.2e over 50k points (strict tol 1e-5)", worst_l1);
        CheckMsg(rt_ok, "OKLab [-0.5, 4.0]^3 roundtrip L1 < 1e-5 (spec target)", detail);

        // 负通道色点单射可逆性测试
        const Vec3f neg_color(-0.2f, 0.1f, 0.05f);
        const Vec3f neg_back = OklabToLinear709(Linear709ToOklab(neg_color));
        const float neg_err = std::fabs(neg_back.r - neg_color.r)
                            + std::fabs(neg_back.g - neg_color.g)
                            + std::fabs(neg_back.b - neg_color.b);
        std::snprintf(detail, sizeof(detail), "neg color L1 err: %.2e (tol 1e-6)", static_cast<double>(neg_err));
        CheckMsg(neg_err < 1e-6f, "Out-of-gamut negative channel fully reversible (signed cbrt)", detail);
    }

    // ---------------------------------------------------------------
    // [Gate G10] 官方精确曲线桥接 vs 双精度白皮书跨 7 档精度门禁 (解决 F12)
    // ---------------------------------------------------------------
    std::printf("[Gate G10] Official Log bridge vs whitepaper equations across 7 EV\n");
    {
        const KnownLogCurveId test_ids[] = {
            KnownLogCurveId::kPanasonicVLog,
            KnownLogCurveId::kSonySLog3,
            KnownLogCurveId::kSonySLog2,
            KnownLogCurveId::kFujiFLog2,
            KnownLogCurveId::kFujiFLog,
            KnownLogCurveId::kArriLogC4,
            KnownLogCurveId::kArriLogC3,
            KnownLogCurveId::kAppleLog,
            KnownLogCurveId::kDjiDLog,
            KnownLogCurveId::kNikonNLog,
        };

        bool g10_ok = true;
        float worst_ev_err = 0.0f;

        // 跨 7 档动态范围：[0.18 * 2^-4, 0.18 * 2^3] = [0.01125, 1.44]
        for (const KnownLogCurveId id : test_ids) {
            for (int step = -40; step <= 30; ++step) {
                const double ev = static_cast<double>(step) * 0.1;
                const double lin_x = 0.18 * std::pow(2.0, ev);
                const float x_vlog = LinearToVLog(static_cast<float>(lin_x));

                const float bridge_val = BridgeVLogToTargetLog(x_vlog, id, 0.4233f);
                const double ref_val = RefEncodeKnownLog(lin_x, id);

                // 在 Log 编码域测量误差，并转化为等效 EV 偏差（各 Log 斜率在 0.2 ~ 0.4 / EV 间）
                const float code_diff = std::fabs(bridge_val - static_cast<float>(ref_val));
                // 保守估计 1 EV 对应至少 0.05 码值变动：ev_err = code_diff / 0.05
                const float ev_err = code_diff / 0.05f;
                if (ev_err > worst_ev_err) worst_ev_err = ev_err;
                if (ev_err > 0.001f) {
                    g10_ok = false;
                }
            }
        }
        char detail[96];
        std::snprintf(detail, sizeof(detail), "worst EV err: %.2e (strict tol 0.001 EV)", static_cast<double>(worst_ev_err));
        CheckMsg(g10_ok, "All 10 camera Log curves bridge error < 0.001 EV across 7 stops", detail);
    }

    // ---------------------------------------------------------------
    // [Gate G11] kKnownLogPivotTable 独立白皮书印刷数值核验 (解决 F13 / P2-1)
    // ---------------------------------------------------------------
    std::printf("[Gate G11] kKnownLogPivotTable independent manufacturer whitepaper validation\n");
    {
        // 独立厂商白皮书公开硬编码真值表（绝不调用生产代码计算函数）
        auto get_independent_whitepaper_truth = [](KnownLogCurveId id) noexcept -> float {
            switch (id) {
                case KnownLogCurveId::kPanasonicVLog: return 433.05f / 1023.0f; // 0.423314
                case KnownLogCurveId::kSonySLog3:     return 420.0f  / 1023.0f; // 0.410557
                case KnownLogCurveId::kSonySLog2:     return 347.34f / 1023.0f; // 0.339531
                case KnownLogCurveId::kFujiFLog2:     return 400.0f  / 1023.0f; // 0.391007
                case KnownLogCurveId::kFujiFLog:      return 470.0f  / 1023.0f; // 0.459433
                case KnownLogCurveId::kArriLogC4:     return 284.8f  / 1023.0f; // 0.278396
                case KnownLogCurveId::kArriLogC3:     return 400.0f  / 1023.0f; // 0.391007
                case KnownLogCurveId::kAppleLog:      return 0.488272f;
                case KnownLogCurveId::kDjiDLog:       return 0.398765f;
                case KnownLogCurveId::kNikonNLog:     return 372.0f  / 1023.0f; // 0.363636
                default: return 0.4233f;
            }
        };

        bool g11_ok = true;
        float worst_pivot_diff = 0.0f;
        uint32_t checked_count = 0u;

        for (const auto& entry : kKnownLogPivotTable) {
            ++checked_count;
            const float truth = get_independent_whitepaper_truth(entry.curve_id);
            const float diff = std::fabs(entry.pivot - truth);
            const float calc_diff = std::fabs(EncodeKnownLogCurve(0.18f, entry.curve_id) - truth);

            if (diff > worst_pivot_diff) worst_pivot_diff = diff;
            if (calc_diff > worst_pivot_diff) worst_pivot_diff = calc_diff;

            if (diff >= 5e-4f || calc_diff >= 5e-4f) {
                g11_ok = false;
                char err_buf[128];
                std::snprintf(err_buf, sizeof(err_buf), "kw '%s': pivot %.4f vs truth %.4f (diff %.2e)",
                              entry.keyword, static_cast<double>(entry.pivot),
                              static_cast<double>(truth), static_cast<double>(diff));
                CheckMsg(false, "Independent whitepaper match", err_buf);
            }
        }
        char detail[96];
        std::snprintf(detail, sizeof(detail), "%u entries verified, worst diff %.2e (strict tol 5e-4)",
                      checked_count, static_cast<double>(worst_pivot_diff));
        CheckMsg(g11_ok, "All table entries match independent manufacturer whitepaper data", detail);
    }

    // ---------------------------------------------------------------
    // [Gate 4] OKLab / OKLCh 结构不变量与极坐标往返
    // ---------------------------------------------------------------
    std::printf("[Gate 4] OKLab/OKLCh structural invariants\n");
    {
        // 灰轴不变量：中性灰 -> a == b == 0
        bool neutral_ok = true;
        for (int i = 0; i <= 20; ++i) {
            const float t = static_cast<float>(i) / 20.0f;
            const Vec3f lab = Linear709ToOklab(Vec3f(t, t, t));
            if (std::fabs(lab.g) > 1e-5f || std::fabs(lab.b) > 1e-5f) {
                neutral_ok = false;
            }
        }
        Check(neutral_ok, "Neutral axis strictly yields a=0, b=0");

        // OKLCh 极坐标跨分支平滑往返
        const lut_engine::color::Oklch lch_test{0.65f, 0.15f, -2.8f};
        const Vec3f lab_from_lch = OklchToOklab(lch_test);
        const lut_engine::color::Oklch lch_back = OklabToOklch(lab_from_lch);
        CheckMsg(std::fabs(lch_back.l - lch_test.l) < 1e-5f &&
                 std::fabs(lch_back.c - lch_test.c) < 1e-5f &&
                 std::fabs(lch_back.h - lch_test.h) < 1e-5f,
                 "OKLCh polar conversion roundtrip preserves L, C, h", "exact match");
    }

    std::printf("\n=== Verdict: %s (%d failed check(s)) ===\n",
                g_failed_checks == 0 ? "ACCEPTED" : "REJECTED", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}
