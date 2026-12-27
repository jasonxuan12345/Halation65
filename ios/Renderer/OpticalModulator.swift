import Foundation
import simd

struct OpticalControlParams: Codable, Equatable {
    var desharpStrength: Float
    var invLtmStrength: Float
    var halationStrength: Float
    var mistStrength: Float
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
                mistStrength: 0,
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
                mistStrength: 0,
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
                mistStrength: 0,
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

    static func computeSnrGate(currentISO: Float) -> Float {
        let isoT = smoothstep(edge0: 160, edge1: 800, x: currentISO)
        return 1 - isoT
    }

    private static func smoothstep(edge0: Float, edge1: Float, x: Float) -> Float {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    func computeShadowLiftUniform(
        activePullDownEV: Float,
        currentISO: Float,
        idtMode: Int,
        nightContrastWeight: Float = 0
    ) -> Float {
        guard activePullDownEV > 0.04 else { return 0 }
        let isoT = Self.smoothstep(edge0: 160, edge1: 800, x: currentISO)
        let highIsoCap = 0.25 + 0.33 * Self.smoothstep(edge0: 0.50, edge1: 0.65, x: activePullDownEV)
        let maxAllowedLiftEV = isoT * highIsoCap + (1 - isoT) * 1.15
        let targetLiftEV = min(activePullDownEV * 0.75, maxAllowedLiftEV)
        let baseLift: Float
        switch idtMode {
        case 2:
            baseLift = 0.08550479 * targetLiftEV
        case 0:
            baseLift = powf(2, targetLiftEV / 2) - 1
        case 3:
            baseLift = 0.072702 * targetLiftEV
        default:
            baseLift = powf(2, targetLiftEV / 2.4) - 1
        }
        return baseLift
    }

    static func computeEffectiveHalationStrength(base: Float, nightContrastWeight: Float) -> Float {
        let ncw = min(1.0, max(0.0, nightContrastWeight))
        return base * (1.0 - 0.60 * ncw)
    }

    static func scaledGrainSigma(_ baseSigma: Float, captureFPS: Int) -> Float {
        captureFPS >= 50 ? baseSigma * 0.65 : baseSigma
    }

    static func computeChromaTnrStrength(currentISO: Float) -> Float {
        if currentISO < 400 { return 0 }
        if currentISO > 1600 { return 0.75 }
        return 0.65 * (currentISO - 400) / (1600 - 400)
    }

    static func computeSoftBlackToeFactor(currentISO: Float, tier: CaptureTier) -> Float {
        let wISO = smoothstep(edge0: 200.0, edge1: 800.0, x: currentISO)
        let fMax: Float = (tier == .s) ? 0.00005 : 0.00015
        return fMax * wISO
    }

    static func packNightOptics(retainedWarmMired: Float, softToeF: Float) -> Float {
        let normWarm = min(max(retainedWarmMired / 150.0, 0.0), 1.0)
        let normToe = min(max(softToeF / 0.01, 0.0), 1.0)
        let uLow = UInt32(UInt16(clamping: Int((normWarm * 65535.0).rounded())))
        let uHigh = UInt32(UInt16(clamping: Int((normToe * 65535.0).rounded())))
        let packed = uLow | (uHigh << 16)
        return Float(bitPattern: packed)
    }

    func makeUniforms(
        tier: CaptureTier,
        topLeftChroma: Bool,
        params: OpticalControlParams,
        rotationQuadrants: UInt32,
        histSlot: UInt32,
        frameSeq: UInt32,
        shadowLiftParam: Float = 0,
        debugViewMode: UInt32 = 0,
        focalLengthNormScale: Float = 1,
        sourceWidth: Int = 3840,
        sourceHeight: Int = 2160,
        captureFPS: Int = 30,
        chromaTnrStrength: Float = 0,
        chromaTnrMotionThresh: Float = 0.035,
        chromaTnrReset: UInt32 = 0,
        nightOpticsPacked: Float = 0
    ) -> FrameUniforms {
        let chromaW = Float(sourceWidth) / 2.0
        let chromaH = Float(sourceHeight) / 2.0
        let chromaOffset = topLeftChroma
            ? SIMD2<Float>(-0.25 / chromaW * params.chromaOffsetScale,
                           -0.25 / chromaH * params.chromaOffsetScale)
            : SIMD2<Float>(0.0, 0.0)
        // histRingSlotIndex: low 24b = histogram ring slot; high 8b = mist strength (0–255).
        let normMist = min(max(params.mistStrength, 0.0), 1.0)
        let mistInHistHigh = UInt32(UInt8(clamping: Int((normMist * 255.0).rounded()))) << 24
        let histRingSlotIndex = (histSlot & 0x00FFFFFF) | mistInHistHigh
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
            grainSigma: Self.scaledGrainSigma(params.grainSigma, captureFPS: captureFPS),
            previewGrainCompGain: params.previewGrainCompGain,
            maxEdrHeadroom: 2.0,
            cinemaDimFactor: 1.0,
            cropGateMinUV: SIMD2<Float>(0.0, 0.0),
            cropGateMaxUV: SIMD2<Float>(1.0, 1.0),
            rotationQuadrants: rotationQuadrants,
            histRingSlotIndex: histRingSlotIndex,
            frameSequenceId: frameSeq,
            shadowLiftParam: debugViewMode != 0 ? Float(bitPattern: debugViewMode) : shadowLiftParam,
            chromaTnrStrength: chromaTnrStrength,
            chromaTnrMotionThresh: chromaTnrMotionThresh,
            chromaTnrReset: chromaTnrReset,
            m6Reserved0: nightOpticsPacked)
    }
}
