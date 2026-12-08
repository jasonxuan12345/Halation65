import Foundation
import simd

/// Host-testable cinema AWB: grayness-index residual illuminant + Planckian Duv + partial adaptation.
struct CinemaAWBEstimator: Sendable {
    static let d65CCT = 6504.0
    static let d65Mired = 1_000_000.0 / 6504.0
    static let d65Duv = 0.0032
    static let gridWidth = 32
    static let gridHeight = 18

    struct Residual: Sendable {
        let r, g, b, deltaMired, deltaDuv, confidence: Double
        let grayCellCount: Int
    }

    static func uvFromLinearRec709(r: Double, g: Double, b: Double) -> (u: Double, v: Double) {
        let x = 0.4124564 * r + 0.3575761 * g + 0.1804375 * b
        let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
        let z = 0.0193339 * r + 0.1191920 * g + 0.9503041 * b
        let denom = x + 15.0 * y + 3.0 * z
        guard denom > 1e-12 else { return (0, 0) }
        return (4.0 * x / denom, 6.0 * y / denom)
    }

    static func planckianUV(cct: Double) -> (u: Double, v: Double) {
        let t = max(1, cct)
        let u0 = (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * t * t)
            / (1.0 + 8.42420235e-4 * t + 7.08145163e-7 * t * t)
        let v0 = (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * t * t)
            / (1.0 - 2.89741816e-5 * t + 1.61456053e-7 * t * t)
        return (u0, v0)
    }

