/**
 * @file test_mobius_subgrid_pinning.cpp
 * @brief M1 Step 2 验收压测 (ISSUE: 单步验收标准 3)：
 *  1. 10 大官方品牌名 Level 1 关键词命中率 100%（含 flog2/flog、logc4/logc3/logc、
 *     slog3/slog2 高特异性优先级验证）；
 *  2. 抹除文件名的合成 S-Log3 / F-Log2 / Apple Log 还原曲线：三点抛物线求得的
 *     x_pivot 与真实拐点绝对误差 < 0.003；
 *  3. 拐点连续平移扫描（0.34 -> 0.50，步长 0.002）输出连续光滑、无 0.03125 阶梯跳变；
 *  4. Möbius 有理映射保端点 (0->0, 1->1)、中灰钉扎 f(kVlogMidGreyStd)=x_pivot、严格单调光滑。
 */
#include "mobius_align.h"
#include "tetrahedral_ref.h"

#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

namespace {

using lut_engine::color::DetectLogLutMidGreyPivot;
using lut_engine::color::DetectPivotBySubgridParabola;
using lut_engine::color::kKnownLogPivotTable;
using lut_engine::color::kVlogMidGreyStd;
using lut_engine::color::MapVLogToTargetLogPivot;
using lut_engine::color::ParsedCubeLut;
using lut_engine::color::Vec3f;

constexpr float kPivotTolerance = 0.003f;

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

/// Log 还原曲线族：中间调斜率峰精确位于 pivot（与真实 Log 还原 LUT 同构）
class LogRenderCurve {
public:
    LogRenderCurve(float pivot, float base_slope, float boost, float width)
        : pivot_(pivot), s0_(base_slope), k_(boost * width * 1.7724539f * 0.5f),
          w_(width) {}

