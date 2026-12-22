import Foundation
import simd

/// Host-testable cinema AWB: Pro 三源贝叶斯融合（灰点 / 人脸轨迹 / 色域凸包）+ 单调留暖 + Planckian Duv.
enum CinemaAWBWarmProfile: String, Codable, Equatable, Sendable {
    case standard = "AWB"
    case warm = "AWBw"
    case cool = "AWBc"
}

struct CinemaAWBEstimator: Sendable {
    static let d65CCT = 6504.0
    static let d65Mired = 1_000_000.0 / 6504.0
    static let d65Duv = 0.0032
    static let gridWidth = 32
    static let gridHeight = 18
    static let kLogRBToMiredScale = 160.0
    static let kDuvToTintScale = 3000.0

    struct CinemaAWBState: Sendable {
        var smoothedTargetMired: Double = d65Mired
        var smoothedTargetTint: Double = 0
        var smoothedRetainedWarmMired: Double = 0.0
        var initialized: Bool = false
    }

    struct Residual: Sendable {
        let r, g, b, deltaMired, deltaDuv, confidence: Double
        let grayCellCount: Int
        let keepWarmRatio: Double
    }

    private struct AnalyzedCell {
        var linearY: Double
        var u: Double, v: Double
        var deltaMired: Double
        var deltaDuv: Double
        var wGi: Double
        var inTopGray: Bool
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

    /// v3.1 Pro 单调留暖比率（手册 4.1 #6）；`rawCCT` 为融合后估计色温。
    static func keepWarmRatio(estimatedRawCCT: Double, sceneEV100: Double,
                              profile: CinemaAWBWarmProfile = .standard) -> Double {
        let wWarmCCT = 1.0 - smoothstep(3400.0, 5200.0, estimatedRawCCT)
        switch profile {
        case .cool: return 0.0
        case .warm: return wWarmCCT * 0.50
        case .standard:
            let tSunsetEV = smoothstep(8.2, 10.2, sceneEV100)
            return wWarmCCT * (0.26 + (0.50 - 0.26) * tSunsetEV)
        }
    }

    private static func analyzeCells(grid: [SIMD4<Float>]) -> [AnalyzedCell]? {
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

        struct RawCell {
            var linearY, u, v, deltaMired, deltaDuv, gi, w: Double
        }
        var raw = [RawCell]()
        raw.reserveCapacity(n / 4)

        for y in 1..<(gridHeight - 1) {
            for x in 1..<(gridWidth - 1) {
                let i = y * gridWidth + x
                guard valid[i] else { continue }
                let cell = grid[i]
                let r = Double(cell.x), g = Double(cell.y), b = Double(cell.z)
                let uv = uvFromLinearRec709(r: r, g: g, b: b)
                let (cctC, duvC) = cctAndDuv(u: uv.u, v: uv.v)
                let duvGate = abs(duvC - d65Duv) <= 0.024 && abs(1e6 / cctC - d65Mired) <= 140.0
                func grad(_ logs: [Double], _ xi: Int, _ yi: Int) -> Double {
                    let j = yi * gridWidth + xi
                    var sum = 0.0, count = 0
                    for (nx, ny) in [(xi - 1, yi), (xi + 1, yi), (xi, yi - 1), (xi, yi + 1)] {
                        let ni = ny * gridWidth + nx
                        guard valid[ni] else { continue }
                        sum += abs(logs[ni] - logs[j])
                        count += 1
                    }
                    return count > 0 ? sum / Double(count) : 0
                }
                let dMean = (grad(logR, x, y) + grad(logG, x, y) + grad(logB, x, y)) / 3.0
                let dR = grad(logR, x, y), dG = grad(logG, x, y), dB = grad(logB, x, y)
                let giEdge = sqrt(((dR - dMean) * (dR - dMean) + (dG - dMean) * (dG - dMean)
                    + (dB - dMean) * (dB - dMean)) / 3.0) / (dMean + 0.015)
                let giDuv = abs(duvC - d65Duv) / 0.015
                let gi = 0.6 * giEdge + 0.4 * giDuv
                guard duvGate else { continue }
                let u = log(max(r, 1e-4) / max(g, 1e-4))
                let v = log(max(b, 1e-4) / max(g, 1e-4))
                let linearY = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
                let normR = r / max(g, 1e-5), normB = b / max(g, 1e-5)
                let uvRes = uvFromLinearRec709(r: normR, g: 1.0, b: normB)
                let (cctRes, duvRes) = cctAndDuv(u: uvRes.u, v: uvRes.v)
                raw.append(RawCell(linearY: linearY, u: u, v: v,
                    deltaMired: (1_000_000.0 / cctRes) - d65Mired, deltaDuv: duvRes - d65Duv,
                    gi: gi, w: Double(cell.w)))
            }
        }
        let sortedGi = raw.map(\.gi).sorted()
        let giCut = sortedGi.isEmpty ? 0 : sortedGi[max(0, raw.count * 85 / 100 - 1)]
        return raw.map { item in
            AnalyzedCell(linearY: item.linearY, u: item.u, v: item.v,
                         deltaMired: item.deltaMired, deltaDuv: item.deltaDuv,
                         wGi: exp(-item.gi * 2.0) * smoothstep(0.05, 0.25, item.w) * (1.0 - smoothstep(0.84, 0.95, item.w)),
                         inTopGray: item.gi <= giCut)
        }
    }

