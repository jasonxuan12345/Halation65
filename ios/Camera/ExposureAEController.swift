import Foundation
import simd

enum AEInputMode: Int, Sendable, CaseIterable {
    case hlg = 0, bt1886 = 1, appleLog = 2

    func linearize(_ p: Double) -> Double {
        switch self {
        case .appleLog:
            let r0 = -0.05641088, c = 47.28711236
            let pt = c * pow(0.01 - r0, 2)
            if p <= 0 { return r0 }
            if p < pt { return r0 + sqrt(p / c) }
            return exp2((p - 0.69336945) / 0.08550479) - 0.00964052
        case .hlg:
            if p <= 0 { return 0 }
            let a = 0.17883277, b = 0.28466892, c = 0.55991073
            let e = p <= 0.5 ? p * p / 3 : (exp((p - c) / a) + b) / 12
            let t = min(max(e / 0.015, 0.0), 1.0)
            let wOOTF = t * t * (3.0 - 2.0 * t)
            let alpha = -0.1666667 * wOOTF
            let invOOTF = pow(max(e, 1e-6), alpha)
            var yLin = e * invOOTF * 1.427546
            if yLin > 1.20 {
                let excess = yLin - 1.20
                yLin = 1.20 + excess * (1.0 + 0.35 * excess)
            }
            return yLin
        // Exact Pass0 approximate Rec.709 curve, including its input floor.
        case .bt1886: return min(16, pow(max(1e-6, min(1, p)), 2.2) * 1.283)
        }
    }
    var highlightTarget: Double {
        ceilP98
    }
    var keyTarget: Double { self == .appleLog ? 0.165 : self == .hlg ? 0.160 : 0.148 }
    var ceilP95: Double { self == .appleLog ? 0.90 : self == .hlg ? 0.76 : 0.72 }
    var ceilP98: Double { self == .appleLog ? 1.35 : self == .hlg ? 1.00 : 0.95 }
    var darkFloorP50: Double { 0.032 }
    var maxPullDownEV: Double { 1.35 }
}

struct AELinearPercentiles: Sendable {
    let p25: Double, p50: Double, p75: Double, p95: Double, p98: Double, p99: Double

    init(p25: Double, p50: Double, p75: Double, p95: Double, p98: Double, p99: Double) {
        self.p25 = p25; self.p50 = p50; self.p75 = p75
        self.p95 = p95; self.p98 = p98; self.p99 = p99
    }
    init(p50: Double, p95: Double, p99: Double) {
        self.init(p25: p50, p50: p50, p75: p50, p95: p95, p98: p99, p99: p99)
    }
}

struct AEMeter {
    let mode: AEInputMode
    let binToLinearLUT: [Double]
    init(mode: AEInputMode) {
        self.mode = mode
        binToLinearLUT = (0..<256).map { mode.linearize(Double($0) / 255) }
    }
    func mean(_ counts: [UInt32]) -> Double? {
        guard counts.count == 256 else { return nil }
        let total = counts.reduce(UInt64(0)) { $0 + UInt64($1) }
        guard total > 0 else { return nil }
        return zip(counts, binToLinearLUT).reduce(0.0) { $0 + Double($1.0) * max(0, $1.1) } / Double(total)
    }
    func percentiles(_ counts: [UInt32]) -> AELinearPercentiles? {
        guard counts.count == 256 else { return nil }
        let total = counts.reduce(UInt64(0)) { $0 + UInt64($1) }
        guard total > 0 else { return nil }
        let ranks = [0.25, 0.50, 0.75, 0.95, 0.98, 0.99].map { max(1, UInt64(ceil(Double(total) * $0))) }
        var cumulative: UInt64 = 0, next = 0
        var result = [Double](repeating: 0, count: 6)
        for i in 0..<256 {
            cumulative += UInt64(counts[i])
            while next < 6 && cumulative >= ranks[next] {
                result[next] = binToLinearLUT[i]; next += 1
            }
            if next == 6 { break }
        }
        return AELinearPercentiles(p25: result[0], p50: result[1], p75: result[2],
                                   p95: result[3], p98: result[4], p99: result[5])
    }
    static func error(_ l: AELinearPercentiles, target: Double) -> Double {
        // Compatibility: target denotes the Log highlight ceiling, not a key
        // to expose toward. Scale the entire profile with it as an EV bias.
        s9Error(l, mode: .appleLog,
                biasEV: log2(max(target, 1e-12) / AEInputMode.appleLog.highlightTarget))
    }
    private static func smoothMin(_ a: Double, _ b: Double, eps: Double) -> Double {
        0.5 * (a + b - hypot(a - b, eps))
    }
    private static func smoothMax(_ a: Double, _ b: Double, eps: Double) -> Double {
        0.5 * (a + b + hypot(a - b, eps))
    }
    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 != edge0 else { return x >= edge1 ? 1.0 : 0.0 }
        let t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }
    static func evAdaptiveBiasEV(sceneEV100: Double?, faceWeight: Double = 0) -> Double {
        guard let ev = sceneEV100, ev.isFinite else { return 0 }
        let u = min(1.0, max(0.0, (7.5 - ev) / 5.5))
        let t = u * u * (3.0 - 2.0 * u)
        let fw = min(1.0, max(0.0, faceWeight))
        return -0.45 * t * (1.0 - 0.85 * fw)
    }
    static func nightContrastWeight(_ l: AELinearPercentiles, sceneEV100: Double?) -> Double {
        guard let ev = sceneEV100, ev.isFinite else { return 0 }
        let wLowEV = smoothstep(6.5, 3.5, ev)
        let contrast = log2(max(l.p98, 1e-12) / max(l.p50, 1e-4))
        let wContrast = smoothstep(3.5, 5.5, contrast)
        let wPitchBlack = smoothstep(2.0, 0.5, ev)
        return max(wLowEV * wContrast, wPitchBlack)
    }

    static func s9Error(_ l: AELinearPercentiles, mode: AEInputMode, biasEV: Double = 0,
                        spotMean: Double? = nil,
                        matrixLogY: Double? = nil,
                        faceLogY: Double? = nil,
                        faceWeight: Double = 0,
                        sceneEV100: Double? = nil) -> Double {
        // The floor bounds dark-frame telemetry while preserving proportional
        // scaling above 1e-12, well below the +/-20 EV regression range.
        func logLuma(_ value: Double) -> Double { log2(max(value, 1e-12)) }
        let rawGlobalLog = 0.65 * logLuma(l.p50) + 0.35 * logLuma(l.p75)
        let globalKeyLog = matrixLogY.map { 0.75 * $0 + 0.25 * rawGlobalLog } ?? rawGlobalLog
        let keyLog: Double
        let activeFaceWeight: Double
        if let spotKey = spotMean.flatMap({ $0.isFinite && $0 >= 0 ? 0.6 * logLuma($0) + 0.4 * globalKeyLog : nil }) {
            keyLog = spotKey
            activeFaceWeight = 0.0
        } else if let fLog = faceLogY, fLog.isFinite, faceWeight > 0 {
            let fw = min(0.85, max(0.0, faceWeight))
            keyLog = (1.0 - fw) * globalKeyLog + fw * (fLog - 0.30)
            activeFaceWeight = fw
        } else {
            keyLog = globalKeyLog
            activeFaceWeight = 0.0
        }
        let adaptiveBias = evAdaptiveBiasEV(sceneEV100: sceneEV100, faceWeight: activeFaceWeight)
        let evKey = log2(mode.keyTarget) + biasEV + adaptiveBias - keyLog
        let faceCeilRelax = 0.85 * activeFaceWeight
        let evCeil95 = log2(mode.ceilP95) + biasEV + faceCeilRelax - logLuma(l.p95)
        let evCeil98 = log2(mode.ceilP98) + biasEV + faceCeilRelax - logLuma(l.p98)
        let evCeil = smoothMin(evCeil95, evCeil98, eps: 0.12)
        let evProtect = smoothMin(evKey, evCeil, eps: 0.14)
        let pullDown = max(0.45, mode.maxPullDownEV * (1.0 - 0.65 * activeFaceWeight))
        let evGuarded = smoothMax(evProtect, evKey - pullDown, eps: 0.14)
        let ncw = nightContrastWeight(l, sceneEV100: sceneEV100)
        let effectiveDarkFloorP50 = (1.0 - ncw * (1.0 - 0.75 * activeFaceWeight)) * mode.darkFloorP50
            + (ncw * (1.0 - 0.75 * activeFaceWeight)) * 0.008
        let evFloor = log2(effectiveDarkFloorP50) - logLuma(l.p50)
        // p99 intentionally does not meter sub-1% point lights. Every branch
        // shifts by -log2(scale) above the log floor, giving slope -1 EV/EV.
        return smoothMax(evGuarded, evFloor, eps: 0.14)
    }
    static func step(_ error: Double) -> Double {
        error.isFinite && abs(error) >= 0.08 ? min(0.25, max(-0.25, error)) : 0
    }
    static func smoothStep(_ error: Double, dt: Double, recording: Bool = false) -> Double {
        guard error.isFinite, abs(error) >= 0.03 else { return 0 }
        let clampedDt = dt.isFinite ? min(0.2, max(1.0 / 120.0, dt)) : (1.0 / 30.0)
        let absError = abs(error)
        if recording {
            let tau = absError >= 0.8 ? 0.25 : (absError >= 0.4 ? 0.42 : 0.65)
            let rateCap = absError >= 0.8 ? 2.4 : (absError >= 0.4 ? 1.3 : 0.6)
            var magnitude = min(absError * (1.0 - exp(-clampedDt / tau)), rateCap * clampedDt)
            if clampedDt <= 0.05 { magnitude = min(magnitude, 0.065) }
            return error > 0 ? magnitude : -magnitude
        }
        let tau = absError >= 0.8 ? 0.12 : 0.22
        let rateCap = absError >= 0.8 ? 4.0 : 2.2
        let maxStep = min(rateCap * clampedDt, 0.50)
        let magnitude = min(maxStep, absError * (1.0 - exp(-clampedDt / tau)))
        return error > 0 ? magnitude : -magnitude
    }
}

