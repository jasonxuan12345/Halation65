#include "baker_test_recipes.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <numeric>
#include <vector>

#include "color_science.h"
#include "tetrahedral_ref.h"

namespace {
using namespace baker_tests;
using Triplet = std::array<double, 3>;
constexpr double kPi = 3.14159265358979323846;

double DeltaE00(const Triplet& a, const Triplet& b) {
    const auto square = [](double x) { return x * x; };
    const auto chroma_weight = [](double c) {
        const double ratio = std::pow(c / 25.0, 7.0);
        return std::sqrt(ratio / (1.0 + ratio));
    };
    const auto hue = [](double x, double y) {
        const double h = std::atan2(y, x);
        return h < 0.0 ? h + 2.0 * kPi : h;
    };
    const double mean_c = (std::hypot(a[1], a[2]) + std::hypot(b[1], b[2])) / 2.0;
    const double scale = 1.0 + 0.5 * (1.0 - chroma_weight(mean_c));
    const double ca = std::hypot(a[1] * scale, a[2]);
    const double cb = std::hypot(b[1] * scale, b[2]);
    const double ha = ca == 0.0 ? 0.0 : hue(a[1] * scale, a[2]);
    const double hb = cb == 0.0 ? 0.0 : hue(b[1] * scale, b[2]);
    const bool achromatic = ca * cb == 0.0;
    double dh = hb - ha;
    double mean_h = (ha + hb) / 2.0;
    if (achromatic) {
        dh = 0.0;
        mean_h = ha + hb;
    } else if (std::abs(dh) > kPi + 1e-14) {
        dh += dh < 0.0 ? 2.0 * kPi : -2.0 * kPi;
        mean_h += mean_h < kPi ? kPi : -kPi;
    }
    const double lc = (a[0] + b[0]) / 2.0 - 50.0;
    const double cc = (ca + cb) / 2.0;
    const double t = 1.0 - 0.17 * std::cos(mean_h - kPi / 6.0) + 0.24 * std::cos(2.0 * mean_h)
        + 0.32 * std::cos(3.0 * mean_h + kPi / 30.0) - 0.20 * std::cos(4.0 * mean_h - 63.0 * kPi / 180.0);
    const double dl = (b[0] - a[0]) / (1.0 + 0.015 * square(lc) / std::sqrt(20.0 + square(lc)));
    const double dc = (cb - ca) / (1.0 + 0.045 * cc);
    const double d_h = 2.0 * std::sqrt(ca * cb) * std::sin(dh / 2.0) / (1.0 + 0.015 * cc * t);
    const double rotation = -2.0 * chroma_weight(cc) * std::sin(kPi / 3.0 *
        std::exp(-square((mean_h * 180.0 / kPi - 275.0) / 25.0)));
    return std::sqrt(square(dl) + square(dc) + square(d_h) + rotation * dc * d_h);
}

bool VerifyDeltaE00() {
    // Sharma, Wu and Dalal (2005), Table 1 supplemental data, DOI: 10.1002/col.20070.
    std::ifstream input(SHARMA_TEST_DATA);
    Triplet a{}, b{};
    double expected = 0.0;
    int rows = 0;
    while (input >> a[0] >> a[1] >> a[2] >> b[0] >> b[1] >> b[2] >> expected) {
        ++rows;
        if (std::abs(DeltaE00(a, b) - expected) >= 1e-4 ||
            std::abs(DeltaE00(b, a) - expected) >= 1e-4) {
            std::printf("CIEDE2000 row %d: %.7f versus %.4f\n", rows, DeltaE00(a, b), expected);
            return false;
        }
    }
    return rows == 34 && input.eof();
}

bool VerifyCameraLogApproximation() {
    constexpr KnownLogCurveId curves[] = {
        KnownLogCurveId::kPanasonicVLog, KnownLogCurveId::kSonySLog3, KnownLogCurveId::kSonySLog2,
        KnownLogCurveId::kFujiFLog2, KnownLogCurveId::kFujiFLog, KnownLogCurveId::kArriLogC4,
        KnownLogCurveId::kArriLogC3, KnownLogCurveId::kAppleLog, KnownLogCurveId::kDjiDLog,
        KnownLogCurveId::kNikonNLog,
    };
    float worst = 0.0f;
    for (const auto curve : curves) {
        for (int i = -8192; i <= 16384; ++i) {
            const float x = i < 8192 ? static_cast<float>(i) / 8192.0f
                                     : std::exp2(static_cast<float>(i - 8192) / 1024.0f);
            const float error = std::abs(EncodeKnownLogCurveForBake(x, curve) - EncodeKnownLogCurve(x, curve));
            worst = (std::max)(worst, error);
        }
    }
    std::printf("Camera Log approximation max code error %.9f\n", worst);
    return worst < 1e-6f;
}

bool CompareNodes(const char* label, const BakedLut33& baked, const DualLutRecipeParams& params) {
    constexpr uint32_t n = BakedLut33::kDim;
    float worst = 0.0f;
    uint32_t outside = 0;
    for (uint32_t node = 0; node < BakedLut33::kTotalNodes; ++node) {
        const Vec3f p(static_cast<float>(node % n), static_cast<float>((node / n) % n),
                      static_cast<float>(node / (n * n)));
        const auto ref = EvaluateFullColorPipelinePoint(p * (1.0f / (n - 1)), params);
        const float channels[] = {ref.r, ref.g, ref.b};
        for (size_t c = 0; c < 3; ++c) {
            const uint16_t half = Float32ToFloat16(channels[c]);
            const uint16_t baked_half = baked.rgba16f[4 * node + c];
            const float value = Float16ToFloat32(baked_half);
            const float error = std::abs(value - channels[c]);
            worst = (std::max)(worst, error);
            // A small absolute floor accounts for FP32 arithmetic near zero.
            if (!std::isfinite(value) || (std::abs(static_cast<int>(baked_half) - half) > 1 && error > 4e-6f)) {
                if (outside == 0) std::printf("%s first mismatch at node %u channel %zu: %.9f vs %.9f\n",
                    label, node, c, value, channels[c]);
                ++outside;
            }
        }
        if (baked.rgba16f[4 * node + 3] != 0x3c00) return false;
    }
    std::printf("%-24s max code error %.8f, outside one FP16 step %u\n", label, worst, outside);
    return outside == 0;
}

// Independent FP64 oracle for the neutral HLG and Apple Log LUT-free recipes.
// With density and output desaturation disabled, the in-gamut linear RGB passes through OKLab unchanged.
Triplet ReferenceSdr(const Triplet& input, bool apple_log = false) {
    const auto decode = [](double v) {
        return v <= 0.5 ? v * v / 3.0 : (std::exp((v - 0.55991073) / 0.17883277) + 0.28466892) / 12.0;
    };
    const double k = 1.0 / decode(0.75);
    const auto scene_linear = [&](double code) {
        if (!apple_log) return decode(code) * k;
        return code < 0.208555316 ?
            std::sqrt(code / 47.28711236) - 0.05641088 :
            std::exp2((code - 0.69336945) / 0.08550479) - 0.00964052;
    };
    const double r = scene_linear(input[0]), g = scene_linear(input[1]), b = scene_linear(input[2]);
    Triplet rgb{1.6604910021 * r - 0.5876411388 * g - 0.0728498633 * b,
                -0.1245504745 * r + 1.1328998971 * g - 0.0083494226 * b,
                -0.0181507634 * r - 0.1005788980 * g + 1.1187296614 * b};
    const auto luminance = [](const Triplet& c) {
        return 0.2126390059 * c[0] + 0.7151686788 * c[1] + 0.0721923154 * c[2];
    };
    const double low = *std::min_element(rgb.begin(), rgb.end());
    if (low < 0.0) {
        const double y = luminance(rgb);
        if (y <= 0.0) return {};
        for (double& c : rgb) c = (std::max)(0.0, y + y / (y - low) * (c - y));
    }
    const double peak = *std::max_element(rgb.begin(), rgb.end());
    if (peak > 0.75) {
        const double t = 1.0 - 0.25 / (peak - 0.5);
        for (double& c : rgb) c *= (0.75 + 0.25 * t) / peak;
        const double y = luminance(rgb);
        for (double& c : rgb) c += 0.16 * t * t * (y - c);
    }
    for (double& c : rgb) c = c < 0.018 ? 4.5 * c : 1.099 * std::pow(c, 0.45) - 0.099;
    return rgb;
}

Triplet SdrToLab(Triplet rgb) {
    for (double& c : rgb) c = std::pow(c, 2.4);
    const double r = rgb[0], g = rgb[1], b = rgb[2];
    const double x = (0.4123907993 * r + 0.3575843394 * g + 0.1804807884 * b) / 0.9504559271;
    const double y = 0.2126390059 * r + 0.7151686788 * g + 0.0721923154 * b;
    const double z = (0.0193308187 * r + 0.1191947798 * g + 0.9505321522 * b) / 1.0890577508;
    const auto f = [](double v) { return v > 216.0 / 24389.0 ? std::cbrt(v) : (24389.0 / 27.0 * v + 16.0) / 116.0; };
    return {116.0 * f(y) - 16.0, 500.0 * (f(x) - f(y)), 200.0 * (f(y) - f(z))};
}

Triplet InterpolateReferenceGrid(const Triplet& input, bool apple_log = false) {
    constexpr double intervals = 32.0;
    Triplet corner{}, fraction{};
    std::array<size_t, 3> order{0, 1, 2};
    for (size_t i = 0; i < 3; ++i) {
        const double cell = input[i] * intervals;
        const double index = (std::min)(std::floor(cell), intervals - 1.0);
        corner[i] = index / intervals;
        fraction[i] = cell - index;
    }
    std::sort(order.begin(), order.end(), [&](size_t i, size_t j) { return fraction[i] > fraction[j]; });
    Triplet result = ReferenceSdr(corner, apple_log);
    Triplet previous = result;
    for (const size_t axis : order) {
        corner[axis] += 1.0 / intervals;
        const Triplet next = ReferenceSdr(corner, apple_log);
        for (size_t c = 0; c < 3; ++c) result[c] += fraction[axis] * (next[c] - previous[c]);
        previous = next;
    }
    return result;
}

Triplet ChartInput(const Triplet& srgb, double exposure = 1.0) {
    Triplet lin = srgb;
    for (double& v : lin) {
        v /= 255.0;
        v = v <= 0.04045 ? v / 12.92 : std::pow((v + 0.055) / 1.055, 2.4);
    }
    Triplet wide{0.6274039 * lin[0] + 0.3292830 * lin[1] + 0.0433131 * lin[2],
                 0.0690973 * lin[0] + 0.9195404 * lin[1] + 0.0113623 * lin[2],
                 0.0163914 * lin[0] + 0.0880133 * lin[1] + 0.8955953 * lin[2]};
    const double diffuse_white = (std::exp((0.75 - 0.55991073) / 0.17883277) + 0.28466892) / 12.0;
    for (double& c : wide) {
        c *= exposure * diffuse_white;
        c = c <= 1.0 / 12.0 ? std::sqrt(3.0 * c) : 0.17883277 * std::log(12.0 * c - 0.28466892) + 0.55991073;
    }
    return wide;
}

bool VerifyInterpolation() {
    // X-Rite ColorChecker average measurements, sRGB/D65 (ColorData-1p_EN.pdf).
    const Triplet chart[] = {{115,82,68}, {194,150,130}, {98,122,157}, {87,108,67}, {133,128,177}, {103,189,170},
        {214,126,44}, {80,91,166}, {193,90,99}, {94,60,108}, {157,188,64}, {224,163,46},
        {56,61,150}, {70,148,73}, {175,54,60}, {231,199,31}, {187,86,149}, {8,133,161},
        {243,243,242}, {200,200,200}, {160,160,160}, {122,122,121}, {85,85,85}, {52,52,52}};
    DualLutRecipeParams params;
    params.highlight_desat_eta = 0.0f;
    params.hk_density_strength = 0.0f;
    static BakedLut33 baked;
    if (LutBaker33::Bake(params, baked) != BakeStatus::kOk) return false;
    std::vector<double> errors;
    std::vector<double> fold_errors;
    double ideal_max = 0.0;
    double max_error = 0.0;
    Triplet worst_input{};
    const auto measure = [&](const Triplet& p, bool apple_log = false) {
        const auto sampled = SampleBakedLut33Tetrahedral(baked,
            Vec3f(static_cast<float>(p[0]), static_cast<float>(p[1]), static_cast<float>(p[2])));
        const auto reference = SdrToLab(ReferenceSdr(p, apple_log));
        const auto ideal_lab = SdrToLab(InterpolateReferenceGrid(p, apple_log));
        const auto sampled_lab = SdrToLab({sampled.r, sampled.g, sampled.b});
        const double error = DeltaE00(reference, sampled_lab);
        const double fold_error = DeltaE00(ideal_lab, sampled_lab);
        errors.push_back(error);
        fold_errors.push_back(fold_error);
        ideal_max = (std::max)(ideal_max, DeltaE00(reference, ideal_lab));
        if (error > max_error) {
            max_error = error;
            worst_input = p;
        }
    };
    const auto report = [&](const char* label, bool allow_grid_limit = false) {
        std::sort(errors.begin(), errors.end());
        std::sort(fold_errors.begin(), fold_errors.end());
        const double mean = std::accumulate(errors.begin(), errors.end(), 0.0) / static_cast<double>(errors.size());
        const double p95 = errors[(95 * errors.size() + 99) / 100 - 1];
        const double max = errors.back();
        const double fold_max = fold_errors.back();
        std::printf("%-24s Delta E00 mean %.5f, P95 %.5f, max %.5f at (%.5f, %.5f, %.5f), FP64 grid max %.5f, fold max %.5f\n",
            label, mean, p95, max, worst_input[0], worst_input[1], worst_input[2], ideal_max, fold_max);
        const bool e2e_ok = allow_grid_limit ? (max <= ideal_max + 0.05) : (max < 1.0);
        const bool pass = mean < 0.5 && fold_max < 0.05 && e2e_ok;
        errors.clear();
        fold_errors.clear();
        ideal_max = 0.0;
        max_error = 0.0;
        return pass;
    };
    for (const auto& patch : chart) measure(ChartInput(patch));
    bool ok = report("ColorChecker 24");
    for (int i = 1; i <= 256; ++i) {
        measure(ChartInput(chart[0], i / 128.0));
        measure(ChartInput(chart[1], i / 128.0));
    }
    ok = report("Synthetic skin patches") && ok;
    for (int i = 0; i <= 4096; ++i) {
        const double t = i / 4096.0;
        measure({t, t, t});
    }
    ok = report("Grayscale ramp") && ok;
    const Triplet in_gamut_primary_a{255.0, 200.0, 160.0};
    const Triplet in_gamut_primary_b{196.0, 232.0, 255.0};
    for (int i = 0; i <= 4096; ++i) {
        const double e = i / 2048.0;
        measure(ChartInput(in_gamut_primary_a, e));
        measure(ChartInput(in_gamut_primary_b, e));
    }
    ok = report("In-gamut HLG ramps") && ok;
    for (int i = 0; i <= 4096; ++i) {
        const double t = i / 4096.0;
        measure({t, 0.78 * t, 0.63 * t});
        measure({0.77 * t, 0.91 * t, t});
    }
    ok = report("Full-range HLG ramps", true) && ok;

    params.idt_mode = IdtBaseplateMode::kMaster10BitAppleLog;
    if (LutBaker33::Bake(params, baked) != BakeStatus::kOk) return false;
    for (int i = 0; i <= 256; ++i) {
        const double t = 0.125 + i / 4096.0;
        measure({t, t, t}, true);
    }
    return report("Apple Log near black", true) && ok;
}

bool VerifySeams(BakedLut33& baked) {
    const auto check_node = [&](const char* name, const DualLutRecipeParams& p,
                                uint32_t r, uint32_t g, uint32_t b) {
        if (LutBaker33::Bake(p, baked) != BakeStatus::kOk) return false;
        const Vec3f input(static_cast<float>(r), static_cast<float>(g), static_cast<float>(b));
        const Vec3f ref = EvaluateFullColorPipelinePoint(input * (1.f / 32.f), p);
        const auto offset = 4 * (r + 33 * (g + 33 * b));
        const int dr = std::abs(int(baked.rgba16f[offset]) - int(Float32ToFloat16(ref.r)));
        const int dg = std::abs(int(baked.rgba16f[offset + 1]) - int(Float32ToFloat16(ref.g)));
        const int db = std::abs(int(baked.rgba16f[offset + 2]) - int(Float32ToFloat16(ref.b)));
        std::printf("%-26s node %u ref R %.9f, ULP %d/%d/%d\n", name, offset / 4, ref.r, dr, dg, db);
        return (std::max)({dr, dg, db}) <= 1;
    };
    auto base = MakeLut(false, 2);
    for (size_t i = 0; i < base.grid.size(); ++i)
        base.grid[i] = Vec3f((i & 1) ? .91491115f : 0.f, .02f, .35f);
    base.UpdateBakeSampling();
    DualLutRecipeParams p;
    p.base_lut = &base;
    p.hk_density_strength = .5f;
    bool ok = check_node("creative Base join", p, 4, 4, 4);

    // 双 LUT 级联跨缝回归：非陡峭创意 Base 在节点 4492 跨 0.081，叠温和抬黑 Look（输出远离 0.081）
    auto lifted_look = MakeLut(false, 2);
    for (size_t i = 0; i < lifted_look.grid.size(); ++i)
        lifted_look.grid[i] = Vec3f((i & 1) ? 0.765f : 0.065f, 0.20f, 0.35f);
    lifted_look.UpdateBakeSampling();
    p.look_lut = &lifted_look;
    ok = check_node("Base+Look cascade join", p, 4, 4, 4) && ok;
    p.look_lut = nullptr;

    // Three 0.02 axis slopes add when all inputs move across this narrow domain.
    for (size_t i = 0; i < base.grid.size(); ++i) {
        const int ones = int(i & 1) + int((i >> 1) & 1) + int((i >> 2) & 1);
        base.grid[i] = Vec3f(.05101f + .02f * ones, .02f, .35f);
    }
    const Vec3f grey(.125f, .125f, .125f);
    const Vec3f lin = ApplyIdtPathA_10BitHlg(grey, p.calib, IdtTargetGamut::kLinearRec709);
    const Vec3f center(Rec709Oetf(lin.r), Rec709Oetf(lin.g), Rec709Oetf(lin.b));
    const Vec3f half_span(.001f, .001f, .001f);
    base.domain_min = center - half_span;
    base.domain_max = center + half_span;
    base.UpdateDomainInvSpan();
    // 故意保留一处仅调用 UpdateDomainInvSpan()（未手动调用 UpdateBakeSampling()），验证缓存失效自动回退
    const Vec3f step(1e-6f, 1e-6f, 1e-6f);
    const float lower = SampleLutTetrahedral(base, center - step).r;
    const float upper = SampleLutTetrahedral(base, center).r;
    const BakeLutSampling bounds = PrepareBakeLutSampling(base);
    std::printf("three-axis lookup %.9f -> %.9f, radius %.9f\n", lower, upper, bounds.code_radius.r);
    ok = lower < .081f && upper > .081f && bounds.exact_coordinates &&
        bounds.code_radius.r >= 0.000089f && ok;
    ok = check_node("three-axis Base", p, 4, 4, 4) && ok;
    p.look_lut = &base;
    p.base_lut = nullptr;
    ok = check_node("three-axis Look", p, 4, 4, 4) && ok;
    p.look_lut = nullptr;
    p.base_lut = &base;

    std::fill(base.grid.begin(), base.grid.end(), Vec3f(.08112f, .084f, .15f));
    base.UpdateBakeSampling();
    const auto flat = PrepareBakeLutSampling(base);
    ok = flat.constant && !flat.exact_coordinates && flat.code_radius.r == 0.f &&
        flat.code_radius.g == 0.f && flat.code_radius.b == 0.f && ok;
    ok = check_node("constant .08112", p, 4, 4, 4) && ok;
    std::fill(base.grid.begin(), base.grid.end(), Vec3f(.1785919070f, .9859152436f, .8747856021f));
    base.UpdateBakeSampling();
    p.hk_density_strength = 1.5319396257f;
    ok = check_node("constant near black", p, 4, 4, 4) && ok;

    base = MakeLut(true, 2);
    for (size_t i = 0; i < base.grid.size(); ++i)
        base.grid[i] = Vec3f(float(i & 1), float((i >> 1) & 1), float((i >> 2) & 1));
    base.detected_curve_id = KnownLogCurveId::kSonySLog2;
    base.UpdateBakeSampling();
    p = DualLutRecipeParams{};
    p.base_lut = &base;
    p.wb_ab_offset = -.195194066f;
    ok = check_node("S-Log2 zero crossing", p, 0, 10, 15) && ok;

    // At this WB setting, rounding a merged matrix used to move the green
    // component across -0.0075. A narrow green domain makes the error visible.
    base.detected_curve_id = KnownLogCurveId::kNikonNLog;
    base.detected_input_gamut = CameraGamutId::kBt2020;
    base.domain_max.g = .001f;
    base.UpdateDomainInvSpan();
    for (size_t i = 0; i < base.grid.size(); ++i)
        base.grid[i] = Vec3f((i & 2) ? .5f : .05f, .2f, .35f);
    base.UpdateBakeSampling();
    p.wb_ab_offset = .862710654736f;
    const auto working = ApplyIdtPathA_10BitHlg({.5f, 0.f, 0.f}, p.calib, IdtTargetGamut::kLinearVGamut);
    const auto wb = PrecomputeCat16WbMatrix(p.wb_ab_offset, 0.f, ColorSpaceId::kLinearVGamut);
    const auto camera = GetWorkingToCameraGamutMatrix(ColorSpaceId::kLinearVGamut, base.detected_input_gamut);
    ok = std::abs(camera.Apply(wb.Apply(working)).g + .0075f) < 1e-8f && ok;
    ok = check_node("N-Log cube-root toe", p, 16, 0, 0) && ok;
    return ok;
}

bool VerifyAppleLogAndDisplayEncoding(BakedLut33& baked) {
    constexpr float toe = 0.208555316f;
    const bool anchors = std::abs(AppleLogToLinear(0.0f) + 0.05641088f) < 1e-7f &&
        AppleLogToLinear(0.150475f) < 0.0f && AppleLogToLinear(0.150478f) > 0.0f &&
        std::abs(AppleLogToLinear(toe - 1e-6f) - 0.01f) < 5e-7f &&
        std::abs(AppleLogToLinear(toe + 1e-6f) - 0.01f) < 5e-7f &&
        std::abs(AppleLogToLinear(0.488272459f) - 0.18f) < 1e-6f &&
        std::abs(AppleLogToLinear(1.0f) - 12.0f) < 3e-5f;
    std::printf("Apple Log inverse anchors: %s\n", anchors ? "pass" : "fail");
    bool ok = anchors;

    auto identity = MakeLut(false, 2);
    identity.grid = {{0,0,0}, {1,0,0}, {0,1,0}, {1,1,0},
                     {0,0,1}, {1,0,1}, {0,1,1}, {1,1,1}};
    identity.UpdateBakeSampling();
    auto apple_base = identity;
    apple_base.detected_role = LutRoleType::kTechnicalBaseLog;
    apple_base.detected_curve_id = KnownLogCurveId::kAppleLog;
    apple_base.detected_input_gamut = CameraGamutId::kBt2020;

    DualLutRecipeParams p;
    p.idt_mode = IdtBaseplateMode::kMaster10BitAppleLog;
    p.hk_density_strength = 0.0f;
    p.highlight_desat_eta = 0.0f;
    p.base_lut = &apple_base;
    p.calib.gamma_calib = 1.15f;
    p.calib.kappa_override = 9.0f;
    for (float code : {0.0f, 0.03125f, 0.125f, 0.15047645f, toe, 0.488272459f, 1.0f}) {
        const auto value = EvaluateFullColorPipelinePoint({code, code, code}, p);
        ok = std::abs(value.r - code) < 2e-6f &&
            std::abs(value.g - code) < 2e-6f && std::abs(value.b - code) < 2e-6f && ok;
    }
    if (LutBaker33::Bake(p, baked) != BakeStatus::kOk) return false;
    ok = CompareNodes("Apple Log + Apple Base", baked, p) && ok;

    p.base_lut = nullptr;
    const Vec3f input{0.40f, 0.48f, 0.42f};
    const Vec3f plain = EvaluateFullColorPipelinePoint(input, p);
    p.base_lut = &identity;
    p.look_lut = &identity;
    for (float opacity : {0.0f, 0.7f, 1.0f}) {
        p.base_opacity = opacity;
        p.look_opacity = opacity;
        const Vec3f with_luts = EvaluateFullColorPipelinePoint(input, p);
        ok = std::abs(with_luts.r - plain.r) < 2e-6f &&
            std::abs(with_luts.g - plain.g) < 2e-6f &&
            std::abs(with_luts.b - plain.b) < 2e-6f && ok;
    }
    if (LutBaker33::Bake(p, baked) != BakeStatus::kOk) return false;
    ok = CompareNodes("Apple Log identity SDR", baked, p) && ok;

    p.odt_mode = OdtOutputMode::kSdrSrgbFilmic;
    const Vec3f srgb = EvaluateFullColorPipelinePoint(input, p);
    const auto decode_srgb = [](double code) {
        return code <= 0.04045 ? code / 12.92 : std::pow((code + 0.055) / 1.055, 2.4);
    };
    ok = std::abs(decode_srgb(srgb.r) - std::pow(plain.r, 2.4)) < 2e-6 &&
        std::abs(decode_srgb(srgb.g) - std::pow(plain.g, 2.4)) < 2e-6 &&
        std::abs(decode_srgb(srgb.b) - std::pow(plain.b, 2.4)) < 2e-6 && ok;
    if (LutBaker33::Bake(p, baked) != BakeStatus::kOk) return false;
    ok = CompareNodes("Apple Log identity sRGB", baked, p) && ok;

    p.look_lut = nullptr;
    auto constant = identity;
    p.base_lut = &constant;
    for (float linear : {0.00313f, 0.0031308f, 0.003132f}) {
        const float code = std::pow(linear, 1.0f / 2.4f);
        std::fill(constant.grid.begin(), constant.grid.end(), Vec3f(code, code, code));
        constant.UpdateBakeSampling();
        const Vec3f actual = EvaluateFullColorPipelinePoint(input, p);
        const double expected = linear <= 0.0031308f ? 12.92 * linear
            : 1.055 * std::pow(linear, 1.0 / 2.4) - 0.055;
        ok = std::abs(actual.r - expected) < 1e-6 && ok;
        if (LutBaker33::Bake(p, baked) != BakeStatus::kOk) return false;
        ok = CompareNodes("sRGB transfer join", baked, p) && ok;
    }
    std::printf("SDR display encoding and identity: %s\n", ok ? "pass" : "fail");
    return ok;
}

bool VerifyContracts(DualLutRecipeParams params, BakedLut33& main, BakedLut33& assist) {
    if (LutBaker33::Bake(params, main, &assist) != BakeStatus::kErrUnsupportedAssistLut) return false;
    params.odt_mode = OdtOutputMode::kHdrRec2020Hlg;
    if (LutBaker33::Bake(params, main) != BakeStatus::kErrUnsupportedCombination) return false;
    params.odt_mode = OdtOutputMode::kPureVLog10Bit;
    if (LutBaker33::Bake(params, main, &main) != BakeStatus::kErrUnsupportedAssistLut) return false;
    ParsedCubeLut malformed;
    params.look_lut = &malformed;
    if (LutBaker33::Bake(params, main) != BakeStatus::kErrInvalidLut) return false;
    malformed.dimension = 2;
    malformed.grid.resize(9);
    return LutBaker33::Bake(params, main) == BakeStatus::kErrInvalidLut;
}
} // namespace

