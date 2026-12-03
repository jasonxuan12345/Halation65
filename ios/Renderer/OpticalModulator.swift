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
    // Q0.32 fixed-point R2 low-discrepancy sequence constants (alpha1, alpha2)
    private var rx: UInt32 = 0
    private var ry: UInt32 = 0

    func nextGrainPhase() -> SIMD2<Float> {
        rx &+= 3242174889
        ry &+= 2447445414
        let scale: Float = 1.0 / 4294967296.0
        return SIMD2<Float>(Float(rx) * scale, Float(ry) * scale)
    }

    func makeUniforms(
        tier: CaptureTier,
        topLeftChroma: Bool,
        params: OpticalControlParams,
        rotationQuadrants: UInt32,
        histSlot: UInt32,
        frameSeq: UInt32,
        debugViewMode: UInt32
    ) -> FrameUniforms {
        let invChroma = SIMD2<Float>(1.0 / 1920.0, 1.0 / 1080.0)
        let chromaOffset = topLeftChroma
            ? SIMD2<Float>(-0.25 / 1920.0 * params.chromaOffsetScale,
                           -0.25 / 1080.0 * params.chromaOffsetScale)
            : SIMD2<Float>(0.0, 0.0)
        return FrameUniforms(
            invSource4KSize: SIMD2<Float>(1.0 / 3840.0, 1.0 / 2160.0),
            invChromaSize: invChroma,
            chromaPhaseOffset: chromaOffset,
            grainPhaseOffset: nextGrainPhase(),
            desharpStrength: params.desharpStrength,
            focalLengthNormScale: 1.0,
            invLtmStrength: params.invLtmStrength,
            noiseFloorY: tier == .b ? 0.08 : 0.06,
            halationStrength: params.halationStrength,
            halationDampRate: params.halationDampRate,
            vignetteStrength: params.vignetteStrength,
            vignetteAspect: 3840.0 / 2160.0,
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