enum AEMainsFrequency: Sendable { case hz50, hz60 }
struct AEExposure: Sendable { let seconds: Double, iso: Double }
struct AEHardwareLimits: Sendable {
    let minISO: Double, maxISO: Double, minSeconds: Double, maxSeconds: Double
}
enum AEShutterPolicy {
    static func defaultSeconds(fps: Int, mains: AEMainsFrequency, professional50Hz: Bool = false) -> Double {
        if mains == .hz50 { return fps == 60 || (fps == 30 && professional50Hz) ? 1 / 100 : 1 / 50 }
        return fps >= 60 ? 1 / 120 : 1 / 60
    }
    static func flickerLimit(_ mains: AEMainsFrequency) -> Double { mains == .hz50 ? 1 / 100 : 1 / 120 }
    static func safeRungs(mains: AEMainsFrequency, limits: AEHardwareLimits, fps: Int, photoMode: Bool = false) -> [Double] {
        let frameCap = min(limits.maxSeconds, 1.0 / Double(max(1, fps)))
        let cap = photoMode ? limits.maxSeconds : frameCap
        var seconds: [Double]
        if photoMode {
            let period = mains == .hz50 ? 1.0 / 50.0 : 1.0 / 60.0
            seconds = [2.0 * period, 1.5 * period, period, 0.5 * period]
            let base = mains == .hz50 ? 50.0 : 60.0
            var denominator = mains == .hz50 ? 200.0 : 240.0
            while 1 / denominator >= limits.minSeconds {
                seconds.append(1 / denominator); denominator += base
            }
        } else {
            let denominators: [Double] = mains == .hz50
                ? [50, 100, 200, 300, 400, 500, 600, 800, 1000, 1200, 1600, 2000]
                : [60, 120, 240, 360, 480, 720, 960, 1440, 1920]
            seconds = denominators.map { 1 / $0 }
            // Continue integer mains multiples for devices that support shorter exposures.
            let base = mains == .hz50 ? 50.0 : 60.0
            var denominator = denominators.last! + base
            while 1 / denominator >= limits.minSeconds {
                seconds.append(1 / denominator); denominator += base
            }
        }
        return seconds.filter { $0 >= limits.minSeconds && $0 <= cap + 1e-12 }
    }
    static func photoTarget(product: Double, current: AEExposure, limits: AEHardwareLimits,
                            mains: AEMainsFrequency, fps: Int, harmonicK: inout Int,
                            ultraDark: Bool = false) -> AEExposure {
        let baseT = mains == .hz50 ? 1.0 / 100.0 : 1.0 / 120.0
        let frameCap = min(limits.maxSeconds, 1.0 / Double(max(1, fps)))
        if !(1...4).contains(harmonicK) { harmonicK = 1 }
        if product < baseT * limits.minISO * 0.78 {
            harmonicK = 1
            let rungs = safeRungs(mains: mains, limits: limits, fps: fps, photoMode: true)
            let seconds = rungs.first(where: { $0 <= frameCap + 1e-12 && $0 * limits.minISO <= product + 1e-12 })
                ?? min(frameCap, max(limits.minSeconds, product / limits.minISO))
            let iso = min(limits.maxISO, max(limits.minISO, product / seconds))
            return AEExposure(seconds: seconds, iso: iso)
        }
        let curShutter = baseT * Double(harmonicK)
        let curReqISO = product / curShutter
        let curCeiling = min(limits.maxISO, 450.0 * Double(harmonicK))
        if curReqISO > curCeiling * 1.27 && harmonicK < 4 {
            harmonicK += 1
        } else if harmonicK > 1 {
            let fasterShutter = baseT * Double(harmonicK - 1)
            let fasterCeiling = min(limits.maxISO, 450.0 * Double(harmonicK - 1))
            if product / fasterShutter < fasterCeiling * 0.78 {
                harmonicK -= 1
            }
        }
        var seconds = baseT * Double(harmonicK)
        if ultraDark {
            seconds = min(frameCap, max(seconds, product / limits.maxISO))
        }
        seconds = min(frameCap, max(limits.minSeconds, seconds))
        let iso = min(limits.maxISO, max(limits.minISO, product / seconds))
        return AEExposure(seconds: seconds, iso: iso)
    }
    static func target(current: AEExposure, step: Double, limits: AEHardwareLimits,
                       preferredSeconds: Double, mains: AEMainsFrequency, fps: Int = 30,
                       ultraDark: Bool = false) -> AEExposure {
        let frameCap = min(limits.maxSeconds, 1.0 / Double(max(1, fps)))
        // Fixed shutter priority/manual values must never be quantized.
        if limits.minSeconds == limits.maxSeconds {
            return AEExposure(seconds: limits.minSeconds,
                iso: min(limits.maxISO, max(limits.minISO, current.seconds * current.iso * exp2(step) / limits.minSeconds)))
        }
        let rungs = safeRungs(mains: mains, limits: limits, fps: fps)
        // A device range containing no legal rung can only honor its hardware boundary.
        let ceiling = rungs.first(where: { $0 <= preferredSeconds + 1e-12 }) ?? rungs.first ?? min(limits.minSeconds, frameCap)
        let product = current.seconds * current.iso * exp2(step)
        if ultraDark {
            let seconds = min(frameCap, max(ceiling, product / limits.maxISO))
            return AEExposure(seconds: seconds, iso: min(limits.maxISO, max(limits.minISO, product / seconds)))
        }
        let seconds = rungs.first(where: { $0 <= ceiling + 1e-12 && $0 * limits.minISO <= product }) ?? rungs.last ?? ceiling
        let iso = min(limits.maxISO, max(limits.minISO, product / seconds))
        return AEExposure(seconds: seconds, iso: iso)
    }
}

struct AEUltraDarkGate {
    private(set) var active = false
    mutating func update(current: AEExposure, error: Double, defaultSeconds: Double, maxISO: Double) -> Bool {
        guard error.isFinite else { return active }
        let capacity = defaultSeconds * maxISO
        let required = current.seconds * current.iso * exp2(error)
        if active {
            // Recover with 0.15 EV of headroom; this lets ISO leave its ceiling
            // without oscillating at the 0.25 EV entry threshold.
            // First ramp the current exposure product back into the safe
            // range; exiting earlier would snap a long shutter on recovery.
            if required < capacity * exp2(-0.15) && current.seconds * current.iso <= capacity * 1.001 { active = false }
        } else if current.iso >= maxISO * 0.98 && error > 0.25 && required > capacity * exp2(0.25) {
            active = true
        }
        return active
    }
}

struct AENDRecommendationGate {
    private var shortSince: Double?
    private var lastSample: Double?
    mutating func update(shortAtMinISO: Bool, now: Double) -> Bool {
        // A long gap in metering cannot prove continuous bright illumination.
        if let lastSample, now - lastSample > 0.5 { shortSince = nil }
        lastSample = now
        if shortAtMinISO { if shortSince == nil { shortSince = now } } else { shortSince = nil }
        return shortSince.map { now - $0 >= 1.5 } ?? false
    }
}

