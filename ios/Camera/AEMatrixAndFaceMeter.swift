import Foundation
import simd

struct FaceSkinTelemetry: Sendable, Equatable {
    var isValid: Bool = false
    var hasValidChroma: Bool = false
    var areaRatio: Float = 0
    var confidence: Float = 0
    var skinP75LinY: Float = 0
    var skinP95LinY: Float = 0
    var meanLogRG: Float = 0
    var meanLogBG: Float = 0
}

struct AEFaceBox: Sendable, Equatable {
    let id: Int
    let x: Double, y: Double, width: Double, height: Double

    var area: Double { max(0, width) * max(0, height) }
    var centerX: Double { x + width * 0.5 }
    var centerY: Double { y + height * 0.5 }
}

private struct AEMatrixCell {
    let x: Int, y: Int, logY: Double, w: Double
    let r: Float, g: Float, b: Float, linearY: Float
}

struct AEMatrixMeter: Sendable {
    struct Result: Sendable {
        let matrixLogY: Double
        let faceLogY: Double?
        let faceWeight: Double
        let trackedFaceID: Int?
        let faceSkin: FaceSkinTelemetry
        var highKeyBrightCoverage: Double = 0
        var highKeyNeutralRatio: Double = 0
    }

    static let gridWidth = 32
    static let gridHeight = 18