    static func fuse(grid: [SIMD4<Float>], faceSkin: FaceSkinTelemetry, smoothedFaceWeight: Float,
                     currentTemp: Double, currentTint: Double, sceneEV100: Double?,
                     awbTemporalAlpha: Double = 0.28,
                     profile: CinemaAWBWarmProfile = .standard,
                     state: inout CinemaAWBState) -> (temperature: Double, tint: Double, applied: Bool)? {
        guard let cells = analyzeCells(grid: grid) else { return nil }
        let baseMired = 1_000_000.0 / min(9500, max(2200, currentTemp))
        let baseTint = currentTint

        var grayMiredSum = 0.0, grayDuvSum = 0.0, grayWeightSum = 0.0
        var tintDuvSum = 0.0, tintWeightSum = 0.0
        var sceneMeanU = 0.0, sceneMeanV = 0.0, lumaSumAll = 1e-5
        var sceneCells = 0

        for cell in grid {
            let r = Double(cell.x), g = Double(cell.y), b = Double(cell.z)
            guard r.isFinite, g.isFinite, b.isFinite, r + g + b > 1e-4 else { continue }
            let linearY = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
            guard linearY > 0.004 else { continue }
            sceneCells += 1
            let wLuma = smoothstep(0.015, 0.22, linearY)
            let u = log(max(r, 1e-4) / max(g, 1e-4))
            let v = log(max(b, 1e-4) / max(g, 1e-4))
            sceneMeanU += u * wLuma
            sceneMeanV += v * wLuma
            lumaSumAll += wLuma
        }
        sceneMeanU /= lumaSumAll
        sceneMeanV /= lumaSumAll
        guard sceneCells > 0 else { return nil }

        for cell in cells where cell.inTopGray {
            let gi = hypot(cell.u, cell.v)
            let wLuma = smoothstep(0.015, 0.22, cell.linearY)
            let wPlanckNeutral = 1.0 - smoothstep(0.14, 0.28, gi)
            let w = cell.wGi * wLuma * wPlanckNeutral
            grayMiredSum += cell.deltaMired * w
            grayDuvSum += cell.deltaDuv * w
            grayWeightSum += w
            let wCorridor = cell.wGi * wLuma * (1.0 - smoothstep(0.012, 0.025, abs(cell.deltaDuv))) * (1.0 - smoothstep(0.65, 0.95, gi))
            tintDuvSum += cell.deltaDuv * wCorridor
            tintWeightSum += wCorridor
        }

        let grayCoverage = grayWeightSum / Double(max(sceneCells, 1))
        let confGray = smoothstep(0.008, 0.040, grayCoverage)
        let tintCoverage = tintWeightSum / Double(max(sceneCells, 1))
        let confTint = max(confGray, smoothstep(0.005, 0.025, tintCoverage))

        var confFaceAWB = 0.0
        var faceEstDeltaMired = 0.0
        let fw = Double(smoothedFaceWeight)
        if faceSkin.isValid, faceSkin.hasValidChroma, fw > 0.20 {
            let skinRBShift = Double(faceSkin.meanLogRG - faceSkin.meanLogBG) - 0.87
            faceEstDeltaMired = min(160, max(-130, skinRBShift * kLogRBToMiredScale))
            confFaceAWB = min(0.45, fw * 0.55) * (1.0 - 0.5 * confGray)
        }

        let rbDiffScene = sceneMeanU - sceneMeanV
        let hullExcessWarm = max(0.0, rbDiffScene - 0.52)
        let hullExcessCool = min(0.0, rbDiffScene + 0.42)
        let hullDeltaMired = min(150, max(-120, (hullExcessWarm + hullExcessCool) * kLogRBToMiredScale))
        let confHull = abs(hullDeltaMired) > 3.0 ? (0.16 * (1.0 - confGray)) : 0.0

        let totalConf = confGray + confFaceAWB + confHull
        guard max(totalConf, confTint) > 1e-4 else { return (currentTemp, currentTint, false) }

        let grayDeltaMired = grayWeightSum > 1e-5 ? grayMiredSum / grayWeightSum : 0.0
        let grayDeltaDuv = grayWeightSum > 1e-5 ? grayDuvSum / grayWeightSum : 0.0
        let corridorDeltaDuv = tintWeightSum > 1e-5 ? tintDuvSum / tintWeightSum : grayDeltaDuv
        let fusedDeltaMired = totalConf > 1e-4
            ? (confGray * grayDeltaMired + confFaceAWB * faceEstDeltaMired + confHull * hullDeltaMired) / totalConf
            : 0.0
        let fusedDeltaDuv = confGray > 1e-4 ? (confGray / totalConf) * grayDeltaDuv : corridorDeltaDuv

        let sceneRawMired = min(1_000_000.0 / 2300.0, max(1_000_000.0 / 9000.0, baseMired + fusedDeltaMired))
        let estimatedRawCCT = 1_000_000.0 / sceneRawMired
        let keepWarmRatio = Self.keepWarmRatio(estimatedRawCCT: estimatedRawCCT, sceneEV100: sceneEV100 ?? 0,
                                               profile: profile)
        let rawRetainedWarmMired = max(0.0, sceneRawMired - d65Mired) * keepWarmRatio
        let warmRetainedMired = sceneRawMired - rawRetainedWarmMired
        let freshTargetMired = totalConf > 1e-4
            ? min(1_000_000.0 / 2300.0, max(1_000_000.0 / 9000.0, warmRetainedMired))
            : baseMired
        let freshTargetTint = min(24.0, max(-20.0, baseTint + fusedDeltaDuv * kDuvToTintScale))
        let targetRetainedWarmMired = totalConf > 1e-4 ? rawRetainedWarmMired : 0.0

        if !state.initialized {
            state.smoothedTargetMired = baseMired
            state.smoothedTargetTint = min(24.0, max(-20.0, baseTint))
            state.smoothedRetainedWarmMired = targetRetainedWarmMired
            state.initialized = true
        }
        let effectiveStepAlpha = min(1.0, totalConf) * awbTemporalAlpha
        let effectiveTintAlpha = max(effectiveStepAlpha, min(1.0, confTint) * awbTemporalAlpha)
        state.smoothedTargetMired += (freshTargetMired - state.smoothedTargetMired) * effectiveStepAlpha
        state.smoothedTargetTint += (freshTargetTint - state.smoothedTargetTint) * effectiveTintAlpha
        state.smoothedRetainedWarmMired += (targetRetainedWarmMired - state.smoothedRetainedWarmMired) * effectiveStepAlpha

        let nextTemp = min(9000.0, max(2300.0, 1_000_000.0 / state.smoothedTargetMired))
        let nextTint = min(24.0, max(-20.0, state.smoothedTargetTint))
        let applied = abs(log2(nextTemp / max(currentTemp, 1))) > 0.012 || abs(nextTint - currentTint) > 0.45
        guard applied else { return (currentTemp, currentTint, false) }
        return (nextTemp, nextTint, true)
    }

