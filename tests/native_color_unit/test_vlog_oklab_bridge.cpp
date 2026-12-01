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
    // [Gate G10] 10 条相机 Log 曲线的独立曝光锚点
    // ---------------------------------------------------------------
    std::printf("[Gate G10] Official Log bridge vs 60 golden anchors\n");
    {
        constexpr float kExposures[] = {0.018f, 0.09f, 0.18f, 0.36f, 0.90f, 1.44f};
        constexpr struct {
            KnownLogCurveId id;
            double code[6];
        } kGoldenAnchors[] = {
            // 使用厂商公式离线计算全域归一化码值（LogC3 为 EI 800）。
            {KnownLogCurveId::kPanasonicVLog, {0.2183042, 0.3553514, 0.4233114, 0.4935600, 0.5881674, 0.6370867}},
            {KnownLogCurveId::kSonySLog3, {0.1979841, 0.3393020, 0.4105572, 0.4845461, 0.5844528, 0.6361717}},
            {KnownLogCurveId::kSonySLog2, {0.1396861, 0.2586423, 0.3395325, 0.4332376, 0.5689504, 0.6415094}},
            {KnownLogCurveId::kFujiFLog2, {0.1922692, 0.3234660, 0.3910072, 0.4615511, 0.5571324, 0.6066866}},
            {KnownLogCurveId::kFujiFLog, {0.2008232, 0.3679780, 0.4593185, 0.5564587, 0.6895033, 0.7588118}},
            {KnownLogCurveId::kArriLogC4, {0.1384047, 0.2256371, 0.2783958, 0.3365370, 0.4179594, 0.4608066}},
            {KnownLogCurveId::kArriLogC3, {0.1834889, 0.3217998, 0.3910068, 0.4627184, 0.5594319, 0.6094710}},
            {KnownLogCurveId::kAppleLog, {0.2507050, 0.4088844, 0.4882725, 0.5706012, 0.6816868, 0.7391740}},
            {KnownLogCurveId::kDjiDLog, {0.1883831, 0.3277001, 0.3987646, 0.4727942, 0.5729444, 0.6248323}},
            {KnownLogCurveId::kNikonNLog, {0.1870184, 0.2924417, 0.3636678, 0.4552809, 0.5896343, 0.6585498}},
        };

        bool g10_ok = true;
        double worst_ev_err = 0.0;
        // 所测曝光范围内，10 条曲线的局部码值斜率均大于 0.024 / EV。
        constexpr double kMinCodePerEv = 0.024;
        for (const auto& curve : kGoldenAnchors) {
            for (size_t i = 0u; i < sizeof(kExposures) / sizeof(kExposures[0]); ++i) {
                const float vlog = LinearToVLog(kExposures[i]);
                const float actual = BridgeVLogToTargetLog(vlog, curve.id, kVlogMidGreyStd);
                const double ev_err = std::fabs(actual - curve.code[i]) / kMinCodePerEv;
                if (ev_err > worst_ev_err) {
                    worst_ev_err = ev_err;
                }
                g10_ok = g10_ok && ev_err < 0.001;
            }
        }
        char detail[96];
        std::snprintf(detail, sizeof(detail), "worst EV error bound: %.2e (strict tol 0.001 EV)", worst_ev_err);
        CheckMsg(g10_ok, "All 10 camera Log curves match the six exposure anchors", detail);
    }

    // ---------------------------------------------------------------
    // [Gate G11] kKnownLogPivotTable 独立白皮书印刷数值核验 (解决 F13 / P2-1)
    // ---------------------------------------------------------------
    std::printf("[Gate G11] kKnownLogPivotTable independent manufacturer whitepaper validation\n");
    {
        // 独立厂商白皮书公开硬编码真值表（绝不调用生产代码计算函数）
        auto get_independent_whitepaper_truth = [](KnownLogCurveId id) noexcept -> float {
            switch (id) {
                case KnownLogCurveId::kPanasonicVLog: return 0.423311f;
                case KnownLogCurveId::kSonySLog3:     return 0.410557f;
                case KnownLogCurveId::kSonySLog2:     return 0.339533f;
                case KnownLogCurveId::kFujiFLog2:     return 0.391007f;
                case KnownLogCurveId::kFujiFLog:      return 0.459318f;
                case KnownLogCurveId::kArriLogC4:     return 0.278396f;
                case KnownLogCurveId::kArriLogC3:     return 0.391007f;
                case KnownLogCurveId::kAppleLog:      return 0.488272f;
                case KnownLogCurveId::kDjiDLog:       return 0.398765f;
                case KnownLogCurveId::kNikonNLog:     return 0.363668f;
                default: return -1.0f;
            }
        };

        bool g11_ok = true;
        float worst_pivot_diff = 0.0f;
        constexpr size_t kEntryCount = sizeof(kKnownLogPivotTable) / sizeof(kKnownLogPivotTable[0]);

        for (const auto& entry : kKnownLogPivotTable) {
            const float truth = get_independent_whitepaper_truth(entry.curve_id);
            const float diff = std::fabs(entry.pivot - truth);
            const float calc_diff = std::fabs(EncodeKnownLogCurve(0.18f, entry.curve_id) - truth);

            if (diff > worst_pivot_diff) worst_pivot_diff = diff;
            if (calc_diff > worst_pivot_diff) worst_pivot_diff = calc_diff;

            if (diff >= 1e-4f || calc_diff >= 1e-4f) {
                g11_ok = false;
                char err_buf[128];
                std::snprintf(err_buf, sizeof(err_buf), "kw '%s': pivot %.6f vs %.6f (table %.2e, encoder %.2e)",
                              entry.keyword, static_cast<double>(entry.pivot),
                              static_cast<double>(truth), static_cast<double>(diff), static_cast<double>(calc_diff));
                CheckMsg(false, "Independent whitepaper match", err_buf);
            }
        }
        char detail[96];
        std::snprintf(detail, sizeof(detail), "%zu entries verified, worst diff %.2e (strict tol 1e-4)",
                      kEntryCount, static_cast<double>(worst_pivot_diff));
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
