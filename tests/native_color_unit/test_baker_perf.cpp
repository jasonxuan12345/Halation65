#include "baker_test_recipes.h"
#include "color_science.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <cstdio>
#include <cstdlib>
#include <new>
#include <numeric>
#if defined(__AVX2__)
#include <immintrin.h>
#endif

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <malloc.h>
#elif defined(__APPLE__)
#include <pthread/qos.h>
#endif

#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#define BAKER_ASAN
#endif
#endif
#if defined(__SANITIZE_ADDRESS__) && !defined(BAKER_ASAN)
#define BAKER_ASAN
#endif

#if defined(_MSC_VER) && defined(_DEBUG) && !defined(BAKER_ASAN)
#define BAKER_DEBUG_CRT
#include <crtdbg.h>
#endif

namespace {
#if !defined(BAKER_ASAN)
thread_local bool count_allocations = false;
thread_local size_t allocations = 0;

void RecordAllocation() noexcept {
    if (count_allocations) ++allocations;
}

#if defined(BAKER_DEBUG_CRT)
int __cdecl CountCrtAllocations(int action, void*, size_t, int, long, const unsigned char*, int) {
    if (action == _HOOK_ALLOC || action == _HOOK_REALLOC) RecordAllocation();
    return TRUE;
}
#endif
#endif

bool ConfigureBenchmarkThread(const char* requested_cpu) {
#if defined(_WIN32)
    DWORD_PTR process_mask = 0;
    DWORD_PTR system_mask = 0;
    if (!GetProcessAffinityMask(GetCurrentProcess(), &process_mask, &system_mask) || !process_mask) {
        return false;
    }
    DWORD_PTR cpu = process_mask & (DWORD_PTR{0} - process_mask);
    if (requested_cpu) {
        char* end = nullptr;
        const unsigned long index = std::strtoul(requested_cpu, &end, 10);
        if (end == requested_cpu || *end != '\0' || index >= sizeof(cpu) * 8) return false;
        cpu = DWORD_PTR{1} << index;
        if (!(cpu & process_mask)) return false;
    }
    return SetThreadAffinityMask(GetCurrentThread(), cpu) != 0;
#elif defined(__APPLE__)
    // Measure at the QoS of a user-triggered LUT bake, outside the timed loop.
    return requested_cpu == nullptr && pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0) == 0;
#else
    return requested_cpu == nullptr;
#endif
}

#if defined(CHECK_BAKE_THROUGHPUT)
using namespace baker_tests;
constexpr size_t kNodes = BakedLut33::kTotalNodes;
using Points = std::array<Vec3f, kNodes>;

// Read every output byte outside the timed interval, including under LTCG.
template<class Buffer, class Run>
void MeasureOperator(const char* name, Buffer& output, Run run) {
    std::array<double, 1000> times{};
    const volatile unsigned char* bytes = reinterpret_cast<const volatile unsigned char*>(&output);
    unsigned long long checksum = 0;
    // An indirect batch call prevents LTCG from hoisting identical rounds.
    void (*volatile invoke)(Run&) = [](Run& batch) { batch(); };
    invoke(run);
    for (double& elapsed : times) {
        const auto start = std::chrono::steady_clock::now();
        invoke(run);
        const auto end = std::chrono::steady_clock::now();
        elapsed = std::chrono::duration<double, std::milli>(end - start).count();
        for (size_t i = 0; i < sizeof(Buffer); ++i) checksum += bytes[i];
    }
    const double mean = std::accumulate(times.begin(), times.end(), 0.0) / times.size();
    std::sort(times.begin(), times.end());
    std::printf("%-26s mean=%7.3f ms P50=%7.3f ms P99=%7.3f ms sum=%llu\n",
                name, mean, times[499], times[989], checksum);
    std::fflush(stdout);
}

template<class Op>
void MeasurePointOperator(const char* name, const Points& inputs, Points& outputs, Op op) {
    MeasureOperator(name, outputs, [&] {
        for (size_t i = 0; i < kNodes; ++i) outputs[i] = op(inputs[i]);
    });
}

#if defined(__AVX2__)
struct Planes {
    std::array<float, kNodes> r, g, b;
};