    static func estimateResidual(grid: [SIMD4<Float>],
                                 profile: CinemaAWBWarmProfile = .standard) -> Residual? {
        guard let cells = analyzeCells(grid: grid), cells.count >= 12 else { return nil }
        var grayMiredSum = 0.0, grayDuvSum = 0.0, grayWeightSum = 0.0
        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        var count = 0
        for cell in cells where cell.inTopGray {
            let gi = hypot(cell.u, cell.v)
            let wPlanckNeutral = 1.0 - smoothstep(0.14, 0.28, gi)
            let w = cell.wGi * smoothstep(0.015, 0.22, cell.linearY) * wPlanckNeutral
            guard w > 1e-6 else { continue }
            grayMiredSum += cell.deltaMired * w
            grayDuvSum += cell.deltaDuv * w
            grayWeightSum += w
            let r = exp(cell.u), g = 1.0, b = exp(cell.v)
            sumR += r * w; sumG += g * w; sumB += b * w
            count += 1
        }
        guard grayWeightSum > 1e-9, count >= 6 else { return nil }
        let deltaMired = grayMiredSum / grayWeightSum
        let deltaDuv = grayDuvSum / grayWeightSum
        let normR = sumR / sumG, normB = sumB / sumG
        let estimatedRawCCT = 1_000_000.0 / (d65Mired + deltaMired)
        let wWarmCCT = 1.0 - smoothstep(3100.0, 4400.0, estimatedRawCCT)
        let confidence = min(1.0, Double(count) / 48.0)
        let keepWarm: Double
        switch profile {
        case .cool: keepWarm = 0
        case .warm: keepWarm = wWarmCCT * 0.50
        case .standard: keepWarm = wWarmCCT * 0.26
        }
        return Residual(r: normR, g: 1.0, b: normB, deltaMired: deltaMired, deltaDuv: deltaDuv,
                        confidence: confidence, grayCellCount: count,
                        keepWarmRatio: keepWarm)
    }