    static func evaluate(grid: [SIMD4<Float>], faces: [AEFaceBox] = [], trackedFaceID: Int? = nil,
                         facePriorityEnabled: Bool = true) -> Result? {
        guard grid.count == gridWidth * gridHeight else { return nil }

        var valid: [AEMatrixCell] = []
        valid.reserveCapacity(grid.count)

        for y in 0..<gridHeight {
            for x in 0..<gridWidth {
                let cell = grid[y * gridWidth + x]
                let r = cell.x, g = cell.y, b = cell.z
                guard r.isFinite, g.isFinite, b.isFinite else { continue }
                let yLuma = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
                guard yLuma > 1e-6 else { continue }
                valid.append(AEMatrixCell(x: x, y: y, logY: log2(Double(yLuma)), w: Double(cell.w),
                                          r: r, g: g, b: b, linearY: yLuma))
            }
        }
        guard valid.count >= 32 else { return nil }

        let sortedLogY = valid.map(\.logY).sorted()
        let medLogY = sortedLogY[sortedLogY.count / 2]
        let brightCellRatio = Double(valid.filter { $0.logY > medLogY + 2.2 }.count) / Double(valid.count)
        let brightExempt = brightCellRatio > 0.08

        var sumWLogY = 0.0, sumW = 0.0
        for cell in valid {
            let u = (Double(cell.x) + 0.5) / Double(gridWidth)
            let v = (Double(cell.y) + 0.5) / Double(gridHeight)
            let dx = (u - 0.5) / 0.36, dy = (v - 0.5) / 0.36
            let wCenter = 0.20 + 0.80 * exp(-0.5 * (dx * dx + dy * dy))
            let outlierDist = max(0.0, abs(cell.logY - medLogY) - 2.2)
            let wOutlier = brightExempt && cell.logY > medLogY + 2.2 ? 1.0 : exp(-outlierDist * 1.2)
            let wClip = cell.w >= 0.98 ? 0.25 : 1.0
            let w = wCenter * wOutlier * wClip
            sumWLogY += w * cell.logY
            sumW += w
        }
        let matrixLogY = sumWLogY / max(sumW, 1e-9)
        let highKey = highKeyMatrixStats(valid: valid)
        let invalidSkin = FaceSkinTelemetry()

        guard facePriorityEnabled, !faces.isEmpty else {
            return Result(matrixLogY: matrixLogY, faceLogY: nil, faceWeight: 0, trackedFaceID: nil, faceSkin: invalidSkin,
                          highKeyBrightCoverage: highKey.coverage, highKeyNeutralRatio: highKey.neutral)
        }

        let eligible = faces.filter {
            $0.area >= 0.008 && $0.x.isFinite && $0.y.isFinite && $0.width.isFinite && $0.height.isFinite
        }
        guard let primary = eligible.max(by: { lhs, rhs in
            let dl = hypot(lhs.centerX - 0.5, lhs.centerY - 0.5)
            let dr = hypot(rhs.centerX - 0.5, rhs.centerY - 0.5)
            let sl = sqrt(lhs.area) * (0.6 + 0.4 * exp(-2.0 * dl * dl)) * (lhs.id == trackedFaceID ? 1.15 : 1.0)
            let sr = sqrt(rhs.area) * (0.6 + 0.4 * exp(-2.0 * dr * dr)) * (rhs.id == trackedFaceID ? 1.15 : 1.0)
            return sl < sr
        }) else {
            return Result(matrixLogY: matrixLogY, faceLogY: nil, faceWeight: 0, trackedFaceID: nil, faceSkin: invalidSkin,
                          highKeyBrightCoverage: highKey.coverage, highKeyNeutralRatio: highKey.neutral)
        }

        func averageLogY(in rect: (x: Double, y: Double, w: Double, h: Double)) -> Double? {
            var total = 0.0, count = 0.0
            for cell in valid {
                let u = (Double(cell.x) + 0.5) / Double(gridWidth)
                let v = (Double(cell.y) + 0.5) / Double(gridHeight)
                guard u >= rect.x, u <= rect.x + rect.w, v >= rect.y, v <= rect.y + rect.h else { continue }
                total += cell.logY; count += 1
            }
            guard count >= 2 else { return nil }
            return total / count
        }

        let inset = (x: primary.x + 0.15 * primary.width, y: primary.y + 0.15 * primary.height,
                     w: 0.70 * primary.width, h: 0.70 * primary.height)
        let faceLogY: Double
        if let insetAvg = averageLogY(in: inset) {
            faceLogY = insetAvg
        } else if let fullAvg = averageLogY(in: (primary.x, primary.y, primary.width, primary.height)) {
            faceLogY = fullAvg
        } else {
            let cx = primary.centerX, cy = primary.centerY
            let nearest = valid.min(by: {
                let u0 = (Double($0.x) + 0.5) / Double(gridWidth)
                let v0 = (Double($0.y) + 0.5) / Double(gridHeight)
                let u1 = (Double($1.x) + 0.5) / Double(gridWidth)
                let v1 = (Double($1.y) + 0.5) / Double(gridHeight)
                return hypot(u0 - cx, v0 - cy) < hypot(u1 - cx, v1 - cy)
            })
            faceLogY = nearest?.logY ?? matrixLogY
        }

        let t = min(1.0, max(0.0, (primary.area - 0.008) / (0.06 - 0.008)))
        let smooth = t * t * (3 - 2 * t)
        let faceWeight = 0.35 + 0.43 * smooth
        let faceSkin = extractFaceSkinTelemetry(face: primary, valid: valid)
        return Result(matrixLogY: matrixLogY, faceLogY: faceLogY, faceWeight: faceWeight,
                      trackedFaceID: primary.id, faceSkin: faceSkin,
                      highKeyBrightCoverage: highKey.coverage, highKeyNeutralRatio: highKey.neutral)
    }

    private static func highKeyMatrixStats(valid: [AEMatrixCell]) -> (coverage: Double, neutral: Double) {
        let ys = valid.map { Double($0.linearY) }.sorted()
        let p95Idx = min(ys.count - 1, Int(Double(ys.count - 1) * 0.95))
        let p95CellY = ys[p95Idx]
        let brightThreshold = p95CellY * exp2(-1.5)
        var brightCount = 0
        var neutralCount = 0
        for cell in valid {
            guard Double(cell.linearY) >= brightThreshold else { continue }
            brightCount += 1
            let mx = max(max(cell.r, cell.g), cell.b)
            let mn = min(min(cell.r, cell.g), cell.b)
            let sat = Double(mx - mn) / max(Double(mx), 1e-6)
            if sat <= 0.30 { neutralCount += 1 }
        }
        guard brightCount > 0 else { return (0, 0) }
        return (Double(brightCount) / Double(valid.count), Double(neutralCount) / Double(brightCount))
    }