// Finite-input FP32 prototype for the inverse OKLab matrix and cubic.
// Conversion to planar layout and comparison with the scalar reference are untimed.
void MeasurePlanarInverse(const Points& lab, const Points& reference) {
    static Planes in{}, out{};
    for (size_t i = 0; i < kNodes; ++i) {
        in.r[i] = lab[i].r;
        in.g[i] = lab[i].g;
        in.b[i] = lab[i].b;
    }
    MeasureOperator("inverse OKLab FP32 AVX2", out, [&] {
        const auto scaled = [](__m256 x, float scale) { return _mm256_mul_ps(x, _mm256_set1_ps(scale)); };
        const auto cube = [](__m256 x) { return _mm256_mul_ps(x, _mm256_mul_ps(x, x)); };
        size_t i = 0;
        for (; i + 8 <= kNodes; i += 8) {
            const auto v = _mm256_loadu_ps(in.r.data() + i);
            const auto a = _mm256_loadu_ps(in.g.data() + i);
            const auto b = _mm256_loadu_ps(in.b.data() + i);
            const auto l = cube(_mm256_add_ps(_mm256_add_ps(v, scaled(a, .396337792f)), scaled(b, .215803758f)));
            const auto m = cube(_mm256_sub_ps(_mm256_sub_ps(v, scaled(a, .105561342f)), scaled(b, .063854175f)));
            const auto s = cube(_mm256_sub_ps(_mm256_sub_ps(v, scaled(a, .089484182f)), scaled(b, 1.291485538f)));
            const auto mix = [&](float cl, float cm, float cs) {
                return _mm256_add_ps(_mm256_add_ps(scaled(l, cl), scaled(m, cm)), scaled(s, cs));
            };
            _mm256_storeu_ps(out.r.data() + i, mix(4.076741661f, -3.307711590f, .230969929f));
            _mm256_storeu_ps(out.g.data() + i, mix(-1.268438004f, 2.609757401f, -.341319396f));
            _mm256_storeu_ps(out.b.data() + i, mix(-.004196087f, -.703418614f, 1.707614701f));
        }
        for (; i < kNodes; ++i) {
            const Vec3f tail = OklabToLinear709(lab[i]);
            out.r[i] = tail.r;
            out.g[i] = tail.g;
            out.b[i] = tail.b;
        }
    });
    float error = 0;
    for (size_t i = 0; i < kNodes; ++i) {
        error = std::max({error, std::abs(out.r[i] - reference[i].r), std::abs(out.g[i] - reference[i].g),
                          std::abs(out.b[i] - reference[i].b)});
    }
    std::printf("inverse OKLab AVX2 max linear RGB error %.9g\n", error);
}
#endif

void RunOperators(const DualLutRecipeParams& p) {
    static Points linear{}, shoulder{}, lab{}, dense{}, code{}, inverse{};
    static BakedLut33 baked{};
#if defined(_WIN32)
    std::printf("Logical CPU %lu\n", GetCurrentProcessorNumber());
#endif
    std::puts("Path A no LUT, 35937 nodes per sample, 1000 samples per operator");
    const Mat3f wb = PrecomputeCat16WbMatrix(p.wb_ab_offset, p.wb_gm_offset, ColorSpaceId::kLinearRec709);
    const Mat3f matrix = MatMul3(wb, GetColorSpaceMatrix(ColorSpaceId::kLinearBt2020, ColorSpaceId::kLinearRec709));
    const auto column = [&](size_t i) { return Vec3f(matrix.m[i], matrix.m[i + 3], matrix.m[i + 6]); };
    std::array<float, BakedLut33::kDim> curve{};
    for (size_t i = 0; i < curve.size(); ++i) {
        curve[i] = EvalIdtPathACurve1D(static_cast<float>(i) / (curve.size() - 1), p.calib);
    }
    MeasureOperator("Path A matrix", linear, [&] {
        size_t i = 0;
        for (float b : curve) {
            for (float g : curve) {
                const Vec3f row = column(1) * g + column(2) * b;
                for (float r : curve) linear[i++] = column(0) * r + row;
            }
        }
    });
    MeasurePointOperator("highlight shoulder", linear, shoulder, ApplyGentleHighlightShoulder709);
    MeasurePointOperator("forward OKLab", shoulder, lab, Linear709ToOklab);
    MeasurePointOperator("H-K density", lab, dense, [&](Vec3f v) { return ApplyHkSubtractiveDensity(v, p.hk_density_strength); });
    MeasurePointOperator("baked SDR ODT", dense, code, [&](Vec3f v) { return ApplyBakedSdrOdt(v, p); });
    MeasureOperator("RGBA16F packing", baked.rgba16f, [&] {
        for (size_t i = 0; i < kNodes; ++i) {
            uint16_t* out = baked.rgba16f + 4 * i;
            const Vec3f c = code[i];
#if defined(__AVX2__) && (defined(_MSC_VER) || defined(__F16C__))
            const __m128 rgba = _mm_setr_ps(c.r, c.g, c.b, 1.0f);
            const __m128i half = _mm_cvtps_ph(rgba, _MM_FROUND_TO_NEAREST_INT);
            std::memcpy(out, &half, 8);
#else
            out[0] = Float32ToFloat16(c.r);
            out[1] = Float32ToFloat16(c.g);
            out[2] = Float32ToFloat16(c.b);
            out[3] = 0x3c00;
#endif
        }
    });
    MeasurePointOperator("inverse OKLab standalone", dense, inverse, OklabToLinear709);
#if defined(__AVX2__)
    MeasurePlanarInverse(dense, inverse);
#endif
    MeasureOperator("no LUT complete Bake", baked, [&] {
        if (LutBaker33::Bake(p, baked) != BakeStatus::kOk) std::abort();
    });
}
#endif
} // namespace