    static func step(currentTemp: Double, currentTint: Double, residual: Residual,
                     sceneEV100: Double?, profile: CinemaAWBWarmProfile = .standard) -> (temperature: Double, tint: Double, applied: Bool) {
        let clampedTemp = min(9500, max(2200, currentTemp))
        let mCurr = 1_000_000.0 / clampedTemp
        let wWarmFromResidual = residual.keepWarmRatio / 0.26
        let keepWarmRatio: Double
        switch profile {
        case .cool: keepWarmRatio = 0
        case .warm: keepWarmRatio = wWarmFromResidual * 0.50
        case .standard:
            let tSunsetEV = sceneEV100.map { smoothstep(8.2, 10.2, $0) } ?? 0.0
            keepWarmRatio = residual.keepWarmRatio * (1.0 + tSunsetEV * (0.50 / 0.26 - 1.0))
        }
        let alphaCCT = 1.0 - keepWarmRatio
        let mTrue = min(1_000_000.0 / 2300.0, max(1_000_000.0 / 9000.0, mCurr + residual.deltaMired * alphaCCT))

        let tintTarget = min(24.0, max(-20.0, currentTint + kDuvToTintScale * residual.deltaDuv))
        let dM = mTrue - mCurr, dT = tintTarget - currentTint
        if abs(dM) < 3.0 && abs(dT) < 0.8 {
            return (currentTemp, currentTint, false)
        }
        let alpha = min(0.35, max(0.10, 0.28 * residual.confidence))
        let stepM = min(18.0, max(-18.0, dM * alpha))
        let stepTint = min(2.0, max(-2.0, dT * alpha))
        let nextTemp = min(9000.0, max(2300.0, 1_000_000.0 / (mCurr + stepM)))
        let nextTint = min(6.0, max(-6.0, currentTint + stepTint))
        return (nextTemp, nextTint, true)
    }
}

#if os(iOS)
import AVFoundation

struct DampedAWBController {
    var tauCCT: Float = 0.60
    var tauTint: Float = 2.00
    var deadbandMired: Float = 4.0
    var deadbandTint: Float = 2.5
    var gainEpsilon: Float = 0.002

    private var currentMired: Float = Float(CinemaAWBEstimator.d65Mired)
    private var currentTint: Float = 0
    private var lastWrittenGains: AVCaptureDevice.WhiteBalanceGains?

    mutating func syncFromHardware(gains: AVCaptureDevice.WhiteBalanceGains, device: AVCaptureDevice) {
        let wb = device.temperatureAndTintValues(for: gains)
        let temp = min(12000, max(2000, wb.temperature))
        currentMired = 1_000_000 / temp
        currentTint = min(150, max(-150, wb.tint))
        lastWrittenGains = gains
    }

    mutating func step(targetGains: AVCaptureDevice.WhiteBalanceGains, device: AVCaptureDevice, dt: Float) -> AVCaptureDevice.WhiteBalanceGains? {
        let safeDt = max(min(dt, 0.1), 1.0 / 120.0)
        let wb = device.temperatureAndTintValues(for: targetGains)
        let temp = min(12000, max(2000, wb.temperature))
        let targetMired = 1_000_000 / temp
        let targetTint = min(150, max(-150, wb.tint))

        currentMired = dampedScalar(current: currentMired, target: targetMired,
                                    deadband: deadbandMired, tau: tauCCT, dt: safeDt)
        currentTint = dampedScalar(current: currentTint, target: targetTint,
                                   deadband: deadbandTint, tau: tauTint, dt: safeDt)

        let outTemp = 1_000_000 / currentMired
        var outGains = device.deviceWhiteBalanceGains(for: .init(temperature: outTemp, tint: currentTint))
        let maxG = device.maxWhiteBalanceGain
        outGains.redGain = min(maxG, max(1.0, outGains.redGain))
        outGains.greenGain = min(maxG, max(1.0, outGains.greenGain))
        outGains.blueGain = min(maxG, max(1.0, outGains.blueGain))

        if let last = lastWrittenGains {
            let dMax = max(abs(outGains.redGain - last.redGain),
                           abs(outGains.greenGain - last.greenGain),
                           abs(outGains.blueGain - last.blueGain))
            if dMax < gainEpsilon { return nil }
        }
        lastWrittenGains = outGains
        return outGains
    }

    private func dampedScalar(current: Float, target: Float, deadband: Float, tau: Float, dt: Float) -> Float {
        var err = target - current
        if abs(err) <= deadband { return current }
        err = err > 0 ? err - deadband : err + deadband
        let alpha = 1 - exp(-dt / tau)
        return current + err * alpha
    }
}
#endif