    static func cctAndDuv(u: Double, v: Double) -> (cct: Double, duv: Double) {
        let mMin = 66.67, mMax = 500.0
        func cost(_ mired: Double) -> Double {
            let t = 1_000_000.0 / mired
            let p = planckianUV(cct: t)
            let du = u - p.u, dv = v - p.v
            return du * du + dv * dv
        }
        var bestM = 153.75
        var bestC = Double.infinity
        for i in 0..<24 {
            let m = mMin + (mMax - mMin) * Double(i) / 23.0
            let c = cost(m)
            if c < bestC { bestC = c; bestM = m }
        }
        var lo = max(mMin, bestM - (mMax - mMin) / 23.0)
        var hi = min(mMax, bestM + (mMax - mMin) / 23.0)
        let phi = (sqrt(5) - 1) / 2
        for _ in 0..<12 {
            let m1 = hi - (hi - lo) * phi
            let m2 = lo + (hi - lo) * phi
            if cost(m1) < cost(m2) { hi = m2 } else { lo = m1 }
        }
        let mired = (lo + hi) * 0.5
        let cct = 1_000_000.0 / mired
        let p0 = planckianUV(cct: cct)
        let tPlus = planckianUV(cct: cct + 10)
        let tMinus = planckianUV(cct: cct - 10)
        let tx = tPlus.u - tMinus.u, ty = tPlus.v - tMinus.v
        let tLen = hypot(tx, ty)
        let nx = ty / max(tLen, 1e-12), ny = -tx / max(tLen, 1e-12)
        let duv = (u - p0.u) * nx + (v - p0.v) * ny
        return (cct, duv)
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    static func estimateResidual(grid: [SIMD4<Float>]) -> Residual? {
        guard grid.count == gridWidth * gridHeight else { return nil }
        let n = gridWidth * gridHeight
        var logR = [Double](repeating: 0, count: n)
        var logG = [Double](repeating: 0, count: n)
        var logB = [Double](repeating: 0, count: n)
        var valid = [Bool](repeating: false, count: n)

        for y in 0..<gridHeight {
            for x in 0..<gridWidth {
                let i = y * gridWidth + x
                let cell = grid[i]
                let r = Double(cell.x), g = Double(cell.y), b = Double(cell.z), w = Double(cell.w)
                guard r.isFinite, g.isFinite, b.isFinite, w.isFinite else { continue }
                guard w > 0.05, w < 0.95, r + g + b > 1e-4 else { continue }
                let yL = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
                guard yL > 0.004 else { continue }
                logR[i] = log(max(r, 1e-5)); logG[i] = log(max(g, 1e-5)); logB[i] = log(max(b, 1e-5))
                valid[i] = true
            }
        }

        struct Candidate { var x, y: Int; var gi: Double }
        var candidates = [Candidate]()
        for y in 1..<(gridHeight - 1) {
            for x in 1..<(gridWidth - 1) {
                let i = y * gridWidth + x
                guard valid[i] else { continue }
                let cell = grid[i]
                let uv = uvFromLinearRec709(r: Double(cell.x), g: Double(cell.y), b: Double(cell.z))
                let (cctC, duvC) = cctAndDuv(u: uv.u, v: uv.v)
                guard abs(duvC - d65Duv) <= 0.024,
                      abs(1e6 / cctC - d65Mired) <= 140.0 else { continue }

                func grad(_ logs: [Double], _ xi: Int, _ yi: Int) -> Double {
                    let j = yi * gridWidth + xi
                    let neighbors = [(xi - 1, yi), (xi + 1, yi), (xi, yi - 1), (xi, yi + 1)]
                    var sum = 0.0, count = 0
                    for (nx, ny) in neighbors {
                        let ni = ny * gridWidth + nx
                        guard valid[ni] else { continue }
                        sum += abs(logs[ni] - logs[j])
                        count += 1
                    }
                    guard count > 0 else { return 0.0 }
                    return sum / Double(count)
                }
                let dR = grad(logR, x, y), dG = grad(logG, x, y), dB = grad(logB, x, y)
                let dMean = (dR + dG + dB) / 3.0
                let giEdge = sqrt(((dR - dMean) * (dR - dMean) + (dG - dMean) * (dG - dMean)
                    + (dB - dMean) * (dB - dMean)) / 3.0) / (dMean + 0.015)
                let giDuv = abs(duvC - d65Duv) / 0.015
                let gi = 0.6 * giEdge + 0.4 * giDuv
                candidates.append(Candidate(x: x, y: y, gi: gi))
            }
        }
        guard candidates.count >= 12 else { return nil }
        candidates.sort { $0.gi < $1.gi }
        let keep = max(12, candidates.count * 15 / 100)
        let selected = candidates.prefix(keep)

        var sumR = 0.0, sumG = 0.0, sumB = 0.0, totalW = 0.0
        for c in selected {
            let cell = grid[c.y * gridWidth + c.x]
            let gi = c.gi
            let w = exp(-gi * 2.0)
                * smoothstep(0.05, 0.25, Double(cell.w))
                * (1.0 - smoothstep(0.84, 0.95, Double(cell.w)))
            sumR += Double(cell.x) * w; sumG += Double(cell.y) * w; sumB += Double(cell.z) * w
            totalW += w
        }
        guard totalW > 1e-9, sumG > 1e-9 else { return nil }
        let rRes = sumR / totalW, gRes = sumG / totalW, bRes = sumB / totalW
        let normR = rRes / gRes, normB = bRes / gRes
        let uvRes = uvFromLinearRec709(r: normR, g: 1.0, b: normB)
        let (cctRes, duvRes) = cctAndDuv(u: uvRes.u, v: uvRes.v)
        let deltaMired = (1_000_000.0 / cctRes) - d65Mired
        let deltaDuv = duvRes - d65Duv
        let confidence = min(1.0, Double(selected.count) / 48.0)
        return Residual(r: normR, g: 1.0, b: normB, deltaMired: deltaMired, deltaDuv: deltaDuv,
                        confidence: confidence, grayCellCount: selected.count)
    }

    static func step(currentTemp: Double, currentTint: Double, residual: Residual,
                     sceneEV100: Double?) -> (temperature: Double, tint: Double, applied: Bool) {
        let clampedTemp = min(9500, max(2200, currentTemp))
        let mCurr = 1_000_000.0 / clampedTemp
        let mTrue = min(1_000_000.0 / 2300.0, max(1_000_000.0 / 9000.0, mCurr + residual.deltaMired))
        let tTrue = 1_000_000.0 / mTrue

        let evWeight = sceneEV100.map { 1.0 - smoothstep(0, 1, ($0 - 7.0) / 2.0) } ?? 0.0
        let m5000 = 200.0
        let mTarget: Double
        if mTrue > m5000 && evWeight > 0 {
            mTarget = mTrue - 0.18 * (mTrue - m5000) * evWeight
        } else {
            mTarget = mTrue
        }

        let kTint = 3000.0
        let rawTintTarget = currentTint + kTint * residual.deltaDuv
        let tintTarget: Double
        if tTrue < 5000.0 && evWeight > 0.25 {
            tintTarget = min(24.0, max(-4.0, rawTintTarget))
        } else {
            tintTarget = min(12.0, max(-8.0, rawTintTarget))
        }

        let dM = mTarget - mCurr, dT = tintTarget - currentTint
        if abs(dM) < 3.0 && abs(dT) < 1.2 {
            return (currentTemp, currentTint, false)
        }
        let alpha = min(0.35, max(0.10, 0.28 * residual.confidence))
        let stepM = min(18.0, max(-18.0, dM * alpha))
        let stepTint = min(4.0, max(-4.0, dT * alpha))
        let nextTemp = min(9000.0, max(2300.0, 1_000_000.0 / (mCurr + stepM)))
        let nextTint = min(28.0, max(-12.0, currentTint + stepTint))
        return (nextTemp, nextTint, true)
    }
}