#if !defined(BAKER_ASAN)
void* operator new(size_t size) {
    RecordAllocation();
    if (void* p = std::malloc(size ? size : 1)) return p;
    throw std::bad_alloc();
}
void* operator new[](size_t size) { return ::operator new(size); }
void operator delete(void* p) noexcept { std::free(p); }
void operator delete[](void* p) noexcept { std::free(p); }
void operator delete(void* p, size_t) noexcept { std::free(p); }
void operator delete[](void* p, size_t) noexcept { std::free(p); }
void* operator new(size_t size, std::align_val_t align) {
    RecordAllocation();
    const size_t alignment = static_cast<size_t>(align);
#if defined(_WIN32)
    if (void* p = _aligned_malloc(size ? size : 1, alignment)) return p;
#else
    void* p = nullptr;
    if (posix_memalign(&p, alignment, size ? size : 1) == 0) return p;
#endif
    throw std::bad_alloc();
}
void* operator new[](size_t size, std::align_val_t align) { return ::operator new(size, align); }
void operator delete(void* p, std::align_val_t) noexcept {
#if defined(_WIN32)
    _aligned_free(p);
#else
    std::free(p);
#endif
}
void operator delete[](void* p, std::align_val_t a) noexcept { ::operator delete(p, a); }
void operator delete(void* p, size_t, std::align_val_t a) noexcept { ::operator delete(p, a); }
void operator delete[](void* p, size_t, std::align_val_t a) noexcept { ::operator delete(p, a); }
#endif

int main(int argc, char** argv) {
    using namespace baker_tests;
    const bool operators = argc >= 2 && std::strcmp(argv[1], "--operators") == 0;
    if ((argc > 1 && !operators) || argc > 3) return 2;
    if (!ConfigureBenchmarkThread(argc == 3 ? argv[2] : nullptr)) {
        std::puts("Cannot configure the baker benchmark thread");
        return 1;
    }
    const auto base = MakeLut(true);
    const auto look = MakeLut(false);
    if (operators) {
#if defined(CHECK_BAKE_THROUGHPUT)
        RunOperators(Scenarios(base, look)[0].params);
        return 0;
#else
        std::puts("Operator timing requires a Release build");
        return 2;
#endif
    }
    static BakedLut33 main_lut;
    static BakedLut33 assist_lut;
    bool ok = true;
    for (const Scenario& scenario : Scenarios(base, look)) {
        BakedLut33* assist = scenario.assist ? &assist_lut : nullptr;
#if !defined(BAKER_ASAN)
#if defined(BAKER_DEBUG_CRT)
        const auto previous_hook = _CrtSetAllocHook(CountCrtAllocations);
#endif
        allocations = 0;
        count_allocations = true;
#endif
        const auto status = LutBaker33::Bake(scenario.params, main_lut, assist);
#if !defined(BAKER_ASAN)
        count_allocations = false;
#if defined(BAKER_DEBUG_CRT)
        _CrtSetAllocHook(previous_hook);
#endif
        if (allocations != 0) {
            std::printf("%s: %zu allocations\n", scenario.name, allocations);
            ok = false;
        }
#endif
        if (status != BakeStatus::kOk) return 1;
#if defined(CHECK_BAKE_THROUGHPUT)
        std::array<double, 1000> times{};
        volatile uint16_t sampled_node = 0;
        for (size_t n = 0; n < times.size(); ++n) {
            const auto start = std::chrono::steady_clock::now();
            const auto result = LutBaker33::Bake(scenario.params, main_lut, assist);
            const auto end = std::chrono::steady_clock::now();
            if (result != BakeStatus::kOk) return 1;
            const size_t sample = 4 * (n * 31 % BakedLut33::kTotalNodes);
            sampled_node = assist ? static_cast<uint16_t>(main_lut.rgba16f[sample] ^ assist->rgba16f[sample])
                                  : main_lut.rgba16f[sample];
            times[n] = std::chrono::duration<double, std::milli>(end - start).count();
        }
        (void)sampled_node;
        const double mean = std::accumulate(times.begin(), times.end(), 0.0) / times.size();
        std::sort(times.begin(), times.end());
        std::printf("%-24s mean=%7.3f ms  P50=%7.3f ms  P99=%7.3f ms\n",
                    scenario.name, mean, times[499], times[989]);
        std::fflush(stdout);
        constexpr double kPerformanceLimitMs = 2.0;
        if (scenario.performance_gate && mean >= kPerformanceLimitMs) {
#if defined(M0_VIRTUALIZED_TIMING_WAIVER)
            std::printf("[WAIVED virtualized CI throughput only] %s: mean %.3f ms (limit %.3f ms); device acceptance remains pending\n",
                        scenario.name, mean, kPerformanceLimitMs);
#else
            std::fprintf(stderr, "%s: mean %.3f ms must be below %.3f ms\n",
                         scenario.name, mean, kPerformanceLimitMs);
            ok = false;
#endif
        }
#endif
    }
    return ok ? 0 : 1;
}
