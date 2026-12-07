import Foundation
import simd

struct OpticalControlParams: Codable, Equatable {
    var desharpStrength: Float
    var invLtmStrength: Float
    var halationStrength: Float
    var halationDampRate: Float
    var vignetteStrength: Float
    var grainSigma: Float
    var previewGrainCompGain: Float
    var chromaOffsetScale: Float
    var seriousThermal1Tap: Bool

    static func defaults(for tier: CaptureTier) -> OpticalControlParams {
        switch tier {
        case .s:
            return OpticalControlParams(
                desharpStrength: 0.25,
                invLtmStrength: 0.20,
                halationStrength: 0.35,
                halationDampRate: 8.0,
                vignetteStrength: 0.15,
                grainSigma: 0.012,
                previewGrainCompGain: 1.35,
                chromaOffsetScale: 1.0,
                seriousThermal1Tap: false)
        case .a:
            return OpticalControlParams(
                desharpStrength: 0.55,
                invLtmStrength: 0.50,
                halationStrength: 0.35,
                halationDampRate: 8.0,
                vignetteStrength: 0.15,
                grainSigma: 0.012,
                previewGrainCompGain: 1.35,
                chromaOffsetScale: 1.0,
                seriousThermal1Tap: false)
        case .b:
            return OpticalControlParams(
                desharpStrength: 0.65,
                invLtmStrength: 0.55,
                halationStrength: 0.30,
                halationDampRate: 8.0,
                vignetteStrength: 0.15,
                grainSigma: 0.012,
                previewGrainCompGain: 1.35,
                chromaOffsetScale: 1.0,
                seriousThermal1Tap: false)
        }
    }
}

final class OpticalModulator {
    private var phase = GrainPhaseSequence()
    func nextGrainPhase() -> SIMD2<Float> { phase.next() }

    func makeUniforms(
        tier: CaptureTier,
        topLeftChroma: Bool,
        params: OpticalControlParams,
        rotationQuadrants: UInt32,
        histSlot: UInt32,
        frameSeq: UInt32,
        debugViewMode: UInt32,
        focalLengthNormScale: Float = 1,
        sourceWidth: Int = 3840,
        sourceHeight: Int = 2160
    ) -> FrameUniforms {
        let chromaW = Float(sourceWidth) / 2.0
        let chromaH = Float(sourceHeight) / 2.0
        let chromaOffset = topLeftChroma
            ? SIMD2<Float>(-0.25 / chromaW * params.chromaOffsetScale,
                           -0.25 / chromaH * params.chromaOffsetScale)
            : SIMD2<Float>(0.0, 0.0)
        return FrameUniforms(
            invSource4KSize: SIMD2<Float>(1.0 / Float(sourceWidth), 1.0 / Float(sourceHeight)),
            invChromaSize: SIMD2<Float>(2.0 / Float(sourceWidth), 2.0 / Float(sourceHeight)),
            chromaPhaseOffset: chromaOffset,
            grainPhaseOffset: nextGrainPhase(),
            desharpStrength: params.desharpStrength,
            focalLengthNormScale: focalLengthNormScale.isFinite ? min(1.10, max(0.92, focalLengthNormScale)) : 1,
            invLtmStrength: params.invLtmStrength,
            noiseFloorY: tier == .b ? 0.08 : 0.06,
            halationStrength: params.halationStrength,
            halationDampRate: params.halationDampRate,
            vignetteStrength: params.vignetteStrength,
            vignetteAspect: Float(sourceWidth) / Float(sourceHeight),
            grainSigma: params.grainSigma,
            previewGrainCompGain: params.previewGrainCompGain,
            maxEdrHeadroom: 2.0,
            cinemaDimFactor: 1.0,
            cropGateMinUV: SIMD2<Float>(0.0, 0.0),
            cropGateMaxUV: SIMD2<Float>(1.0, 1.0),
            rotationQuadrants: rotationQuadrants,
            histRingSlotIndex: histSlot,
            frameSequenceId: frameSeq,
            debugViewMode: debugViewMode)
    }
}