    private static func extractFaceSkinTelemetry(face: AEFaceBox, valid: [AEMatrixCell]) -> FaceSkinTelemetry {
        let rx = Float(0.35 * face.width), ry = Float(0.35 * face.height)
        guard rx > 1e-4, ry > 1e-4 else { return FaceSkinTelemetry() }
        let cx = Float(face.centerX), cy = Float(face.centerY)

        struct SkinSample { var y: Float; var logRG: Float; var logBG: Float }
        var skin: [SkinSample] = []
        var fallback: [Float] = []
        for cell in valid {
            let u = (Float(cell.x) + 0.5) / Float(gridWidth)
            let v = (Float(cell.y) + 0.5) / Float(gridHeight)
            let dx = (u - cx) / rx, dy = (v - cy) / ry
            guard dx * dx + dy * dy <= 1 else { continue }
            guard cell.linearY > 0.008, cell.linearY < 3.5, cell.g > 1e-4 else { continue }
            let logRG = logf(max(cell.r, 1e-4) / cell.g)
            let logBG = logf(max(cell.b, 1e-4) / cell.g)
            let logU = logRG, logV = logBG
            let chromaOK = (logU >= 0.12 && logU <= 1.25) && (logV >= -0.95 && logV <= -0.02) && ((logU + 0.85 * logV) >= 0.02)
            if chromaOK {
                skin.append(SkinSample(y: cell.linearY, logRG: logRG, logBG: logBG))
            } else {
                fallback.append(cell.linearY)
            }
        }

        var telemetry = FaceSkinTelemetry()
        telemetry.areaRatio = Float(face.area)
        let sampleYs: [Float]
        let usedChromaSkin: Bool
        if skin.count >= 2 {
            sampleYs = skin.map(\.y)
            telemetry.hasValidChroma = true
            usedChromaSkin = true
            telemetry.meanLogRG = skin.map(\.logRG).reduce(0, +) / Float(skin.count)
            telemetry.meanLogBG = skin.map(\.logBG).reduce(0, +) / Float(skin.count)
        } else if fallback.count >= 2 {
            usedChromaSkin = false
            let sorted = fallback.sorted()
            let cut = max(1, Int(Float(sorted.count) * 0.35))
            sampleYs = Array(sorted.dropFirst(cut))
            telemetry.hasValidChroma = false
        } else {
            return telemetry
        }
        guard sampleYs.count >= 1 else { return telemetry }
        let ordered = sampleYs.sorted()
        let p75 = ordered[Int(Float(ordered.count - 1) * 0.75)]
        let p95 = ordered[Int(Float(ordered.count - 1) * 0.95)]
        telemetry.skinP75LinY = p75
        telemetry.skinP95LinY = p95
        if usedChromaSkin {
            telemetry.confidence = min(1, Float(skin.count) / 6) * min(1, Float(ordered.count) / 4)
        } else {
            telemetry.confidence = min(1, Float(ordered.count) / 4) * 0.5
        }
        telemetry.isValid = ordered.count >= 2
        return telemetry
    }
}

struct AEFaceTracker: Sendable {
    private(set) var trackedFaceID: Int?
    private(set) var effectiveWeight: Double = 0
    private(set) var smoothedFaceLogY: Double?
    private var lastFaceSeenAt: Double?
    private var lastUpdateAt: Double?

    mutating func reset() {
        trackedFaceID = nil
        effectiveWeight = 0
        smoothedFaceLogY = nil
        lastFaceSeenAt = nil
        lastUpdateAt = nil
    }

