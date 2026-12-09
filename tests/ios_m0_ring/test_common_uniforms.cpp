#ifdef NDEBUG
#undef NDEBUG
#endif
#include "../../ios/Renderer/Shaders/CommonUniforms.h"
#include <cassert>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <iostream>

int main() {
    static_assert(sizeof(FrameUniforms) == 112, "FrameUniforms must be 112 bytes");
    static_assert(alignof(FrameUniforms) == 16, "FrameUniforms must be 16-byte aligned");
    static_assert(offsetof(FrameUniforms, invSource4KSize) == 0);
    static_assert(offsetof(FrameUniforms, invChromaSize) == 8);
    static_assert(offsetof(FrameUniforms, chromaPhaseOffset) == 16);
    static_assert(offsetof(FrameUniforms, grainPhaseOffset) == 24);
    static_assert(offsetof(FrameUniforms, desharpStrength) == 32);
    static_assert(offsetof(FrameUniforms, focalLengthNormScale) == 36);
    static_assert(offsetof(FrameUniforms, invLtmStrength) == 40);
    static_assert(offsetof(FrameUniforms, noiseFloorY) == 44);
    static_assert(offsetof(FrameUniforms, halationStrength) == 48);
    static_assert(offsetof(FrameUniforms, halationDampRate) == 52);
    static_assert(offsetof(FrameUniforms, vignetteStrength) == 56);
    static_assert(offsetof(FrameUniforms, vignetteAspect) == 60);
    static_assert(offsetof(FrameUniforms, grainSigma) == 64);
    static_assert(offsetof(FrameUniforms, previewGrainCompGain) == 68);
    static_assert(offsetof(FrameUniforms, maxEdrHeadroom) == 72);
    static_assert(offsetof(FrameUniforms, cinemaDimFactor) == 76);
    static_assert(offsetof(FrameUniforms, cropGateMinUV) == 80);
    static_assert(offsetof(FrameUniforms, cropGateMaxUV) == 88);
    static_assert(offsetof(FrameUniforms, rotationQuadrants) == 96);
    static_assert(offsetof(FrameUniforms, histRingSlotIndex) == 100);
    static_assert(offsetof(FrameUniforms, frameSequenceId) == 104);
    static_assert(offsetof(FrameUniforms, shadowLiftParam) == 108);

    static_assert(sizeof(PyramidAuditResult) == 16);
    static_assert(sizeof(MockEncodeAuditResult) == 16);
    static_assert(kFC_BaseplateMode == 0);
    static_assert(kFC_PipelineWorkMode == 1);
    static_assert(kFC_EnableHistogram == 2);
    static_assert(kFC_ChromaSampleTopLeft == 3);
    static_assert(kFC_EnableAssistLut == 4);
    static_assert(kFC_SeriousThermal1Tap == 5);
    static_assert(kFC_EnableDebugView == 6);
    static_assert(kFC_RecordingBT1886 == 7);
    static_assert(kFC_Output8Bit == 10);

    // Verify 10-bit x420 MSB-aligned round-trip quantization via UNorm16 floats.
    for (uint32_t code10 = 64u; code10 <= 960u; ++code10) {
        const float unorm = static_cast<float>(code10 << 6) / 65535.0f;
        const uint32_t raw16 = static_cast<uint32_t>(std::lround(unorm * 65535.0f));
        assert((raw16 & 0x3Fu) == 0u);
        assert((raw16 >> 6) == code10);
    }

    // Verify 8-bit 420v round-trip quantization via UNorm8 floats.
    for (uint32_t code8 = 16u; code8 <= 240u; ++code8) {
        const float unorm = static_cast<float>(code8) / 255.0f;
        const uint32_t raw8 = static_cast<uint32_t>(std::lround(unorm * 255.0f));
        assert(raw8 == code8);
    }

    std::cout << "CommonUniforms ABI (112B) + x420/420v UNorm round-trip: PASS\n";
    return 0;
}