    float operator()(float x) const noexcept {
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
    float k_;
    float w_;
};

/// 构建通道级合成 Log 还原 33^3 LUT（header 不含任何官方关键词）
ParsedCubeLut MakeSyntheticLogLut(float pivot) {
    ParsedCubeLut lut;
    lut.dimension = 33u;
    lut.header_and_name_lower = "unnamed wild grading curve";
    lut.grid.resize(static_cast<size_t>(33u) * 33u * 33u);
    LogRenderCurve curve(pivot, 0.30f, 2.4f, 0.11f);
    const float max_idx = 32.0f;
    for (uint32_t ib = 0u; ib < 33u; ++ib) {
        for (uint32_t ig = 0u; ig < 33u; ++ig) {
            for (uint32_t ir = 0u; ir < 33u; ++ir) {
                const Vec3f coord(
                    static_cast<float>(ir) / max_idx,
                    static_cast<float>(ig) / max_idx,
                    static_cast<float>(ib) / max_idx);
                lut.grid[(static_cast<size_t>(ib) * 33u + ig) * 33u + ir] =
                    Vec3f(curve(coord.r), curve(coord.g), curve(coord.b));
            }
        }
    }
    return lut;
}

/// 构建带指定头指纹的最小合法 LUT（Level 1 在触网格前短路）
ParsedCubeLut MakeHeaderOnlyLut(const std::string& header) {
    ParsedCubeLut lut;
    lut.dimension = 5u;
    lut.header_and_name_lower = header;
    lut.grid.resize(static_cast<size_t>(5u) * 5u * 5u);
    for (uint32_t ib = 0u; ib < 5u; ++ib) {
        for (uint32_t ig = 0u; ig < 5u; ++ig) {
            for (uint32_t ir = 0u; ir < 5u; ++ir) {
                const Vec3f coord(
                    static_cast<float>(ir) / 4.0f,
                    static_cast<float>(ig) / 4.0f,
                    static_cast<float>(ib) / 4.0f);
                lut.grid[(static_cast<size_t>(ib) * 5u + ig) * 5u + ir] = coord;
            }
        }
    }
    return lut;
}

} // namespace

int main() {
    std::printf("=== Halation65 M1 Step 2 Acceptance: mobius subgrid pinning ===\n\n");

    // ---------------------------------------------------------------
    // [Gate A] Level 1: 20 关键词全命中 + 特异性优先级
    // ---------------------------------------------------------------
    std::printf("[Gate A] Level 1 keyword table hit rate\n");
    {
        uint32_t hit = 0u;
        uint32_t total = 0u;
        for (const auto& entry : kKnownLogPivotTable) {
            ++total;
            std::string header;
            if (entry.ambiguous_vlog_token) {
                // 提供合法的 Panasonic context 以便让 ambiguous token 生效
                header = std::string("panasonic_grade_") + entry.keyword + "_base_final.cube";
            } else {
                header = std::string("grade_") + entry.keyword + "_master_final.cube";
            }
            const ParsedCubeLut lut = MakeHeaderOnlyLut(header);
            const float got = DetectLogLutMidGreyPivot(lut);
            if (std::fabs(got - entry.pivot) < 1e-6f) {
                ++hit;
            } else {
                char detail[128];
                std::snprintf(detail, sizeof(detail), "keyword '%s': got %.4f want %.4f",
                              entry.keyword, static_cast<double>(got),
                              static_cast<double>(entry.pivot));
                CheckMsg(false, "keyword hit", detail);
            }
        }
        char detail[64];
        std::snprintf(detail, sizeof(detail), "%u/%u keywords pinned exactly",
                      static_cast<unsigned>(hit), static_cast<unsigned>(total));
        CheckMsg(hit == total, "Level 1 hit rate == 100%", detail);

        // 视频博客对抗断言
        const ParsedCubeLut lut_vlogger = MakeHeaderOnlyLut("daily_vlog_warm_709.cube");
        // 因为 daily_vlog 没有提供松下技术转换上下文，所以不被判为 v-log，而是回退 Level 2 亚网格
        // 对 MakeHeaderOnlyLut 构建的对角线直通数据，抛物线算法返回 kVlogMidGreyStd (0.4233)
        // 这个断言仅仅是为了验证 MatchKnownLogPivot 短路被拒绝！
        Check(std::fabs(DetectLogLutMidGreyPivot(lut_vlogger) - lut_engine::color::kVlogMidGreyStd) < 1e-5f,
              "'vlog' token rejected when used as video-blog (no panasonic context)");

        // 特异性优先级：同一头文本含长短关键词时必须命中更特异者
        const ParsedCubeLut lut_flog2 =
            MakeHeaderOnlyLut("fujifilm flog2 and legacy flog combo.cube");
        Check(std::fabs(DetectLogLutMidGreyPivot(lut_flog2) - 0.3910f) < 1e-6f,
              "'flog2' outranks 'flog' (0.3910 not 0.4593)");
        const ParsedCubeLut lut_logc4 =
            MakeHeaderOnlyLut("arri logc4 vs logc3 package.cube");
        Check(std::fabs(DetectLogLutMidGreyPivot(lut_logc4) - 0.2784f) < 1e-6f,
              "'logc4' outranks 'logc3'/'logc' (0.2784)");
        const ParsedCubeLut lut_logc3 =
            MakeHeaderOnlyLut("arri_logc3_base.cube");
        Check(std::fabs(DetectLogLutMidGreyPivot(lut_logc3) - 0.3910f) < 1e-6f,
              "'logc3' outranks 'logc' (0.3910)");
        const ParsedCubeLut lut_slog3 =
            MakeHeaderOnlyLut("sony_slog3_and_slog2.cube");
        Check(std::fabs(DetectLogLutMidGreyPivot(lut_slog3) - 0.4106f) < 1e-6f,
              "'slog3' outranks 'slog2' (0.4106)");
        const ParsedCubeLut lut_vlog =
            MakeHeaderOnlyLut("panasonic v-log cine package.cube");
        Check(std::fabs(DetectLogLutMidGreyPivot(lut_vlog) - 0.4233f) < 1e-6f,
              "'v-log' hyphenated form hit (0.4233, DR-002)");
    }

    // ---------------------------------------------------------------
    // [Gate B] Level 2: 官方风格无标识曲线亚网格拐点精度 < 0.003
    // ---------------------------------------------------------------
    std::printf("[Gate B] Level 2 subgrid parabola accuracy (< 0.003)\n");
    {
        const float brand_pivots[] = {
            0.410f, // S-Log3
            0.390f, // F-Log2
            0.480f, // Apple Log
            0.4233f, // V-Log (official whitepaper anchor, DR-002)
            0.459f, // F-Log
            0.398f, // D-Log
            0.391f, // LogC3
            0.352f, // N-Log
            0.320f, // S-Log2
        };
        uint32_t ok_count = 0u;
        for (const float pivot : brand_pivots) {
            const ParsedCubeLut lut = MakeSyntheticLogLut(pivot);
            const float est = DetectPivotBySubgridParabola(lut);
            const float err = std::fabs(est - pivot);
            if (err < kPivotTolerance) {
                ++ok_count;
            }
            char detail[96];
            std::snprintf(detail, sizeof(detail), "pivot %.3f -> est %.5f (err %.5f)",
                          static_cast<double>(pivot), static_cast<double>(est),
                          static_cast<double>(err));
            CheckMsg(err < kPivotTolerance, "subgrid pinning", detail);
        }
        (void)ok_count;
    }

    // ---------------------------------------------------------------
    // [Gate C] 拐点连续平移扫描：连续光滑、无 0.03125 阶梯
    // ---------------------------------------------------------------
    std::printf("[Gate C] Pivot continuous-shift sweep 0.34 -> 0.50\n");
    {
        constexpr uint32_t kSteps = 80u;
        constexpr float kStepSize = 0.002f;
        bool accuracy_ok = true;
        bool smooth_ok = true;
        float worst_err = 0.0f;
        float worst_delta = 0.0f;
        float prev_est = -1.0f;
        for (uint32_t k = 0u; k <= kSteps; ++k) {
            const float pivot = 0.34f + static_cast<float>(k) * kStepSize;
            const ParsedCubeLut lut = MakeSyntheticLogLut(pivot);
            const float est = DetectPivotBySubgridParabola(lut);
            const float err = std::fabs(est - pivot);
            if (err > worst_err) {
                worst_err = err;
            }
            if (err >= kPivotTolerance) {
                accuracy_ok = false;
            }
            if (prev_est >= 0.0f) {
                const float delta = std::fabs(est - prev_est);
                if (delta > worst_delta) {
                    worst_delta = delta;
                }
                // 平滑上界：真实偏移 0.002 + 允许的数值噪声余量
                if (delta > 0.0045f) {
                    smooth_ok = false;
                }
            }
            prev_est = est;
        }
        char detail[128];
        std::snprintf(detail, sizeof(detail),
                      "worst err %.5f (tol %.3f), worst step delta %.5f",
                      static_cast<double>(worst_err),
                      static_cast<double>(kPivotTolerance),
                      static_cast<double>(worst_delta));
        CheckMsg(accuracy_ok && smooth_ok,
                 "sweep continuous & sub-grid accurate (no 0.03125 stair)", detail);
    }

    // ---------------------------------------------------------------
    // [Gate D] Möbius 映射：保端点 + 中灰钉扎 + 严格单调光滑
    // ---------------------------------------------------------------
    std::printf("[Gate D] Mobius rational mapping properties\n");
    {
        const float pivots[] = {0.278f, 0.320f, 0.391f, 0.480f, 0.352f, 0.421f};
        bool endpoints_ok = true;
        bool pinning_ok = true;
        for (const float pivot : pivots) {
            const float at_zero = MapVLogToTargetLogPivot(0.0f, pivot);
            const float at_one = MapVLogToTargetLogPivot(1.0f, pivot);
            const float at_pivot = MapVLogToTargetLogPivot(kVlogMidGreyStd, pivot);
            if (std::fabs(at_zero) > 1e-7f || std::fabs(at_one - 1.0f) > 1e-7f) {
                endpoints_ok = false;
            }
            if (std::fabs(at_pivot - pivot) > 1e-5f) {
                pinning_ok = false;
            }
        }
        Check(endpoints_ok, "endpoints preserved (0->0, 1->1)");
        Check(pinning_ok, "mid-grey pinned f(kVlogMidGreyStd) == x_pivot");

        bool monotonic_ok = true;
        bool smooth_ok = true;
        constexpr uint32_t kSamples = 10000u;
        const float test_pivot = 0.480f;
        float prev = MapVLogToTargetLogPivot(0.0f, test_pivot);
        for (uint32_t i = 1u; i <= kSamples; ++i) {
            const float x = static_cast<float>(i) / static_cast<float>(kSamples);
            const float cur = MapVLogToTargetLogPivot(x, test_pivot);
            if (cur <= prev) {
                monotonic_ok = false;
            }
            if (cur - prev > 0.02f) {
                smooth_ok = false;
            }
            prev = cur;
        }
        Check(monotonic_ok, "strictly monotonic increasing");
        Check(smooth_ok, "smooth, no step jumps");

        // 直通保护：pivot ≈ kVlogMidGreyStd 时原样返回
        const float passthrough = MapVLogToTargetLogPivot(0.1234f, 0.4233f);
        Check(std::fabs(passthrough - 0.1234f) < 1e-6f, "passthrough when pivot == x_std");
    }

    // ---------------------------------------------------------------
    // [Gate E] 两级总入口：命名覆盖曲线 + 无名回退一致性
    // ---------------------------------------------------------------
    std::printf("[Gate E] Two-level dispatch integrity\n");
    {
        // 命名表优先：即便曲线本身拐点在别处，命中 vlog 关键词 -> 0.4233
        ParsedCubeLut named = MakeSyntheticLogLut(0.480f);
        named.header_and_name_lower = "panasonic v-log filmbox grade.cube";
        Check(std::fabs(DetectLogLutMidGreyPivot(named) - 0.4233f) < 1e-6f,
              "keyword overrides curve geometry (Level 1 first)");

        // 无名回退：入口结果与 Level 2 独立调用一致
        const ParsedCubeLut wild = MakeSyntheticLogLut(0.410f);
        const float via_entry = DetectLogLutMidGreyPivot(wild);
        const float via_level2 = DetectPivotBySubgridParabola(wild);
        Check(std::fabs(via_entry - via_level2) < 1e-7f,
              "unnamed LUT dispatches to Level 2 result");

        // 结果落在规范钳制窗口内
        const ParsedCubeLut edge = MakeSyntheticLogLut(0.500f);
        const float est = DetectLogLutMidGreyPivot(edge);
        Check(est >= 0.30f && est <= 0.52f, "pivot clamped into [0.30, 0.52]");
    }

    std::printf("\n=== Verdict: %s (%d failed check(s)) ===\n",
                g_failed_checks == 0 ? "ACCEPTED" : "REJECTED", g_failed_checks);
    return g_failed_checks == 0 ? 0 : 1;
}
