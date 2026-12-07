#include "audio_envelope_limiter.h"
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <limits>
#include <new>
#include <thread>
#include <vector>

using namespace halation65::audio;
static std::atomic<std::size_t> allocations{0};
void* operator new(std::size_t bytes) {
    allocations.fetch_add(1, std::memory_order_relaxed);
    if (void* p = std::malloc(bytes ? bytes : 1)) return p;
    throw std::bad_alloc();
}
void* operator new[](std::size_t bytes) { return ::operator new(bytes); }
void operator delete(void* p) noexcept { std::free(p); }
void operator delete[](void* p) noexcept { std::free(p); }
#if defined(__cpp_sized_deallocation)
void operator delete(void* p, std::size_t) noexcept { std::free(p); }
void operator delete[](void* p, std::size_t) noexcept { std::free(p); }
#endif

static int checks = 0;
static void check(bool ok, const char* message) {
    ++checks;
    if (!ok) { std::fprintf(stderr, "FAIL: %s\n", message); std::exit(1); }
}
static ProcessResult process(AudioEnvelopeLimiter& dsp, const float* input, float* output, std::size_t n) {
    const void* source[] = {input}; void* destination[] = {output};
    return dsp.process(source, destination, n, 1, SampleFormat::float32, Layout::interleaved);
}
constexpr double pi = 3.14159265358979323846;

