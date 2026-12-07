#include "audio_envelope_limiter.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

namespace halation65::audio {
namespace {
float dbfs(double amplitude) noexcept {
    return amplitude > 0.0 ? static_cast<float>(20.0 * std::log10(amplitude)) : -160.0f;
}
std::uint64_t pack(MeterSnapshot meter) noexcept {
    std::uint32_t peak = 0, rms = 0;
    std::memcpy(&peak, &meter.peakDBFS, sizeof(peak));
    std::memcpy(&rms, &meter.rmsDBFS, sizeof(rms));
    return (static_cast<std::uint64_t>(peak) << 32u) | rms;
}
}

AudioEnvelopeLimiter::AudioEnvelopeLimiter(double sampleRate, InputGainPreset preset) noexcept {
    // A malformed constructor rate leaves a usable, deterministic 48 kHz core.
    configure(48000.0, preset);
    configure(sampleRate, preset);
}

bool AudioEnvelopeLimiter::configure(double sampleRate, InputGainPreset preset) noexcept {
    if (!std::isfinite(sampleRate) || sampleRate < 8000.0 || sampleRate > 384000.0) return false;
    attack_ = static_cast<float>(std::exp(-1.0 / (sampleRate * 0.0004)));
    release_ = static_cast<float>(std::exp(-1.0 / (sampleRate * 0.060)));
    inputGain_ = preset == InputGainPreset::standard ? standardGain : 1.0f;
    reset();
    return true;
}

void AudioEnvelopeLimiter::reset() noexcept {
    envelope_ = 0.0f;
    meterBits_.store(pack({-160.0f, -160.0f}), std::memory_order_relaxed);
}

ProcessResult AudioEnvelopeLimiter::process(const void* const* source, void* const* destination,
    std::size_t frames, std::size_t channels, SampleFormat format, Layout layout) noexcept {
    return processImpl(source,destination,frames,channels,format,layout,false);
}
ProcessResult AudioEnvelopeLimiter::processToFloat32Interleaved(const void* const* source, float* destination,
    std::size_t frames, std::size_t channels, SampleFormat format, Layout layout) noexcept {
    void* output[] = {destination};
    return processImpl(source,output,frames,channels,format,layout,true);
}
ProcessResult AudioEnvelopeLimiter::processImpl(const void* const* source, void* const* destination,
    std::size_t frames, std::size_t channels, SampleFormat format, Layout layout, bool canonicalFloat) noexcept {
    if (!source || !destination || channels == 0 || channels > maxChannels ||
        frames > std::numeric_limits<std::size_t>::max() / channels ||
        (format != SampleFormat::float32 && format != SampleFormat::int16) ||
        (layout != Layout::interleaved && layout != Layout::nonInterleaved)) return {};
    const bool planar = layout == Layout::nonInterleaved;
    for (std::size_t p = 0; p < (planar ? channels : 1); ++p) {
        if (!source[p]) return {};
    }
    for (std::size_t p = 0; p < (planar && !canonicalFloat ? channels : 1); ++p) {
        if (!destination[p]) return {};
    }
    ProcessResult result{true, 0};
    double squares = 0.0;
    float peak = 0.0f;
    for (std::size_t frame = 0; frame < frames; ++frame) {
        float samples[maxChannels];
        float magnitude = 0.0f;
        for (std::size_t channel = 0; channel < channels; ++channel) {
            const std::size_t plane = planar ? channel : 0;
            const std::size_t index = planar ? frame : frame * channels + channel;
            float sample = format == SampleFormat::float32
                ? static_cast<const float*>(source[plane])[index]
                : static_cast<float>(static_cast<const std::int16_t*>(source[plane])[index]) / 32768.0f;
            // Never let a corrupt sample poison subsequent blocks or the meter.
            if (!std::isfinite(sample)) sample = 0.0f;
            sample = std::clamp(sample, -16.0f, 16.0f) * inputGain_;
            samples[channel] = sample;
            magnitude = std::max(magnitude, std::abs(sample));
        }
        const float alpha = magnitude > envelope_ ? attack_ : release_;
        envelope_ = alpha * envelope_ + (1.0f - alpha) * magnitude;
        const float gain = std::min(1.0f, threshold / std::max(envelope_, 1.0e-7f));
        for (std::size_t channel = 0; channel < channels; ++channel) {
            float output = samples[channel] * gain;
            if (std::abs(output) > clipThreshold) {
                const float span = ceiling - clipThreshold;
                output = std::copysign(clipThreshold + span *
                    std::tanh((std::abs(output) - clipThreshold) / span), output);
                ++result.softClippedSamples;
            }
            output = std::clamp(output, -ceiling, ceiling);
            const std::size_t plane = planar && !canonicalFloat ? channel : 0;
            const std::size_t index = planar && !canonicalFloat ? frame : frame * channels + channel;
            if (format == SampleFormat::float32 || canonicalFloat) {
                static_cast<float*>(destination[plane])[index] = output;
            } else {
                // Truncate toward zero: rounding at the negative ceiling could
                // exceed -1 dBFS after normalizing the quantized Int16 again.
                const auto pcm = static_cast<std::int32_t>(output * 32768.0f);
                const auto quantized = static_cast<std::int16_t>(std::clamp(pcm, -32768, 32767));
                static_cast<std::int16_t*>(destination[plane])[index] = quantized;
                output = static_cast<float>(quantized) / 32768.0f;
            }
            peak = std::max(peak, std::abs(output));
            squares += static_cast<double>(output) * output;
        }
    }
    const std::size_t count = frames * channels;
    meterBits_.store(pack({dbfs(peak), dbfs(count ? std::sqrt(squares / static_cast<double>(count)) : 0.0)}),
        std::memory_order_relaxed);
    return result;
}

MeterSnapshot AudioEnvelopeLimiter::meter() const noexcept {
    const auto bits = meterBits_.load(std::memory_order_relaxed);
    const auto peak = static_cast<std::uint32_t>(bits >> 32u);
    const auto rms = static_cast<std::uint32_t>(bits);
    MeterSnapshot snapshot{};
    std::memcpy(&snapshot.peakDBFS, &peak, sizeof(peak));
    std::memcpy(&snapshot.rmsDBFS, &rms, sizeof(rms));
    return snapshot;
}
} // namespace halation65::audio