    mutating func update(faceLogY: Double?, rawWeight: Double, faceID: Int?, now: Double)
        -> (faceLogY: Double?, weight: Double, justAcquired: Bool) {
        let dt = lastUpdateAt.map { min(0.5, max(0.0, now - $0)) } ?? (1.0 / 30.0)
        lastUpdateAt = now

        if let faceLogY, rawWeight > 0, faceLogY.isFinite {
            let justAcquired = effectiveWeight < 0.05 && rawWeight >= 0.30
            trackedFaceID = faceID
            lastFaceSeenAt = now
            let alphaW = 1 - exp(-dt / 0.30)
            effectiveWeight += (rawWeight - effectiveWeight) * alphaW
            if let smoothed = smoothedFaceLogY {
                let alphaY = 1 - exp(-dt / 0.15)
                smoothedFaceLogY = smoothed + (faceLogY - smoothed) * alphaY
            } else {
                smoothedFaceLogY = faceLogY
            }
            return (smoothedFaceLogY, effectiveWeight, justAcquired)
        }

        if let lastFaceSeenAt, now - lastFaceSeenAt < 0.6 {
            return (smoothedFaceLogY, effectiveWeight, false)
        }

        if effectiveWeight > 0.02 {
            let alpha = 1 - exp(-dt / 0.45)
            effectiveWeight *= (1 - alpha)
        }
        if effectiveWeight < 0.02 {
            effectiveWeight = 0
            smoothedFaceLogY = nil
            trackedFaceID = nil
        }
        return (smoothedFaceLogY, effectiveWeight, false)
    }
}

struct AEHysteresisGate: Sendable {
    private(set) var engaged = false
    private var driftStartTime: Double?

    mutating func reset() { engaged = false; driftStartTime = nil }
    mutating func forceEngage() { engaged = true; driftStartTime = nil }

    mutating func shouldAdjust(errorEV: Double, now: Double, recording: Bool) -> Bool {
        let absErr = abs(errorEV)
        let entry = recording ? 0.22 : 0.16
        let exit = recording ? 0.04 : 0.035
        let sustainedMin = 0.10
        let sustainedDuration = 1.2

        if engaged {
            if absErr < exit { engaged = false; driftStartTime = nil; return false }
            return true
        }
        if absErr >= entry { engaged = true; driftStartTime = nil; return true }
        if absErr >= sustainedMin {
            if driftStartTime == nil { driftStartTime = now }
            if let start = driftStartTime, now - start >= sustainedDuration {
                engaged = true; driftStartTime = nil; return true
            }
        } else {
            driftStartTime = nil
        }
        return false
    }
}

struct DampedAEController: Sendable {
    var wakeThresholdEV: Float = 0.14
    var lockThresholdEV: Float = 0.06
    var cutThresholdEV: Float = 2.00
    var tauNormal: Float = 0.50
    var tauFast: Float = 0.15
    var maxRateEVPerSec: Float = 3.00

    private var isTracking = false
    private var currentAppliedEV: Float = 0

    mutating func forceWake() { isTracking = true }

    mutating func reset(toEV ev: Float) {
        currentAppliedEV = ev
        isTracking = false
    }

    mutating func step(targetEV: Float, dt: Float, recording: Bool = false) -> (appliedEV: Float, didChange: Bool) {
        let safeDt = max(min(dt, 0.1), 1.0 / 120.0)
        let err = targetEV - currentAppliedEV
        let absErr = abs(err)
        let wake = recording ? max(wakeThresholdEV, 0.28) : wakeThresholdEV
        let lock = recording ? max(lockThresholdEV, 0.10) : lockThresholdEV
        if !isTracking {
            guard absErr > wake else { return (currentAppliedEV, false) }
            isTracking = true
        } else if absErr < lock {
            isTracking = false
            return (currentAppliedEV, false)
        }
        let fast = absErr > cutThresholdEV
        let tau = fast ? (recording ? 0.35 : tauFast) : (recording ? 1.35 : tauNormal)
        let alpha = 1 - exp(-safeDt / max(tau, 1e-3))
        var delta = err * alpha
        let rate: Float = recording ? 0.85 : 1.80
        let fastScale: Float = fast ? 2.5 : 1.0
        let maxStep = rate * safeDt * fastScale
        delta = min(max(delta, -maxStep), maxStep)
        currentAppliedEV += delta
        return (currentAppliedEV, abs(delta) > 1e-4)
    }
}