int main(int argc, char** argv) {
    static BakedLut33 main_lut;
    if (argc == 2 && std::strcmp(argv[1], "--seams") == 0) return VerifySeams(main_lut) ? 0 : 1;
    if (!VerifyDeltaE00() || !VerifyCameraLogApproximation()) return 1;
    static BakedLut33 assist_lut;
    const auto base = MakeLut(true);
    const auto look = MakeLut(false);
    const auto scenarios = Scenarios(base, look);
    if (!VerifyContracts(scenarios[2].params, main_lut, assist_lut)) return 1;
    const bool display_contract = VerifyAppleLogAndDisplayEncoding(main_lut);
    bool ok = VerifySeams(main_lut) && display_contract;
    for (const Scenario& s : scenarios) {
        if (LutBaker33::Bake(s.params, main_lut, s.assist ? &assist_lut : nullptr) != BakeStatus::kOk) return 1;
        ok = CompareNodes(s.name, main_lut, s.params) && ok;
        if (s.assist) {
            auto sdr = s.params;
            sdr.odt_mode = OdtOutputMode::kSdrRec709Filmic;
            ok = CompareNodes("SDR assist", assist_lut, sdr) && ok;
        }
    }
    auto seam_base = MakeLut(true, 2);
    for (auto& node : seam_base.grid) node = Vec3f(0.08112f, 0.084f, 0.15f);
    seam_base.UpdateBakeSampling();
    auto seam = scenarios[2].params;
    seam.base_lut = &seam_base;
    if (LutBaker33::Bake(seam, main_lut) != BakeStatus::kOk) return 1;
    ok = CompareNodes("Rec.709 join", main_lut, seam) && ok;
    return VerifyInterpolation() && ok ? 0 : 1;
}
