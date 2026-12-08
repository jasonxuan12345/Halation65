import Foundation
import simd

struct AEFaceBox: Sendable, Equatable {
    let id: Int
    let x: Double, y: Double, width: Double, height: Double

    var area: Double { max(0, width) * max(0, height) }
    var centerX: Double { x + width * 0.5 }
    var centerY: Double { y + height * 0.5 }
}

struct AEMatrixMeter: Sendable {
    struct Result: Sendable {
        let matrixLogY: Double
        let faceLogY: Double?
        let faceWeight: Double
        let trackedFaceID: Int?
    }

    static let gridWidth = 32
    static let gridHeight = 18

    static func evaluate(grid: [SIMD4<Float>], faces: [AEFaceBox] = [], trackedFaceID: Int? = nil,
                         facePriorityEnabled: Bool = true) -> Result? {
        guard grid.count == gridWidth * gridHeight else { return nil }

        struct Cell { let x: Int, y: Int, logY: Double, w: Double }
        var valid: [Cell] = []
        valid.reserveCapacity(grid.count)

        for y in 0..<gridHeight {
            for x in 0..<gridWidth {
                let cell = grid[y * gridWidth + x]
                let r = Double(cell.x), g = Double(cell.y), b = Double(cell.z)
                guard r.isFinite, g.isFinite, b.isFinite else { continue }
                let yLuma = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
                guard yLuma > 1e-6 else { continue }
                valid.append(Cell(x: x, y: y, logY: log2(yLuma), w: Double(cell.w)))
            }
        }
        guard valid.count >= 32 else { return nil }

        let sortedLogY = valid.map(\.logY).sorted()
        let medLogY = sortedLogY[sortedLogY.count / 2]

        var sumWLogY = 0.0, sumW = 0.0
        for cell in valid {
            let u = (Double(cell.x) + 0.5) / Double(gridWidth)
            let v = (Double(cell.y) + 0.5) / Double(gridHeight)
            let dx = (u - 0.5) / 0.36, dy = (v - 0.5) / 0.36
            let wCenter = 0.20 + 0.80 * exp(-0.5 * (dx * dx + dy * dy))
            let outlierDist = max(0.0, abs(cell.logY - medLogY) - 2.2)
            let wOutlier = exp(-outlierDist * 1.2)
            let wClip = cell.w >= 0.98 ? 0.25 : 1.0
            let w = wCenter * wOutlier * wClip
            sumWLogY += w * cell.logY
            sumW += w
        }
        let matrixLogY = sumWLogY / max(sumW, 1e-9)

        guard facePriorityEnabled, !faces.isEmpty else {
            return Result(matrixLogY: matrixLogY, faceLogY: nil, faceWeight: 0, trackedFaceID: nil)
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
            return Result(matrixLogY: matrixLogY, faceLogY: nil, faceWeight: 0, trackedFaceID: nil)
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
        return Result(matrixLogY: matrixLogY, faceLogY: faceLogY, faceWeight: faceWeight, trackedFaceID: primary.id)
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