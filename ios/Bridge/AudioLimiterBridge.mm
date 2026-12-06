#include "AudioLimiterBridge.h"
#include "audio_envelope_limiter.h"
#include <new>

using namespace halation65::audio;
struct H65AudioLimiter {
    AudioEnvelopeLimiter dsp;
    std::atomic<uint32_t> references{1};
    std::atomic<uint32_t> freeMask{UINT32_MAX};
    alignas(64) unsigned char blocks[H65AudioBlockCount][H65AudioBlockBytes];
    H65AudioLimiter(double rate, bool pad) noexcept
        : dsp(rate, pad ? InputGainPreset::loudEnvironmentPad : InputGainPreset::standard) {}
};
static_assert(std::atomic<uint32_t>::is_always_lock_free, "Block pool must be lock-free");

H65AudioLimiter* H65AudioLimiterCreate(double rate, bool pad) {
    auto* limiter = new (std::nothrow) H65AudioLimiter(rate, pad);
    if (limiter && !H65AudioLimiterConfigure(limiter, rate, pad)) {
        delete limiter;
        return nullptr;
    }
    return limiter;
}
void H65AudioLimiterRetain(H65AudioLimiter* limiter) {
    if (limiter) limiter->references.fetch_add(1, std::memory_order_relaxed);
}
void H65AudioLimiterRelease(H65AudioLimiter* limiter) {
    if (limiter && limiter->references.fetch_sub(1, std::memory_order_acq_rel) == 1) delete limiter;
}
bool H65AudioLimiterConfigure(H65AudioLimiter* limiter, double rate, bool pad) {
    return limiter && limiter->dsp.configure(rate,
        pad ? InputGainPreset::loudEnvironmentPad : InputGainPreset::standard);
}
bool H65AudioLimiterProcess(H65AudioLimiter* limiter, const void* const* source,
    void* const* destination, size_t frames, size_t channels, bool isInt16, bool planar) {
    return limiter && limiter->dsp.process(source, destination, frames, channels,
        isInt16 ? SampleFormat::int16 : SampleFormat::float32,
        planar ? Layout::nonInterleaved : Layout::interleaved).valid;
}
H65AudioMeters H65AudioLimiterReadMeters(const H65AudioLimiter* limiter) {
    if (!limiter) return {-160.0f, -160.0f};
    const auto meter = limiter->dsp.meter();
    return {meter.peakDBFS, meter.rmsDBFS};
}
int32_t H65AudioBlockAcquire(H65AudioLimiter* limiter) {
    if (!limiter) return -1;
    uint32_t available = limiter->freeMask.load(std::memory_order_relaxed);
    while (available) {
        // Portable C++17: at most 32 bounded bit checks; no platform headers.
        int32_t slot = 0;
        while ((available & (uint32_t{1} << static_cast<uint32_t>(slot))) == 0) ++slot;
        const uint32_t bit = uint32_t{1} << static_cast<uint32_t>(slot);
        if (limiter->freeMask.compare_exchange_weak(available, available & ~bit,
                std::memory_order_acquire, std::memory_order_relaxed)) {
            H65AudioLimiterRetain(limiter);
            return slot;
        }
    }
    return -1;
}
void* H65AudioBlockData(H65AudioLimiter* limiter, int32_t slot) {
    return limiter && slot >= 0 && slot < H65AudioBlockCount ? limiter->blocks[slot] : nullptr;
}
void H65AudioBlockReturn(H65AudioLimiter* limiter, int32_t slot) {
    if (!limiter || slot < 0 || slot >= H65AudioBlockCount) return;
    const uint32_t bit = uint32_t{1} << static_cast<uint32_t>(slot);
    const auto previous = limiter->freeMask.fetch_or(bit, std::memory_order_release);
    if ((previous & bit) == 0) H65AudioLimiterRelease(limiter);
}