// The gate starts at submission, including a missing completion callback. Its
// serial token rejects late callbacks after timeout or a subsequent request.
struct AESyncGate {
    private(set) var timeoutCount = 0
    private(set) var preSyncDrops = 0
    private(set) var serial: UInt64 = 0
    private var submittedAt: Double?
    private var syncPTS: Double?
    mutating func begin(at now: Double) -> UInt64 {
        serial &+= 1; submittedAt = now; syncPTS = nil; return serial
    }
    mutating func complete(serial: UInt64, syncPTS: Double?) {
        guard serial == self.serial, submittedAt != nil else { return }
        self.syncPTS = syncPTS.flatMap { $0.isFinite ? $0 : nil }
        // Invalid CMTime is a safe release, rather than a NaN comparison.
        if self.syncPTS == nil { submittedAt = nil }
    }
    mutating func admits(pts: Double, now: Double) -> Bool {
        guard pts.isFinite, now.isFinite else { return false }
        guard let submittedAt else { return true }
        let timedOut = now - submittedAt >= 0.300
        if timedOut || syncPTS.map({ pts >= $0 }) == true {
            if timedOut { timeoutCount += 1 }
            self.submittedAt = nil; syncPTS = nil; return true
        }
        preSyncDrops += 1; return false
    }
}

struct AEMeteringPoint: Sendable, Equatable {
    let x: Double, y: Double
    init(x: Double, y: Double) {
        self.x = x.isFinite ? min(1, max(0, x)) : 0.5
        self.y = y.isFinite ? min(1, max(0, y)) : 0.5
    }
}
struct AEControlContext: Sendable {
    let epoch: UInt64; let mode: AEInputMode
    var recording = false
    var meteringPoint: AEMeteringPoint? = nil
}
struct AELutExposureMeta: Sendable, Equatable {
    var midtoneBiasEV: Float = 0
    var headroomBiasEV: Float = 0
}

struct AEControlAdmission {
    var epoch: UInt64 = 0
    var mode: AEInputMode = .bt1886
    var active = false, recording = false, waking = false, burstLocked = false
    var recordingLocksExposure = true
    var meteringPoint: AEMeteringPoint?
    var settled = false
    var recordingToken: UInt64?
    var committedExposure: AEExposure?
    var nightContrastWeight: Float = 0
    var context: AEControlContext? {
        active && !(recording && recordingLocksExposure) && !waking && !burstLocked
            ? AEControlContext(epoch: epoch, mode: mode, recording: recording, meteringPoint: meteringPoint) : nil
    }
    mutating func transition(recording: Bool) -> (Bool, UInt64) {
        if self.recording == recording { return (false, recordingToken ?? epoch) }
        epoch &+= 1; self.recording = recording; settled = false
        recordingToken = recording ? epoch : nil
        return (true, epoch)
    }
}

#if os(iOS)
import AVFoundation
import os

struct AEDiagnosticFrameSample: Sendable, Codable {
    var pts: Double
    var hlgP25: Double
    var hlgP50: Double
    var hlgP75: Double
    var hlgP95: Double
    var hlgP98: Double
    var hlgP99: Double
    var linP25: Double
    var linP50: Double
    var linP75: Double
    var linP95: Double
    var linP98: Double
    var linP99: Double
    var zoneLuma: [Double]
    var matrixLogY: Double?
    var rawKeyEV: Double
    var evCeil95: Double
    var evCeil98: Double
    var evCeil: Double
    var highlightPullDownEV: Double
    var sceneEffective: Double
    var finalTargetEV: Double
    var targetExposureProduct: Double
    var actualExposureProduct: Double
    var maxISO: Double
    var minShutter: Double
    var maxShutter: Double
    var targetShutter: Double
    var targetISO: Double
    var isoClamped: Bool
    var remainingUnderEV: Double
    var sceneEV100: Double
}

struct AEProStepDiagnostics: Sendable {
    let rawKey: Double
    let evCeil95: Double
    let evCeil98: Double
    let evCeil: Double
    let sceneEffective: Float
    let finalTargetEV: Float
    let commandedProduct: Double
    let desiredKeyProduct: Double
}