int main() {
    AudioEnvelopeLimiter dsp;
    std::array<float, 512> input{}, output{};
    input.fill(static_cast<float>(std::pow(10.0, -12.0 / 20.0)));
    check(process(dsp, input.data(), output.data(), input.size()).valid, "linear process");
    float linearError = 0;
    for (float y : output) linearError = std::max(linearError, std::abs(y - input[0] * AudioEnvelopeLimiter::standardGain));
    check(linearError < 1e-6f, "-12 dBFS linear gain error < 1e-6");
    check(dsp.configure(48000, InputGainPreset::loudEnvironmentPad), "PAD configured");
    process(dsp, input.data(), output.data(), input.size());
    check(output[0] == input[0], "PAD unity gain");

    // +6 dBFS spike, first ceil(0.4 ms * fs) samples must reach the soft stage.
    for (double rate : {44100.0, 48000.0, 96000.0}) {
        dsp.configure(rate, InputGainPreset::loudEnvironmentPad);
        input.fill(static_cast<float>(std::pow(10.0, 6.0 / 20.0)));
        const auto transient = process(dsp, input.data(), output.data(), static_cast<std::size_t>(std::ceil(rate * .0004)));
        check(transient.softClippedSamples > 0, "soft clip actually executes during attack");
        for (float sample : output) check(std::abs(sample) <= AudioEnvelopeLimiter::ceiling, "absolute peak ceiling");
    }

    // Compare gain evolution with an independent double-precision recurrence.
    // A zero-attack/hard gain implementation cannot pass this reference check.
    dsp.configure(48000, InputGainPreset::loudEnvironmentPad);
    input.fill(2.0f);
    process(dsp, input.data(), output.data(), input.size());
    double env = 0, previousGain = 1.0, maximumGainStep = 0;
    const double alpha = std::exp(-1.0 / (48000.0 * .0004));
    for (std::size_t i = 0; i < input.size(); ++i) {
        env = alpha * env + (1 - alpha) * 2;
        const double gain = std::min(1.0, static_cast<double>(AudioEnvelopeLimiter::threshold) / std::max(env, 1e-7));
        maximumGainStep = std::max(maximumGainStep, std::abs(gain - previousGain));
        previousGain = gain;
        double expected = 2 * gain;
        const double clip = AudioEnvelopeLimiter::clipThreshold, ceiling = AudioEnvelopeLimiter::ceiling;
        if (expected > clip) expected = clip + (ceiling - clip) * std::tanh((expected - clip) / (ceiling - clip));
        check(std::abs(output[i] - expected) < 2e-6, "smoothed attack recurrence");
    }
    check(maximumGainStep < 0.08 && maximumGainStep > 0.01, "finite attack gain step, no instantaneous jump");
    input.fill(.2f);
    process(dsp, input.data(), output.data(), input.size());
    const double release = std::exp(-1.0 / (48000 * .060));
    for (std::size_t i = 0; i < input.size(); ++i) {
        env = release * env + (1 - release) * .2;
        const double gain = std::min(1.0, static_cast<double>(AudioEnvelopeLimiter::threshold) / env);
        check(std::abs(output[i] - .2 * gain) < 2e-6, "60 ms release recurrence persists across blocks");
    }

    // Integer-cycle Fourier analysis after 2 seconds settling, both gain presets.
    double reportedPeak = 0, reportedTHD = 0;
    for (auto preset : {InputGainPreset::standard, InputGainPreset::loudEnvironmentPad}) {
        constexpr std::size_t fs = 48000, count = fs * 3;
        std::vector<float> sine(count), limited(count);
        for (std::size_t n = 0; n < count; ++n)
            sine[n] = static_cast<float>(std::pow(10.0, -1.0 / 20.0) * std::sin(2*pi*1000*static_cast<double>(n)/fs));
        dsp.configure(fs, preset);
        process(dsp, sine.data(), limited.data(), count);
        float peak = 0;
        double powers[20]{};
        for (int harmonic = 1; harmonic < 20; ++harmonic) {
            double real = 0, imag = 0;
            for (std::size_t n = fs * 2; n < count; ++n) {
                if (harmonic == 1) peak = std::max(peak, std::abs(limited[n]));
                const double phase = 2*pi*1000*harmonic*static_cast<double>(n)/fs;
                real += limited[n]*std::cos(phase); imag += limited[n]*std::sin(phase);
            }
            powers[harmonic] = real*real + imag*imag;
        }
        double distortion = 0;
        for (int h = 2; h < 20; ++h) distortion += powers[h];
        reportedPeak = 20*std::log10(peak);
        reportedTHD = 100*std::sqrt(distortion / powers[1]);
        check(reportedPeak >= -2.05 && reportedPeak <= -1.40, "1 kHz steady peak [-2.05,-1.40] dBFS");
        check(reportedTHD < 1, "1 kHz steady THD < 1 percent");
        check(peak < AudioEnvelopeLimiter::clipThreshold, "steady sine does not reach soft clip");
        std::printf("sine preset=%s peak_dbfs=%.9f THD_percent=%.9f\n",
            preset == InputGainPreset::standard ? "+6dB" : "PAD", reportedPeak, reportedTHD);
    }

    // All four PCM/layout combinations; linked stereo retains channel ratio.
    for (bool integer : {false, true}) for (bool planar : {false, true}) {
        float stereo[] = {2, .5f, -2, -.5f, .1f, .025f};
        float left[] = {2, -2, .1f}, right[] = {.5f, -.5f, .025f};
        float f0[6]{}, f1[3]{};
        std::int16_t inter[] = {-32768, 8192, 32767, -8192, 100, 25};
        std::int16_t l[] = {-32768, 32767, 100}, r[] = {8192, -8192, 25};
        std::int16_t i0[6]{}, i1[3]{};
        const void* src[] = {integer ? static_cast<void*>(planar ? l : inter) : static_cast<void*>(planar ? left : stereo),
                             integer ? static_cast<void*>(r) : static_cast<void*>(right)};
        void* dst[] = {integer ? static_cast<void*>(i0) : static_cast<void*>(f0), integer ? static_cast<void*>(i1) : static_cast<void*>(f1)};
        dsp.configure(48000, InputGainPreset::loudEnvironmentPad);
        check(dsp.process(src, dst, 3, 2, integer ? SampleFormat::int16 : SampleFormat::float32,
                          planar ? Layout::nonInterleaved : Layout::interleaved).valid, "PCM/layout accepted");
        if (integer) {
            check(i0[0] < 0, "Int16 -32768 never wraps positive");
            check(std::abs(static_cast<int>(i0[0]))/32768.0 <= AudioEnvelopeLimiter::ceiling, "Int16 ceiling");
        } else {
            const float lOut = planar ? f0[2] : f0[4], rOut = planar ? f1[2] : f0[5];
            check(std::abs(lOut / rOut - 4.0f) < 1e-6f, "linked channel gain preserves image below soft clip");
        }
    }
    dsp.configure(48000, InputGainPreset::loudEnvironmentPad);
    input.fill(.25f);
    process(dsp, input.data(), output.data(), input.size());
    auto meter = dsp.meter();
    check(std::abs(meter.peakDBFS - 20*std::log10(.25)) < 1e-5 &&
          std::abs(meter.rmsDBFS - meter.peakDBFS) < 1e-5, "single traversal peak/RMS snapshot");
    input[0] = std::numeric_limits<float>::infinity(); input[1] = std::numeric_limits<float>::quiet_NaN();
    process(dsp, input.data(), output.data(), input.size());
    check(output[0] == 0 && output[1] == 0 && std::isfinite(dsp.meter().rmsDBFS), "NaN/Inf cannot poison state");
    check(!dsp.configure(0, InputGainPreset::standard), "invalid sample rate rejected");
    check(!dsp.process(nullptr, nullptr, 100, 1, SampleFormat::float32, Layout::interleaved).valid, "null buffers rejected");
    // The production capture path canonicalizes every supported layout directly
    // into its owned Float32 block in the SAME limiter traversal.
    for (const bool integer : {false,true}) for (const bool planar : {false,true}) {
        const float lf[] = {.125f,.25f}, rf[] = {-.125f,-.25f}, inter[] = {.125f,-.125f,.25f,-.25f};
        const std::int16_t li[] = {4096,8192}, ri[] = {-4096,-8192}, ints[] = {4096,-4096,8192,-8192};
        const void* src[] = {integer ? static_cast<const void*>(planar ? li:ints) : static_cast<const void*>(planar ? lf:inter),
            integer ? static_cast<const void*>(ri):static_cast<const void*>(rf)};
        float dst[4]{};
        dsp.configure(48000,InputGainPreset::loudEnvironmentPad);
        const auto beforeConversion=allocations.load();
        const auto result=dsp.processToFloat32Interleaved(src,dst,2,2,integer?SampleFormat::int16:SampleFormat::float32,
            planar?Layout::nonInterleaved:Layout::interleaved);
        check(result.valid && dst[0]==.125f && dst[1]==-.125f && dst[2]==.25f && dst[3]==-.25f,"canonical PCM/layout values");
        check(allocations.load()==beforeConversion,"canonical conversion zero allocations");
        check(li[0]==4096 && lf[0]==.125f && ri[0]==-4096,"canonical source unchanged");
    }

    // Every hot entry point is exercised while a reader concurrently loads the
    // packed meter; no new/new[] may occur after construction/thread startup.
    std::atomic<bool> running{true}, ready{false}, meterValid{true};
    std::thread reader([&] {
        ready.store(true);
        while (running.load()) {
            const auto snapshot = dsp.meter();
            if (!std::isfinite(snapshot.peakDBFS) || !std::isfinite(snapshot.rmsDBFS) ||
                snapshot.rmsDBFS > snapshot.peakDBFS + .0001f) meterValid.store(false);
        }
    });
    while (!ready.load()) std::this_thread::yield();
    const auto before = allocations.load();
    for (int n = 0; n < 10000; ++n) {
        process(dsp, input.data(), output.data(), input.size());
        (void)dsp.meter();
    }
    const auto hotAllocations = allocations.load() - before;
    running.store(false); reader.join();
    check(hotAllocations == 0, "10000 blocks, zero hot-path heap allocations");
    check(meterValid.load(), "atomic meter snapshot is coherent under concurrent reads");
    std::printf("PASS checks=%d linear_error=%.9g max_gain_step=%.9g hot_allocations=%zu\n",
        checks, linearError, maximumGainStep, hotAllocations);
}
