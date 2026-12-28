import Foundation
import simd

enum OpticalDiffusionKind: UInt32, Codable, Equatable, CaseIterable {
    case off = 0, blackMist = 1, whiteMist = 2, pearlescent = 3
}

enum OpticalLensKind: UInt32, Codable, Equatable, CaseIterable {
    case off = 0, noct50 = 1, classic35 = 2, anamorphic40 = 3, helios58 = 4
}

struct LensOpticsState: Codable, Equatable {
    var kind: OpticalLensKind
    var strength: Float
    var apertureFStop: Float

    static let off = LensOpticsState(kind: .off, strength: 0, apertureFStop: 2)
}

struct OpticalFilterState: Codable, Equatable {
    var diffusionKind: OpticalDiffusionKind
    var diffusionStrength: Float
    var gndStops: Float
    var gndCenterX: Float
    var gndCenterY: Float
    var gndAngleDeg: Float
    var gndWidth: Float
    var gndFlipped: Bool

    static let off = OpticalFilterState(
        diffusionKind: .off,
        diffusionStrength: 0,
        gndStops: 0,
        gndCenterX: 0.5,
        gndCenterY: 0.5,
        gndAngleDeg: 0,
        gndWidth: 0.08,
        gndFlipped: false)
}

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
    var opticalFilter: OpticalFilterState = .off
    var lensOptics: LensOpticsState = .off

    var resolvedOpticalFilter: OpticalFilterState {
        if opticalFilter.diffusionKind == .off && mistStrength > 0 {
            var fallback = opticalFilter
            fallback.diffusionKind = .blackMist
            fallback.diffusionStrength = min(max(mistStrength, 0), 1)
            return fallback
        }
        return opticalFilter
    }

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
            histRingSlotIndex: histSlot,
            frameSequenceId: frameSeq,
            shadowLiftParam: debugViewMode != 0 ? Float(bitPattern: debugViewMode) : shadowLiftParam,
            chromaTnrStrength: chromaTnrStrength,
            chromaTnrMotionThresh: chromaTnrMotionThresh,
            chromaTnrReset: chromaTnrReset,
            m6Reserved0: nightOpticsPacked)
    }

    static func makeOpticalFilterUniforms(
        state: OpticalFilterState,
        cropOriginUV: SIMD2<Float> = SIMD2<Float>(0, 0),
        cropSpanUV: SIMD2<Float> = SIMD2<Float>(1, 1),
        rotationQuadrants: UInt32 = 0,
        mirrored: Bool = false,
        displayAspect: Float = 9.0 / 16.0
    ) -> OpticalFilterUniforms {
        var uniforms = OpticalFilterUniforms()
        let strength = min(max(state.diffusionStrength, 0), 1)
        let gndStops = min(max(state.gndStops, 0), 3)
        if state.diffusionKind != .off && strength > 1e-5 {
            uniforms.diffusionType = state.diffusionKind.rawValue
            uniforms.diffusionStrength = strength
            switch state.diffusionKind {
            case .off:
                break
            case .blackMist:
                uniforms.highlightGain = 0.85
                uniforms.midWeight = 0.45
                uniforms.wideWeight = 0.55
                uniforms.midtoneScatter = 0.00
                uniforms.textureSoften = 0.14
                uniforms.shadowProtect = 0.92
                uniforms.edgeProtect = 0.62
                uniforms.chromaPreserve = 0.88
                uniforms.warmTint = 0.00
                uniforms.highlightDampK = 1.4
            case .whiteMist:
                uniforms.highlightGain = 0.75
                uniforms.midWeight = 0.25
                uniforms.wideWeight = 0.75
                uniforms.midtoneScatter = 0.16
                uniforms.textureSoften = 0.24
                uniforms.shadowProtect = 0.15
                uniforms.edgeProtect = 0.48
                uniforms.chromaPreserve = 0.42
                uniforms.warmTint = 0.00
                uniforms.highlightDampK = 1.0
            case .pearlescent:
                uniforms.highlightGain = 0.45
                uniforms.midWeight = 0.78
                uniforms.wideWeight = 0.22
                uniforms.midtoneScatter = 0.02
                uniforms.textureSoften = 0.26
                uniforms.shadowProtect = 0.82
                uniforms.edgeProtect = 0.88
                uniforms.chromaPreserve = 0.75
                uniforms.warmTint = 0.04
                uniforms.highlightDampK = 1.7
            }
        }
        uniforms.gndStops = gndStops
        if gndStops > 1e-4 {
            let plane = gndAffinePlane(
                state: state,
                cropOriginUV: cropOriginUV,
                cropSpanUV: cropSpanUV,
                rotationQuadrants: rotationQuadrants,
                mirrored: mirrored,
                displayAspect: displayAspect)
            uniforms.gndAx = plane.x
            uniforms.gndAy = plane.y
            uniforms.gndB = plane.z
        }
        return uniforms
    }

    static func makeLensOpticsUniforms(
        state: LensOpticsState,
        aspect: Float,
        rotationQuadrants: UInt32
    ) -> LensOpticsUniforms {
        var uniforms = LensOpticsUniforms()
        let strength = min(max(state.strength, 0), 1)
        uniforms.aspect = max(aspect, 1e-3)
        uniforms.apertureFStop = max(state.apertureFStop, 0.7)
        if state.kind == .off || strength <= 1e-5 {
            return uniforms
        }
        uniforms.lensType = state.kind.rawValue
        uniforms.strength = strength
        switch state.kind {
        case .off:
            break
        case .noct50:
            uniforms.sphericalGlowGain = 0.62
            uniforms.sphericalGlowKnee = 0.25
            uniforms.veilGlareGain = 0.04
            uniforms.microContrastGain = 0.10
            uniforms.vignetteK = 0.48
            uniforms.vignettePower = 2.0
            uniforms.lateralCA = 0.0012
            uniforms.opticalTintR = 1.03
            uniforms.opticalTintG = 0.99
            uniforms.opticalTintB = 1.04
            uniforms.apertureFStop = state.apertureFStop > 0 ? state.apertureFStop : 0.95
        case .classic35:
            uniforms.sphericalGlowGain = 0.18
            uniforms.sphericalGlowKnee = 0.38
            uniforms.microContrastGain = 0.28
            uniforms.vignetteK = 0.24
            uniforms.vignettePower = 1.8
            uniforms.lateralCA = 0.0006
            uniforms.swirlStrength = 0.0018
            uniforms.swirlHighlightBoost = 0.5
            uniforms.opticalTintR = 1
            uniforms.opticalTintG = 1
            uniforms.opticalTintB = 1
        case .anamorphic40:
            uniforms.sphericalGlowGain = 0.16
            uniforms.sphericalGlowKnee = 0.40
            uniforms.veilGlareGain = 0.10
            uniforms.microContrastGain = 0.06
            uniforms.vignetteK = 0.32
            uniforms.vignettePower = 2.0
            uniforms.lateralCA = 0.0018
            uniforms.streakGain = 0.78
            uniforms.streakThreshold = 0.72
            uniforms.streakAttenuation = 0.94
            uniforms.opticalTintR = 0.42
            uniforms.opticalTintG = 0.88
            uniforms.opticalTintB = 1.55
        case .helios58:
            uniforms.sphericalGlowGain = 0.22
            uniforms.sphericalGlowKnee = 0.35
            uniforms.veilGlareGain = 0.14
            uniforms.microContrastGain = -0.04
            uniforms.vignetteK = 0.58
            uniforms.vignettePower = 2.2
            uniforms.lateralCA = 0.0038
            uniforms.swirlStrength = 0.0085
            uniforms.swirlHighlightBoost = 2.4
            uniforms.opticalTintR = 1.08
            uniforms.opticalTintG = 1.00
            uniforms.opticalTintB = 0.88
        }
        let quad = rotationQuadrants & 3
        if quad == 1 || quad == 3 {
            uniforms.flags |= 1
        }
        return uniforms
    }

    private static func mapShaderUVToDisplay(
        _ uv: SIMD2<Float>,
        cropOriginUV: SIMD2<Float>,
        cropSpanUV: SIMD2<Float>,
        rotationQuadrants: UInt32,
        mirrored: Bool
    ) -> SIMD2<Float> {
        let span = SIMD2<Float>(max(cropSpanUV.x, 1e-6), max(cropSpanUV.y, 1e-6))
        var p = (uv - cropOriginUV) / span
        switch rotationQuadrants & 3 {
        case 1: p = SIMD2(1 - p.y, p.x)
        case 2: p = SIMD2(1 - p.x, 1 - p.y)
        case 3: p = SIMD2(p.y, 1 - p.x)
        default: break
        }
        if mirrored || (rotationQuadrants & 4) != 0 {
            p.x = 1 - p.x
        }
        return p
    }

    private static func isotropicDisplay(_ p: SIMD2<Float>, aspect: Float) -> SIMD2<Float> {
        let a = max(aspect, 1e-6)
        if a >= 1 {
            return SIMD2(p.x * a, p.y)
        }
        return SIMD2(p.x, p.y / a)
    }

    private static func gndPlaneValue(
        uv: SIMD2<Float>,
        state: OpticalFilterState,
        cropOriginUV: SIMD2<Float>,
        cropSpanUV: SIMD2<Float>,
        rotationQuadrants: UInt32,
        mirrored: Bool,
        displayAspect: Float
    ) -> Float {
        let pDisp = mapShaderUVToDisplay(
            uv,
            cropOriginUV: cropOriginUV,
            cropSpanUV: cropSpanUV,
            rotationQuadrants: rotationQuadrants,
            mirrored: mirrored)
        let pIso = isotropicDisplay(pDisp, aspect: displayAspect)
        let centerIso = isotropicDisplay(
            SIMD2(state.gndCenterX, state.gndCenterY),
            aspect: displayAspect)
        let theta = state.gndAngleDeg * Float.pi / 180
        var normal = SIMD2(sin(theta), -cos(theta))
        if state.gndFlipped {
            normal = -normal
        }
        let width = min(max(state.gndWidth, 0.02), 1)
        return simd_dot(pIso - centerIso, normal) / width
    }

    private static func gndAffinePlane(
        state: OpticalFilterState,
        cropOriginUV: SIMD2<Float>,
        cropSpanUV: SIMD2<Float>,
        rotationQuadrants: UInt32,
        mirrored: Bool,
        displayAspect: Float
    ) -> SIMD3<Float> {
        let s00 = gndPlaneValue(
            uv: SIMD2(0, 0), state: state, cropOriginUV: cropOriginUV, cropSpanUV: cropSpanUV,
            rotationQuadrants: rotationQuadrants, mirrored: mirrored, displayAspect: displayAspect)
        let s10 = gndPlaneValue(
            uv: SIMD2(1, 0), state: state, cropOriginUV: cropOriginUV, cropSpanUV: cropSpanUV,
            rotationQuadrants: rotationQuadrants, mirrored: mirrored, displayAspect: displayAspect)
        let s01 = gndPlaneValue(
            uv: SIMD2(0, 1), state: state, cropOriginUV: cropOriginUV, cropSpanUV: cropSpanUV,
            rotationQuadrants: rotationQuadrants, mirrored: mirrored, displayAspect: displayAspect)
        return SIMD3(s10 - s00, s01 - s00, s00)
    }
}