// Only this queue runs AE math. The hardware sink ALWAYS hops to sessionQueue.
final class ExposureAEController: @unchecked Sendable {
    weak var telemetry: M4TelemetryRecorder?
    typealias Context = AEControlContext
    private let controlEpoch = OSAllocatedUnfairLock(initialState: AEControlAdmission())
    let controlQueue = DispatchQueue(label: "com.halation65.camera.control", qos: .userInitiated)
    private var meter = AEMeter(mode: .bt1886)
    private var limits: AEHardwareLimits?
    private var current = AEExposure(seconds: 1 / 60, iso: 100)
    private var fps = 30
    private var gate = AESyncGate()
    private var initialSerial: UInt64?
    private var lastPTS = -Double.infinity
    private var ndGate = AENDRecommendationGate()
    private var ndRecommended = false
    private var ultraDarkGate = AEUltraDarkGate()
    private var lastMeterTime: Double?
    private var feedbackEpoch: UInt64?
    private var desiredProduct: Double?
    private var desiredKeyProduct: Double?
    private var exposureHistory: [(pts: Double, product: Double, pullDownEV: Float)] = []
    private var lastRampTime: Double?
    // These closures are installed once before capture.
    var apply: ((AEExposure, Context, @escaping (Bool, CMTime) -> Void) -> Void)?
    var onNDRecommendation: ((Bool) -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?
    var onDiagnosticSample: ((AEDiagnosticFrameSample) -> Void)?
    private var bias = 0.0
    private var lutMeta = AELutExposureMeta()
    private var mains: AEMainsFrequency = .hz50
    private var professional50Hz = false
    private var photoMode = false
    private var photoHarmonicK = 1
    private var photoOutdoorUnlocked = false
    var smoothMode = false
    private var hysteresis = AEHysteresisGate()
    private var dampedAE = DampedAEController()
    private var dampedAppliedEV: Float = 0
    private var lastDampedStepTime: Double?
    private var faceTracker = AEFaceTracker()
    private var latestFaces: [AEFaceBox] = []
    private var latestAperture: Double?
    private var facePriorityEnabled = true
    private var smoothedFaceWeight: Float = 0
    private var smoothedNightContrastWeight: Float = 0
    private var smoothedHighKeyEV: Float = 0
    private var highKeyEngaged = false
    private var pendingPullDownEV: Float = 0
    private var lastSceneLP50: Double = 0.18
    private var lastHwEV100: Double = 10
    private var smoothExposureLog2: Double = 0
    private var velocityEV: Double = 0
    private var targetExposureLog2: Double?
    private var lutMounted = false
    private var hardwareApplyInFlight = false
    private var hardwareApplyStartedAt: Double?
    private var lastProDiag: AEProStepDiagnostics?

    var frameContext: Context? { controlEpoch.withLock { $0.context } }
    var recordingToken: UInt64? { controlEpoch.withLock { $0.recordingToken } }
    var currentControlEpoch: UInt64 { controlEpoch.withLock { $0.epoch } }
    var lastCommittedExposure: AEExposure? { controlEpoch.withLock { $0.committedExposure } }
    var recordingLocksExposure: Bool { controlEpoch.withLock { $0.recordingLocksExposure } }
    var currentNightContrastWeight: Float { controlEpoch.withLock { $0.nightContrastWeight } }
    func setRecordingLocksExposure(_ locked: Bool) {
        controlEpoch.withLock {
            guard $0.recordingLocksExposure != locked else { return }
            $0.recordingLocksExposure = locked; $0.epoch &+= 1; $0.settled = false
        }
    }
    func setBurstLocked(_ locked: Bool) {
        controlEpoch.withLock {
            guard $0.burstLocked != locked else { return }
            $0.burstLocked = locked; $0.epoch &+= 1; $0.settled = false
        }
    }
    func setMeteringPoint(_ point: AEMeteringPoint?) {
        controlEpoch.withLock {
            guard $0.meteringPoint != point else { return }
            $0.meteringPoint = point; $0.epoch &+= 1; $0.settled = false
        }
        controlQueue.async {
            self.hysteresis.forceEngage()
            self.dampedAE.forceWake()
        }
    }
    func setFacePriorityEnabled(_ enabled: Bool) {
        controlQueue.async {
            self.facePriorityEnabled = enabled
            if !enabled { self.faceTracker.reset() }
        }
    }
    func updateDetectedFaces(_ faces: [AEFaceBox]) {
        controlQueue.async { self.latestFaces = faces }
    }
    func setLensAperture(_ aperture: Double) {
        guard aperture.isFinite, aperture > 0 else { return }
        controlQueue.async { self.latestAperture = aperture }
    }
    func clearCommittedExposure() { controlEpoch.withLock { $0.committedExposure = nil } }
    func publishAutomaticColor(action: () -> Void) -> Bool {
        controlEpoch.withLock {
            guard !$0.recording, $0.active, !$0.waking else { return false }
            action(); return true
        }
    }
    // Claim before issuing the setter on sessionQueue. A record trigger either
    // invalidates this claim or includes it in the last committed target; no
    // hardware call or queue barrier is executed while holding the epoch lock.
    func claimHardwareTarget(_ target: AEExposure, context: Context) -> Bool {
        controlEpoch.withLock {
            guard $0.context?.epoch == context.epoch, $0.mode == context.mode else { return false }
            $0.committedExposure = target; return true
        }
    }
    var isAdjustingExposure: Bool { controlEpoch.withLock { $0.context != nil && !$0.settled } }
    func accepts(_ context: Context) -> Bool {
        controlEpoch.withLock { $0.context?.epoch == context.epoch && $0.mode == context.mode }
    }
    func setActive(_ active: Bool, waking: Bool = false) {
        controlEpoch.withLock { $0.epoch &+= 1; $0.active = active; $0.waking = waking; $0.settled = false }
        controlQueue.async { self.resetFeedback() }
    }
    @discardableResult
    func setRecording(_ recording: Bool) -> UInt64 {
        let transition = controlEpoch.withLock { $0.transition(recording: recording) }
        if transition.0 {
            onRecordingChanged?(recording)
            MotionTelemetryService.shared.setRecording(recording)
        }
        return transition.1
    }
    @discardableResult
    func configure(mode: AEInputMode, fps: Int, limits: AEHardwareLimits, initial: AEExposure,
                   waitForInitialSync: Bool = false) -> Context {
        let context = controlEpoch.withLock {
            $0.epoch &+= 1; $0.mode = mode; $0.settled = false
            $0.committedExposure = initial
            return Context(epoch: $0.epoch, mode: mode)
        }
        controlQueue.async {
            self.meter = AEMeter(mode: mode); self.fps = fps
            self.limits = limits; self.current = initial
            self.feedbackEpoch = context.epoch
            self.ultraDarkGate = AEUltraDarkGate()
            self.resetFeedback()
            self.exposureHistory = [(-Double.infinity, initial.seconds * initial.iso, 0)]
            if waitForInitialSync { self.initialSerial = self.gate.begin(at: ProcessInfo.processInfo.systemUptime) }
        }
        return context
    }
    func initialExposureDidApply(_ sync: CMTime, context: Context) {
        controlQueue.async {
            guard self.accepts(context), let serial = self.initialSerial else { return }
            self.gate.complete(serial: serial, syncPTS: sync.isNumeric ? sync.seconds : nil)
            if sync.isNumeric {
                let product = self.current.seconds * self.current.iso
                self.exposureHistory.append((sync.seconds, product, 0))
                self.trimExposureHistory()
            }
            self.telemetry?.update(["syncPTS": sync.isNumeric ? String(sync.seconds) : ""])
        }
    }
    func setUserExposureBiasEV(_ value: Double) {
        controlQueue.async {
            self.bias = value.isFinite ? min(3, max(-3, value)) : 0
            self.hysteresis.forceEngage()
        }
    }
    func setLutMeta(_ meta: AELutExposureMeta) {
        controlQueue.async { self.lutMeta = meta }
    }
    func setLutMounted(_ mounted: Bool) {
        controlQueue.async { self.lutMounted = mounted }
    }
    func setLutHeadroomBiasEV(_ value: Double) {
        controlQueue.async { self.lutMeta.headroomBiasEV = value.isFinite ? Float(min(1.0, max(-0.8, value))) : 0 }
    }
    func activePullDownEV(at pts: Double) -> Float {
        controlQueue.sync { self.pullDownEV(at: pts) }
    }
    func shadowLiftSample(at pts: Double, idtMode: Int) -> Float {
        controlQueue.sync {
            OpticalModulator().computeShadowLiftUniform(
                activePullDownEV: self.pullDownEV(at: pts),
                currentISO: Float(self.current.iso),
                idtMode: idtMode,
                nightContrastWeight: self.smoothedNightContrastWeight)
        }
    }
    func currentExposureSnapshot() -> AEExposure {
        controlQueue.sync { current }
    }
    func awbFaceContext(grid: [SIMD4<Float>]) -> (FaceSkinTelemetry, Float) {
        controlQueue.sync {
            let mat = AEMatrixMeter.evaluate(grid: grid, faces: self.latestFaces,
                trackedFaceID: self.faceTracker.trackedFaceID,
                facePriorityEnabled: self.facePriorityEnabled)
            return (mat?.faceSkin ?? FaceSkinTelemetry(), self.smoothedFaceWeight)
        }
    }
    func setMainsFrequency(_ frequency: AEMainsFrequency, professional50Hz: Bool = false) {
        controlQueue.async { self.mains = frequency; self.professional50Hz = professional50Hz }
    }
    func setPhotoMode(_ enabled: Bool) {
        controlQueue.async {
            self.photoMode = enabled
            if !enabled { self.photoHarmonicK = 1; self.photoOutdoorUnlocked = false }
        }
    }
    private func resetFeedback() {
        gate = AESyncGate(); lastPTS = -.infinity; lastMeterTime = nil; ndGate = AENDRecommendationGate()
        initialSerial = nil; desiredProduct = nil; desiredKeyProduct = nil; exposureHistory = []; lastRampTime = nil
        photoHarmonicK = 1; photoOutdoorUnlocked = false
        velocityEV = 0; targetExposureLog2 = nil
        hardwareApplyInFlight = false; hardwareApplyStartedAt = nil
        smoothExposureLog2 = log2(max(current.seconds * current.iso, 1e-12))
        let ev = Float(log2(max(current.seconds * current.iso, 1e-12)))
        dampedAE.reset(toEV: ev)
        dampedAppliedEV = ev
        lastDampedStepTime = nil
        hysteresis.reset(); faceTracker.reset()
        smoothedNightContrastWeight = 0
        smoothedHighKeyEV = 0
        highKeyEngaged = false
        controlEpoch.withLock { $0.nightContrastWeight = 0 }
        if ndRecommended { ndRecommended = false; onNDRecommendation?(false) }
    }

    private func pullDownEV(at pts: Double) -> Float {
        var pull: Float = 0
        for entry in exposureHistory where entry.pts <= pts { pull = entry.pullDownEV }
        return pull
    }

    private static func fSmoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - e0) / (e1 - e0)))
        return t * t * (3 - 2 * t)
    }

    static func computeHighKeyWeight(l: AELinearPercentiles, sceneEV100: Double, brightCoverage: Double,
                                     neutralRatio: Double, faceWeight: Double) -> Double {
        let wEV100 = AEMeter.smoothstep(5.5, 7.5, sceneEV100)
        let wLowContrast = AEMeter.smoothstep(1.65, 1.05, log2(max(l.p95, 1e-6) / max(l.p50, 1e-6)))
        let wCov = AEMeter.smoothstep(0.55, 0.88, brightCoverage)
        let wNeu = AEMeter.smoothstep(0.35, 0.72, neutralRatio)
        let fw = min(1.0, max(0.0, faceWeight))
        return wEV100 * wLowContrast * wCov * wNeu * (1.0 - fw)
    }

    private func matrixKeyErrorEV(l: AELinearPercentiles, spotMean: Double?, matrixLogY: Double?,
                                  faceLogY: Double?, faceWeight: Double) -> Double {
        func logL(_ value: Double) -> Double { log2(max(value, 1e-12)) }
        let rawGlobalLog = 0.65 * logL(l.p50) + 0.35 * logL(l.p75)
        let globalKeyLog = matrixLogY.map { 0.75 * $0 + 0.25 * rawGlobalLog } ?? rawGlobalLog
        var keyLog: Double
        if let spotKey = spotMean.flatMap({ $0.isFinite && $0 >= 0 ? 0.6 * logL($0) + 0.4 * globalKeyLog : nil }) {
            keyLog = spotKey
        } else if let fLog = faceLogY, fLog.isFinite, faceWeight > 0 {
            let fw = min(0.85, max(0, faceWeight))
            keyLog = (1.0 - fw) * globalKeyLog + fw * (fLog - 0.30)
        } else {
            keyLog = globalKeyLog
        }
        if lutMounted { keyLog = min(keyLog, globalKeyLog + 0.45) }
        return log2(meter.mode.keyTarget) - keyLog
    }

    func proStepEV(l: AELinearPercentiles, pts: Double, recording: Bool, dt: Float,
                   faceSkin: FaceSkinTelemetry, hwEV100: Double,
                   spotMean: Double? = nil, matrixLogY: Double? = nil,
                   faceLogY: Double? = nil, faceWeight: Double = 0,
                   brightCoverage: Double = 0, neutralRatio: Double = 0,
                   meteringFrameProduct: Double? = nil) -> (step: Float, pullDown: Float, effective: Float) {
        func logL(_ value: Double) -> Double { log2(max(value, 1e-12)) }
        let rawKey = matrixKeyErrorEV(l: l, spotMean: spotMean, matrixLogY: matrixLogY,
                                      faceLogY: faceLogY, faceWeight: faceWeight)
        let sceneEV100 = hwEV100 + log2(max(l.p50, 1e-4) / 0.18)
        if !photoMode, spotMean == nil {
            let rawW = Self.computeHighKeyWeight(l: l, sceneEV100: sceneEV100, brightCoverage: brightCoverage,
                neutralRatio: neutralRatio, faceWeight: faceWeight)
            if highKeyEngaged {
                if rawW <= 0.12 { highKeyEngaged = false }
            } else if rawW >= 0.22 {
                highKeyEngaged = true
            }
            let targetBonus = highKeyEngaged ? min(1.0, max(0.0, rawW * 1.0)) : 0.0
            let hkAlpha = Double(dt) / (0.60 + Double(dt))
            smoothedHighKeyEV += Float(hkAlpha * (targetBonus - Double(smoothedHighKeyEV)))
        } else {
            highKeyEngaged = false
            smoothedHighKeyEV = 0
        }
        let effectiveKey = rawKey + Double(smoothedHighKeyEV)
        let evCeil95 = log2(meter.mode.ceilP95) - logL(l.p95)
        let evCeil98 = log2(meter.mode.ceilP98) - logL(l.p98)
        let evCeil = 0.5 * (evCeil95 + evCeil98 - hypot(evCeil95 - evCeil98, 0.12))
        var sceneEffective: Float
        if evCeil < 0 {
            let capW = min(1.0, max(0.0, -evCeil / 0.12))
            let capped = effectiveKey + (min(effectiveKey, 0.0) - effectiveKey) * capW
            let u = min(1.0, max(0.0, (-evCeil - 0.15) / 0.85))
            let w = u * u * (3.0 - 2.0 * u)
            sceneEffective = Float(capped + (min(capped, evCeil) - capped) * w)
        } else {
            sceneEffective = Float(effectiveKey)
        }
        sceneEffective = max(sceneEffective, Float(effectiveKey - meter.mode.maxPullDownEV))

        let rawFaceConf: Float = (facePriorityEnabled && faceSkin.isValid)
            ? Self.fSmoothstep(0.020, 0.075, faceSkin.areaRatio) * faceSkin.confidence : 0
        let faceAlpha = dt / (0.35 + dt)
        smoothedFaceWeight += faceAlpha * (rawFaceConf - smoothedFaceWeight)

        let rawNCW = Float(AEMeter.nightContrastWeight(l, sceneEV100: sceneEV100))
        let ncwAlpha = dt / (0.45 + dt)
        smoothedNightContrastWeight += ncwAlpha * (rawNCW - smoothedNightContrastWeight)
        controlEpoch.withLock { $0.nightContrastWeight = smoothedNightContrastWeight }

        if smoothedFaceWeight > 0.01, faceSkin.isValid, faceSkin.skinP75LinY > 1e-4 {
            let preFaceEffective = sceneEffective
            let backlightContrastEV = log2(max(Float(l.p95), 1e-4) / max(faceSkin.skinP75LinY, 1e-4))
            let wBacklit = Self.fSmoothstep(1.8, 3.2, backlightContrastEV)
            let snrGate = OpticalModulator.computeSnrGate(currentISO: Float(current.iso))
            let allowedSensorUnderEV: Float = 0.80 * snrGate
            let skinFloorLin = 0.22 * exp2(-0.5 * lutMeta.midtoneBiasEV - allowedSensorUnderEV)
            let deltaEVFaceFloor = log2(skinFloorLin / max(faceSkin.skinP75LinY, 1e-4))
            let deltaEVFaceAntiShineCeil = log2(0.68 / max(faceSkin.skinP95LinY, 1e-4))
            let deltaEVP99 = log2(meter.mode.ceilP98) - logL(l.p99)
            let safeFaceTarget = min(deltaEVFaceFloor, min(deltaEVFaceAntiShineCeil, Float(deltaEVP99) + 1.35))
            let activeFaceBlend = smoothedFaceWeight * wBacklit
            sceneEffective = sceneEffective * (1 - activeFaceBlend) + safeFaceTarget * activeFaceBlend
            if lutMounted { sceneEffective = min(sceneEffective, preFaceEffective + 0.45) }
        }

        let effectiveLutBiasEV = lutMounted ? Float(0) : lutMeta.headroomBiasEV
        let totalBias = Float(bias) - effectiveLutBiasEV
        let biasedEffective = sceneEffective + totalBias

        let absErr = abs(biasedEffective)
        let step: Float
        if absErr < 0.03 {
            step = 0
        } else if recording {
            step = min(0.20, max(-0.20, biasedEffective * 0.45))
        } else if absErr > 1.20 {
            step = min(2.0, max(-2.0, biasedEffective * 0.75))
        } else {
            step = min(0.35, max(-0.35, biasedEffective * 0.50))
        }

        let frameProduct = meteringFrameProduct ?? exposureProduct(at: pts)
        let biasedKey = Float(effectiveKey) + totalBias
        let desiredKeyProduct = frameProduct * exp2(Double(biasedKey))
        let minP = limits.map { $0.minSeconds * $0.minISO } ?? frameProduct
        let maxP = limits.map { $0.maxSeconds * $0.maxISO } ?? frameProduct
        let commandedProduct = min(maxP, max(minP, frameProduct * exp2(Double(step))))
        let rawPullDown = max(0, Float(log2(max(desiredKeyProduct, 1e-9) / max(commandedProduct, 1e-9))))
        let isoT = OpticalModulator.computeSnrGate(currentISO: Float(current.iso))
        let maxPullDownEV = isoT * 0.65 + (1 - isoT) * 1.21
        let pullDown = min(rawPullDown, maxPullDownEV)
        exposureHistory.append((pts, frameProduct, pullDown))
        trimExposureHistory()
        self.desiredKeyProduct = desiredKeyProduct
        lastProDiag = AEProStepDiagnostics(rawKey: rawKey, evCeil95: evCeil95, evCeil98: evCeil98, evCeil: evCeil,
            sceneEffective: sceneEffective, finalTargetEV: biasedEffective, commandedProduct: commandedProduct,
            desiredKeyProduct: desiredKeyProduct)
        return (step, pullDown, biasedEffective)
    }

    private static func encodedPercentiles(_ counts: [UInt32]) -> (p25: Double, p50: Double, p75: Double, p95: Double, p98: Double, p99: Double)? {
        guard counts.count == 256 else { return nil }
        let total = counts.reduce(UInt64(0)) { $0 + UInt64($1) }
        guard total > 0 else { return nil }
        let ranks = [0.25, 0.50, 0.75, 0.95, 0.98, 0.99].map { max(1, UInt64(ceil(Double(total) * $0))) }
        var cumulative: UInt64 = 0, next = 0
        var result = [Double](repeating: 0, count: 6)
        for i in 0..<256 {
            cumulative += UInt64(counts[i])
            while next < 6 && cumulative >= ranks[next] {
                result[next] = Double(i) / 255.0; next += 1
            }
            if next == 6 { break }
        }
        return (result[0], result[1], result[2], result[3], result[4], result[5])
    }

    private static func zoneLuma3x3(_ grid: [SIMD4<Float>]) -> [Double] {
        let width = AEMatrixMeter.gridWidth, height = AEMatrixMeter.gridHeight
        guard grid.count == width * height else { return Array(repeating: 0, count: 9) }
        var zones = [Double](repeating: 0, count: 9), weights = [Double](repeating: 0, count: 9)
        for y in 0..<height {
            for x in 0..<width {
                let cell = grid[y * width + x]
                let yLuma = 0.2126729 * Double(cell.x) + 0.7151522 * Double(cell.y) + 0.0721750 * Double(cell.z)
                guard yLuma.isFinite, yLuma > 0 else { continue }
                let zx = min(2, x * 3 / width), zy = min(2, y * 3 / height)
                let idx = zy * 3 + zx
                zones[idx] += yLuma; weights[idx] += 1
            }
        }
        return (0..<9).map { weights[$0] > 0 ? zones[$0] / weights[$0] : 0 }
    }

    private func emitDiagnosticSample(counts: [UInt32], pts: Double, l: AELinearPercentiles, grid: [SIMD4<Float>]?,
                                      matrixLogY: Double?, pro: AEProStepDiagnostics, frameProduct: Double,
                                      commandedProduct: Double, target: AEExposure, limits: AEHardwareLimits) {
        guard let onDiagnosticSample, let encoded = Self.encodedPercentiles(counts) else { return }
        let highlight = max(0.0, pro.rawKey - Double(pro.sceneEffective))
        let targetProduct = target.seconds * target.iso
        let isoClamped = (commandedProduct / max(target.seconds, 1e-12)) >= limits.maxISO * 0.999
        let remainingUnderEV = log2(max(pro.desiredKeyProduct, 1e-12) / max(targetProduct, 1e-12))
        let sceneEV100 = lastHwEV100 + log2(max(l.p50, 1e-4) / 0.18)
        let sample = AEDiagnosticFrameSample(
            pts: pts,
            hlgP25: encoded.p25, hlgP50: encoded.p50, hlgP75: encoded.p75,
            hlgP95: encoded.p95, hlgP98: encoded.p98, hlgP99: encoded.p99,
            linP25: l.p25, linP50: l.p50, linP75: l.p75, linP95: l.p95, linP98: l.p98, linP99: l.p99,
            zoneLuma: grid.map { Self.zoneLuma3x3($0) } ?? Array(repeating: 0, count: 9),
            matrixLogY: matrixLogY,
            rawKeyEV: pro.rawKey, evCeil95: pro.evCeil95, evCeil98: pro.evCeil98, evCeil: pro.evCeil,
            highlightPullDownEV: highlight,
            sceneEffective: Double(pro.sceneEffective), finalTargetEV: Double(pro.finalTargetEV),
            targetExposureProduct: commandedProduct, actualExposureProduct: frameProduct,
            maxISO: limits.maxISO, minShutter: limits.minSeconds, maxShutter: limits.maxSeconds,
            targetShutter: target.seconds, targetISO: target.iso,
            isoClamped: isoClamped, remainingUnderEV: remainingUnderEV, sceneEV100: sceneEV100)
        onDiagnosticSample(sample)
    }

    func exposureForProduct(_ product: Double, limits: AEHardwareLimits, lP50: Double, hwEV100: Double) -> AEExposure {
        if photoMode {
            let baseT = mains == .hz50 ? 1.0 / 100.0 : 1.0 / 120.0
            let frameCap = min(limits.maxSeconds, 1.0 / Double(max(1, fps)))
            let unlockThreshold = photoOutdoorUnlocked
                ? baseT * limits.minISO * 1.27
                : baseT * limits.minISO * 0.78
            if product < unlockThreshold {
                photoOutdoorUnlocked = true
                let seconds = min(frameCap, max(limits.minSeconds, max(product / limits.minISO, 1.0 / 10000.0)))
                return AEExposure(seconds: seconds, iso: limits.minISO)
            }
            photoOutdoorUnlocked = false
            let ultraDark = ultraDarkGate.active
            return AEShutterPolicy.photoTarget(product: product, current: current, limits: limits,
                mains: mains, fps: fps, harmonicK: &photoHarmonicK, ultraDark: ultraDark)
        }
        let sceneEV100Median = hwEV100 + log2(max(lP50, 1e-4) / 0.18)
        if limits.minSeconds == limits.maxSeconds {
            let seconds = limits.minSeconds
            let iso = min(limits.maxISO, max(limits.minISO, product / seconds))
            return AEExposure(seconds: seconds, iso: iso)
        }
        if mains == .hz50, sceneEV100Median < 10.8 {
            if fps >= 50 {
                let baseSeconds = 1.0 / 100.0
                let maxFrameShutter = min(limits.maxSeconds, 1.0 / Double(fps))
                let seconds: Double
                let iso: Double
                if product / baseSeconds < limits.minISO {
                    seconds = max(limits.minSeconds, product / limits.minISO)
                    iso = limits.minISO
                } else if product / baseSeconds > limits.maxISO {
                    seconds = min(maxFrameShutter, max(baseSeconds, product / limits.maxISO))
                    iso = min(limits.maxISO, max(limits.minISO, product / seconds))
                } else {
                    seconds = baseSeconds
                    iso = min(limits.maxISO, max(limits.minISO, product / seconds))
                }
                return AEExposure(seconds: seconds, iso: iso)
            }
            let bright100 = 1.0 / 100.0
            if product / bright100 < limits.minISO {
                let seconds = max(limits.minSeconds, product / limits.minISO)
                return AEExposure(seconds: seconds, iso: limits.minISO)
            }
            let prodAt50 = 0.020 * (limits.minISO * 1.05)
            var seconds = abs(current.seconds - 1.0 / 100.0) < 1e-4 ? (1.0 / 100.0) : (1.0 / 50.0)
            if product < prodAt50 * exp2(-0.15) { seconds = 1.0 / 100.0 }
            else if product > prodAt50 * exp2(0.20) { seconds = 1.0 / 50.0 }
            let iso = min(limits.maxISO, max(limits.minISO, product / seconds))
            return AEExposure(seconds: seconds, iso: iso)
        }
        let preferred = AEShutterPolicy.defaultSeconds(fps: fps, mains: mains, professional50Hz: professional50Hz)
        return AEShutterPolicy.target(current: current, step: log2(product / max(current.seconds * current.iso, 1e-12)),
            limits: limits, preferredSeconds: preferred, mains: mains, fps: fps)
    }

    private func trimExposureHistory() {
        guard exposureHistory.count > 16 else { return }
        exposureHistory.sort { $0.pts < $1.pts }
        let anchor = exposureHistory.last(where: { $0.pts <= lastPTS })
        exposureHistory = Array(exposureHistory.suffix(16))
        if let anchor, !exposureHistory.contains(where: { $0.pts <= lastPTS }) {
            exposureHistory.insert(anchor, at: 0)
            if exposureHistory.count > 16 { exposureHistory.removeFirst() }
        }
    }

    private func recordExposureSync(_ sync: CMTime, product: Double, pullDown: Float) {
        guard sync.isNumeric else { return }
        exposureHistory.append((sync.seconds, product, pullDown))
        trimExposureHistory()
    }

    private func exposureProduct(at pts: Double) -> Double {
        var product = current.seconds * current.iso
        for entry in exposureHistory where entry.pts <= pts { product = entry.product }
        return product
    }

    func tickFrame(pts: CMTime, context: Context) {
        controlQueue.async {
            guard self.accepts(context), self.desiredProduct != nil, pts.isNumeric else { return }
            guard let limits = self.limits else { return }
            self.stepRamp(now: ProcessInfo.processInfo.systemUptime, context: context, limits: limits, latestError: nil)
        }
    }

    private func stepRamp(now: Double, context: Context, limits: AEHardwareLimits, latestError: Double?) {
        guard targetExposureLog2 != nil || desiredProduct != nil else { return }
        let currentProduct = current.seconds * current.iso
        let targetLog2 = targetExposureLog2 ?? log2(max(desiredProduct ?? currentProduct, 1e-12))
        let remEV = targetLog2 - smoothExposureLog2
        controlEpoch.withLock {
            if $0.epoch == context.epoch { $0.settled = abs(remEV) < 0.035 }
        }
        if abs(remEV) < 0.03 {
            let sceneEV100 = lastHwEV100 + log2(max(lastSceneLP50, 1e-4) / 0.18)
            let need50Hz60fpsLock = mains == .hz50 && sceneEV100 < 10.8 && fps >= 50
                && abs(current.seconds - 0.010) > 1e-4
            if !need50Hz60fpsLock { return }
        }
        if let lastRampTime {
            let elapsed = now - lastRampTime
            self.lastRampTime = now
            let frameDt = 1.0 / Double(max(1, fps))
            let dt = min(0.05, max(1.0 / 120.0, elapsed < 0.014 ? frameDt : elapsed))
            applyRampStep(targetLog2: targetLog2, rampDt: dt, context: context, limits: limits, now: now)
        } else {
            lastRampTime = now
            applyRampStep(targetLog2: targetLog2, rampDt: 1.0 / Double(max(1, fps)), context: context, limits: limits, now: now)
        }
        _ = latestError
    }

    private func advanceSpring(targetLog2: Double, rampDt: Double) {
        let omega = 3.5
        let accel = omega * omega * (targetLog2 - smoothExposureLog2) - 2.0 * omega * velocityEV
        velocityEV += accel * rampDt
        velocityEV = min(1.2, max(-1.5, velocityEV))
        smoothExposureLog2 += velocityEV * rampDt
    }

    private func clearHardwareApplyIfTimedOut(now: Double) {
        guard hardwareApplyInFlight, let started = hardwareApplyStartedAt else { return }
        if now - started >= 0.300 {
            hardwareApplyInFlight = false
            hardwareApplyStartedAt = nil
        }
    }

    private func applyRampStep(targetLog2: Double, rampDt: Double, context: Context, limits: AEHardwareLimits, now: Double) {
        advanceSpring(targetLog2: targetLog2, rampDt: rampDt)
        let minP = limits.minSeconds * limits.minISO
        let maxP = limits.maxSeconds * limits.maxISO
        let smoothProduct = min(maxP, max(minP, exp2(smoothExposureLog2)))
        let commandedProduct = smoothProduct
        let remEV = targetLog2 - smoothExposureLog2
        let rampStep = remEV
        let sceneEV100 = lastHwEV100 + log2(max(lastSceneLP50, 1e-4) / 0.18)
        let target: AEExposure
        if photoMode {
            let preferred = AEShutterPolicy.defaultSeconds(fps: fps, mains: mains, professional50Hz: professional50Hz)
            let safeDefault = AEShutterPolicy.safeRungs(mains: mains, limits: limits, fps: fps)
                .first(where: { $0 <= preferred + 1e-12 }) ?? min(preferred, limits.maxSeconds, 1.0 / Double(fps))
            _ = ultraDarkGate.update(current: current, error: remEV, defaultSeconds: safeDefault, maxISO: limits.maxISO)
            target = exposureForProduct(commandedProduct, limits: limits,
                lP50: lastSceneLP50, hwEV100: lastHwEV100)
        } else if mains == .hz50, sceneEV100 < 10.8 {
            target = exposureForProduct(commandedProduct, limits: limits,
                lP50: lastSceneLP50, hwEV100: lastHwEV100)
        } else {
            let preferred = AEShutterPolicy.defaultSeconds(fps: fps, mains: mains, professional50Hz: professional50Hz)
            let safeDefault = AEShutterPolicy.safeRungs(mains: mains, limits: limits, fps: fps)
                .first(where: { $0 <= preferred + 1e-12 }) ?? min(preferred, limits.maxSeconds, 1.0 / Double(fps))
            let ultraDark = ultraDarkGate.update(current: current, error: remEV, defaultSeconds: safeDefault, maxISO: limits.maxISO)
            target = AEShutterPolicy.target(current: current, step: rampStep, limits: limits,
                preferredSeconds: preferred, mains: mains, fps: fps, ultraDark: ultraDark)
        }
        let smooth = smoothMode || context.recording
        let evThreshold = smooth ? 0.005 : 0.01
        let shutterUnchanged = abs(log2(target.seconds / current.seconds)) <= evThreshold
        let isoUnchanged = abs(log2(target.iso / current.iso)) <= evThreshold
        guard !shutterUnchanged || !isoUnchanged else { return }
        guard let apply else { return }
        clearHardwareApplyIfTimedOut(now: now)
        guard !hardwareApplyInFlight else { return }
        let rampPullDown = desiredKeyProduct.map {
            max(0, Float(log2(max($0, 1e-9) / max(commandedProduct, 1e-9))))
        } ?? pendingPullDownEV
        let serial = gate.begin(at: now)
        hardwareApplyInFlight = true
        hardwareApplyStartedAt = now
        let previous = current
        let finishRampApply = { (accepted: Bool, sync: CMTime) in
            self.controlQueue.async {
                guard self.accepts(context) else { return }
                self.hardwareApplyInFlight = false
                self.hardwareApplyStartedAt = nil
                if self.gate.serial == serial {
                    if !accepted { self.current = previous }
                    self.gate.complete(serial: serial, syncPTS: sync.isNumeric ? sync.seconds : nil)
                }
                if accepted {
                    let syncPTS = sync.isNumeric ? sync
                        : (self.lastPTS.isFinite ? CMTime(seconds: self.lastPTS + 0.050, preferredTimescale: 1_000_000_000) : .invalid)
                    if syncPTS.isNumeric {
                        let product = target.seconds * target.iso
                        self.recordExposureSync(syncPTS, product: product, pullDown: rampPullDown)
                    }
                }
                self.telemetry?.update(["syncPTS": sync.isNumeric ? String(sync.seconds) : ""])
            }
        }
        var rampApplyFinished = false
        apply(target, context) { accepted, sync in
            rampApplyFinished = true
            finishRampApply(accepted, sync)
        }
        if !rampApplyFinished {
            finishRampApply(true, CMTime(seconds: lastPTS.isFinite ? lastPTS : 0, preferredTimescale: 1_000_000_000))
        }
        current = target
    }
    func submit(counts: [UInt32], pts: CMTime, context: Context, spotCounts: [UInt32]? = nil,
                grid: [SIMD4<Float>]? = nil, actualExposureProduct: Double? = nil) {
        controlQueue.async {
            guard self.accepts(context), let limits = self.limits, pts.isNumeric,
                  pts.seconds > self.lastPTS else { return }
            if self.feedbackEpoch != context.epoch {
                // Recording/focus changes invalidate queued setters. Rebase
                // on the last hardware claim, retaining its in-flight sync gate.
                self.current = self.lastCommittedExposure ?? self.current
                self.lastMeterTime = nil; self.feedbackEpoch = context.epoch
                self.desiredProduct = nil
                self.desiredKeyProduct = nil
                self.exposureHistory = [(-Double.infinity, self.current.seconds * self.current.iso, 0)]
                self.lastRampTime = nil
                self.velocityEV = 0
                self.targetExposureLog2 = nil
                self.smoothExposureLog2 = log2(max(self.current.seconds * self.current.iso, 1e-12))
                self.hardwareApplyInFlight = false
                self.hardwareApplyStartedAt = nil
                let ev = Float(log2(max(self.current.seconds * self.current.iso, 1e-12)))
                self.dampedAE.reset(toEV: ev)
                self.dampedAppliedEV = ev
                self.lastDampedStepTime = nil
                self.hysteresis.reset(); self.faceTracker.reset()
            }
            let now = ProcessInfo.processInfo.systemUptime
            let admittedForSync = self.gate.admits(pts: pts.seconds, now: now)
            if admittedForSync, self.initialSerial != nil { self.initialSerial = nil }
            self.telemetry?.update(["aeSyncTimeouts": String(self.gate.timeoutCount), "aePreSyncDrops": String(self.gate.preSyncDrops)])
            guard let l = self.meter.percentiles(counts) else { return }
            self.lastPTS = pts.seconds
            let spotMean = context.meteringPoint == nil ? nil : spotCounts.flatMap { self.meter.mean($0) }
            var mat: AEMatrixMeter.Result?
            var tracked = (faceLogY: nil as Double?, weight: 0.0, justAcquired: false)
            if let grid {
                mat = AEMatrixMeter.evaluate(grid: grid, faces: self.latestFaces,
                    trackedFaceID: self.faceTracker.trackedFaceID,
                    facePriorityEnabled: self.facePriorityEnabled && context.meteringPoint == nil)
                tracked = self.faceTracker.update(faceLogY: mat?.faceLogY, rawWeight: mat?.faceWeight ?? 0,
                    faceID: mat?.trackedFaceID, now: now)
                if tracked.justAcquired { self.hysteresis.forceEngage() }
            }
            let frameProduct = actualExposureProduct ?? self.exposureProduct(at: pts.seconds)
            let hwEV100 = self.latestAperture.map {
                2.0 * log2($0) - log2(max(frameProduct / 100.0, 1e-12))
            } ?? self.lastHwEV100
            let meterDt: Float
            if let lastMeter = self.lastMeterTime {
                meterDt = Float(min(0.05, max(1.0 / 120.0, now - lastMeter)))
            } else {
                meterDt = Float(1.0 / Double(max(1, self.fps)))
            }
            self.lastSceneLP50 = l.p50
            self.lastHwEV100 = hwEV100
            let faceSkin = mat?.faceSkin ?? FaceSkinTelemetry()
            let pro = self.proStepEV(l: l, pts: pts.seconds, recording: context.recording, dt: meterDt,
                faceSkin: faceSkin, hwEV100: hwEV100, spotMean: spotMean,
                matrixLogY: mat?.matrixLogY, faceLogY: tracked.faceLogY, faceWeight: tracked.weight,
                brightCoverage: mat?.highKeyBrightCoverage ?? 0, neutralRatio: mat?.highKeyNeutralRatio ?? 0,
                meteringFrameProduct: frameProduct)
            self.pendingPullDownEV = pro.pullDown
            let minProduct = limits.minSeconds * limits.minISO
            let maxProduct = limits.maxSeconds * limits.maxISO
            let commandedProduct = min(maxProduct, max(minProduct, frameProduct * exp2(Double(pro.step))))
            if self.photoMode {
                let preferred = AEShutterPolicy.defaultSeconds(fps: self.fps, mains: self.mains, professional50Hz: self.professional50Hz)
                let safeDefault = AEShutterPolicy.safeRungs(mains: self.mains, limits: limits, fps: self.fps)
                    .first(where: { $0 <= preferred + 1e-12 }) ?? min(preferred, limits.maxSeconds, 1.0 / Double(self.fps))
                let remEV = log2(commandedProduct / max(self.current.seconds * self.current.iso, 1e-12))
                _ = self.ultraDarkGate.update(current: self.current, error: remEV, defaultSeconds: safeDefault, maxISO: limits.maxISO)
            }
            let target = self.exposureForProduct(commandedProduct, limits: limits, lP50: l.p50, hwEV100: hwEV100)
            self.lastMeterTime = now
            if self.onDiagnosticSample != nil, let diag = self.lastProDiag {
                self.emitDiagnosticSample(counts: counts, pts: pts.seconds, l: l, grid: grid,
                    matrixLogY: mat?.matrixLogY, pro: diag, frameProduct: frameProduct,
                    commandedProduct: commandedProduct, target: target, limits: limits)
            }
            let encoded = counts.withUnsafeBufferPointer { HistogramStatistics.evaluate($0) }
            let lutBias = Double(self.lutMeta.headroomBiasEV)
            self.telemetry?.update(["meterPTS": String(pts.seconds), "inputMode": String(context.mode.rawValue),
                "meterEpoch": String(context.epoch), "Y_p50": String(encoded.values[0]), "Y_p95": String(encoded.values[1]),
                "Y_p99": String(encoded.values[2]), "L_p50": String(l.p50), "L_p95": String(l.p95), "L_p99": String(l.p99),
                "deltaEV": String(pro.effective), "stepEV": String(pro.step), "userExposureBiasEV": String(self.bias),
                "lutBiasEV": String(lutBias), "L_p25": String(l.p25),
                "L_p75": String(l.p75), "L_p98": String(l.p98)])

            if self.smoothMode || context.recording {
                let currentEV = Float(log2(max(self.current.seconds * self.current.iso, 1e-12)))
                let frameEV = Float(log2(max(frameProduct, 1e-12)))
                if !self.dampedAppliedEV.isFinite {
                    self.dampedAE.reset(toEV: currentEV)
                    self.dampedAppliedEV = currentEV
                }
                let dampedDt: Float
                if let last = self.lastDampedStepTime {
                    dampedDt = Float(min(0.1, max(1.0 / 120.0, now - last)))
                } else {
                    dampedDt = Float(1.0 / Double(max(1, self.fps)))
                }
                self.lastDampedStepTime = now
                guard admittedForSync else {
                    if context.recording {
                        self.smoothExposureLog2 = log2(max(frameProduct, minProduct))
                    } else {
                        self.advanceSpring(targetLog2: Double(self.dampedAppliedEV), rampDt: Double(dampedDt))
                    }
                    return
                }
                let targetEV = frameEV + Float(pro.effective)
                let (appliedEV, didChange) = self.dampedAE.step(targetEV: targetEV, dt: dampedDt, recording: context.recording)
                self.dampedAppliedEV = appliedEV
                if context.recording {
                    self.smoothExposureLog2 = log2(max(frameProduct, minProduct))
                } else {
                    self.advanceSpring(targetLog2: Double(appliedEV), rampDt: Double(dampedDt))
                }
                if !didChange {
                    self.desiredProduct = nil
                    self.controlEpoch.withLock {
                        if $0.epoch == context.epoch { $0.settled = true }
                    }
                    return
                }
                let commandedProduct = min(maxProduct, max(minProduct, exp2(Double(appliedEV))))
                let hardwareStep = log2(commandedProduct / max(self.current.seconds * self.current.iso, 1e-12))
                let remEV = Double(targetEV - appliedEV)
                let target: AEExposure
                if self.photoMode {
                    let preferred = AEShutterPolicy.defaultSeconds(fps: self.fps, mains: self.mains, professional50Hz: self.professional50Hz)
                    let safeDefault = AEShutterPolicy.safeRungs(mains: self.mains, limits: limits, fps: self.fps)
                        .first(where: { $0 <= preferred + 1e-12 }) ?? min(preferred, limits.maxSeconds, 1.0 / Double(self.fps))
                    _ = self.ultraDarkGate.update(current: self.current, error: remEV, defaultSeconds: safeDefault, maxISO: limits.maxISO)
                    target = self.exposureForProduct(commandedProduct, limits: limits, lP50: l.p50, hwEV100: hwEV100)
                } else {
                    let sceneEV100Median = hwEV100 + log2(max(l.p50, 1e-4) / 0.18)
                    if self.mains == .hz50, sceneEV100Median < 10.8 {
                        target = self.exposureForProduct(commandedProduct, limits: limits, lP50: l.p50, hwEV100: hwEV100)
                    } else {
                        let preferred = AEShutterPolicy.defaultSeconds(fps: self.fps, mains: self.mains, professional50Hz: self.professional50Hz)
                        let safeDefault = AEShutterPolicy.safeRungs(mains: self.mains, limits: limits, fps: self.fps)
                            .first(where: { $0 <= preferred + 1e-12 }) ?? min(preferred, limits.maxSeconds, 1.0 / Double(self.fps))
                        let ultraDark = self.ultraDarkGate.update(current: self.current, error: remEV, defaultSeconds: safeDefault, maxISO: limits.maxISO)
                        target = AEShutterPolicy.target(current: self.current, step: hardwareStep, limits: limits,
                            preferredSeconds: preferred, mains: self.mains, fps: self.fps, ultraDark: ultraDark)
                    }
                }
                let shutterUnchanged = abs(log2(target.seconds / self.current.seconds)) <= 0.01
                let isoUnchanged = abs(log2(target.iso / self.current.iso)) <= 0.01
                self.controlEpoch.withLock {
                    if $0.epoch == context.epoch {
                        $0.settled = shutterUnchanged && isoUnchanged && abs(pro.effective) < 0.04
                    }
                }
                guard !shutterUnchanged || !isoUnchanged else { return }
                guard let apply = self.apply else { return }
                let serial = self.gate.begin(at: now)
                let previous = self.current
                let pullDown = pro.pullDown
                apply(target, context) { accepted, sync in
                    self.controlQueue.async {
                        guard self.accepts(context), self.gate.serial == serial else { return }
                        if !accepted { self.current = previous }
                        self.gate.complete(serial: serial, syncPTS: sync.isNumeric ? sync.seconds : nil)
                        if accepted {
                            let syncPTS = sync.isNumeric ? sync
                                : (self.lastPTS.isFinite ? CMTime(seconds: self.lastPTS + 0.050, preferredTimescale: 1_000_000_000) : .invalid)
                            if syncPTS.isNumeric {
                                self.recordExposureSync(syncPTS, product: target.seconds * target.iso, pullDown: pullDown)
                            }
                        }
                        self.telemetry?.update(["syncPTS": sync.isNumeric ? String(sync.seconds) : ""])
                    }
                }
                self.current = target
                return
            }

            let shutterUnchanged = abs(log2(target.seconds / self.current.seconds)) <= 0.01
            let isoUnchanged = abs(log2(target.iso / self.current.iso)) <= 0.01
            self.controlEpoch.withLock {
                if $0.epoch == context.epoch {
                    $0.settled = (shutterUnchanged && isoUnchanged) || abs(pro.effective) < 0.04
                }
            }
            let short = target.iso <= limits.minISO * 1.001 && target.seconds < AEShutterPolicy.flickerLimit(self.mains) - 1e-7
            let nd = self.ndGate.update(shortAtMinISO: short, now: now)
            if nd != self.ndRecommended { self.ndRecommended = nd; self.onNDRecommendation?(nd) }
            guard !shutterUnchanged || !isoUnchanged else { return }
            guard let apply = self.apply else { return }
            let serial = self.gate.begin(at: now)
            let previous = self.current
            let pullDown = pro.pullDown
            apply(target, context) { accepted, sync in
                self.controlQueue.async {
                    guard self.accepts(context), self.gate.serial == serial else { return }
                    if !accepted { self.current = previous }
                    self.gate.complete(serial: serial, syncPTS: sync.isNumeric ? sync.seconds : nil)
                    if accepted {
                        let syncPTS = sync.isNumeric ? sync
                            : (self.lastPTS.isFinite ? CMTime(seconds: self.lastPTS + 0.050, preferredTimescale: 1_000_000_000) : .invalid)
                        if syncPTS.isNumeric {
                            self.recordExposureSync(syncPTS, product: target.seconds * target.iso, pullDown: pullDown)
                        }
                    }
                    self.telemetry?.update(["syncPTS": sync.isNumeric ? String(sync.seconds) : ""])
                }
            }
            self.current = target
        }
    }
}
#endif
