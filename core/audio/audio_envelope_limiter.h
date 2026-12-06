#pragma once

#include <atomic>
#include <cstddef>
#include <cstdint>

namespace halation65::audio {

enum class InputGainPreset { standard, loudEnvironmentPad };
enum class SampleFormat { float32, int16 };
enum class Layout { interleaved, nonInterleaved };

struct MeterSnapshot { float peakDBFS; float rmsDBFS; };
struct ProcessResult {
    bool valid = false;
    std::size_t softClippedSamples = 0;
};

// One audio thread owns configuration, reset and process. meter() may be read
// concurrently. Source and destination must be separate, correctly sized PCM
// buffers (in-place processing is also supported for callers owning their PCM).
// Planar buffers contain channels pointers; interleaved buffers contain one.
class AudioEnvelopeLimiter final {
public:
    explicit AudioEnvelopeLimiter(double sampleRate = 48000.0,
        InputGainPreset preset = InputGainPreset::standard) noexcept;
    bool configure(double sampleRate, InputGainPreset preset) noexcept;
    void reset() noexcept;
    ProcessResult process(const void* const* source, void* const* destination,
        std::size_t frames, std::size_t channels, SampleFormat format,
        Layout layout) noexcept;
    ProcessResult processToFloat32Interleaved(const void* const* source, float* destination,
        std::size_t frames, std::size_t channels, SampleFormat format, Layout layout) noexcept;
    MeterSnapshot meter() const noexcept;

    static constexpr float threshold = 0.7943282347242815f; // -2 dBFS
    static constexpr float clipThreshold = 0.8709635899560806f; // -1.2 dBFS
    static constexpr float ceiling = 0.8912509381337456f; // -1 dBFS
    static constexpr float standardGain = 1.9952623149688795f;
    static constexpr std::size_t maxChannels = 8;

private:
    ProcessResult processImpl(const void* const* source, void* const* destination,
        std::size_t frames, std::size_t channels, SampleFormat format, Layout layout, bool canonicalFloat) noexcept;
    float attack_ = 0.0f;
    float release_ = 0.0f;
    float inputGain_ = standardGain;
    float envelope_ = 0.0f;
    std::atomic<std::uint64_t> meterBits_{0};
};

static_assert(std::atomic<std::uint64_t>::is_always_lock_free,
    "Audio meter must be lock-free on the target");

} // namespace halation65::audio
