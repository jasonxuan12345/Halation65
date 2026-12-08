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
            let a = 0.17883277, b = 0.28466892, c = 0.55991073
            let scene = p <= 0.5 ? p * p / 3 : (exp((p - c) / a) + b) / 12
            return scene * 3.7741181 // BT.2408 kappa, shared scene-linear scale.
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
    static func evAdaptiveBiasEV(sceneEV100: Double?, faceWeight: Double = 0) -> Double {
        guard let ev = sceneEV100, ev.isFinite else { return 0 }
        let u = min(1.0, max(0.0, (7.5 - ev) / 5.5))
        let t = u * u * (3.0 - 2.0 * u)
        let fw = min(1.0, max(0.0, faceWeight))
        return -0.45 * t * (1.0 - 0.85 * fw)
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
        let evFloor = log2(mode.darkFloorP50) - logLuma(l.p50)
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
    static func safeRungs(mains: AEMainsFrequency, limits: AEHardwareLimits, fps: Int) -> [Double] {
        let cap = min(limits.maxSeconds, 1.0 / Double(max(1, fps)))
        let denominators: [Double] = mains == .hz50
            ? [50, 100, 200, 300, 400, 500, 600, 800, 1000, 1200, 1600, 2000]
            : [60, 120, 240, 360, 480, 720, 960, 1440, 1920]
        var seconds = denominators.map { 1 / $0 }
        // Continue integer mains multiples for devices that support shorter exposures.
        let base = mains == .hz50 ? 50.0 : 60.0
        var denominator = denominators.last! + base
        while 1 / denominator >= limits.minSeconds {
            seconds.append(1 / denominator); denominator += base
        }
        return seconds.filter { $0 >= limits.minSeconds && $0 <= cap + 1e-12 }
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
struct AEControlAdmission {
    var epoch: UInt64 = 0
    var mode: AEInputMode = .bt1886
    var active = false, recording = false, waking = false
    var recordingLocksExposure = true
    var meteringPoint: AEMeteringPoint?
    var settled = false
    var recordingToken: UInt64?
    var committedExposure: AEExposure?
    var context: AEControlContext? {
        active && !(recording && recordingLocksExposure) && !waking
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
    private var exposureHistory: [(pts: Double, product: Double)] = []
    private var lastRampTime: Double?
    // These closures are installed once before capture.
    var apply: ((AEExposure, Context, @escaping (Bool, CMTime) -> Void) -> Void)?
    var onNDRecommendation: ((Bool) -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?
    private var bias = 0.0
    private var lutHeadroomBiasEV = 0.0
    private var mains: AEMainsFrequency = .hz50
    private var professional50Hz = false
    var smoothMode = false
    private var hysteresis = AEHysteresisGate()
    private var faceTracker = AEFaceTracker()
    private var latestFaces: [AEFaceBox] = []
    private var latestAperture: Double?
    private var facePriorityEnabled = true

    var frameContext: Context? { controlEpoch.withLock { $0.context } }
    var recordingToken: UInt64? { controlEpoch.withLock { $0.recordingToken } }
    var currentControlEpoch: UInt64 { controlEpoch.withLock { $0.epoch } }
    var lastCommittedExposure: AEExposure? { controlEpoch.withLock { $0.committedExposure } }
    var recordingLocksExposure: Bool { controlEpoch.withLock { $0.recordingLocksExposure } }
    func setRecordingLocksExposure(_ locked: Bool) {
        controlEpoch.withLock {
            guard $0.recordingLocksExposure != locked else { return }
            $0.recordingLocksExposure = locked; $0.epoch &+= 1; $0.settled = false
        }
    }
    func setMeteringPoint(_ point: AEMeteringPoint?) {
        controlEpoch.withLock {
            guard $0.meteringPoint != point else { return }
            $0.meteringPoint = point; $0.epoch &+= 1; $0.settled = false
        }
        controlQueue.async { self.hysteresis.forceEngage() }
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
            self.exposureHistory = [(-Double.infinity, initial.seconds * initial.iso)]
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
                self.exposureHistory.append((sync.seconds, product))
                self.trimExposureHistory()
            }
            self.telemetry?.update(["syncPTS": sync.isNumeric ? String(sync.seconds) : ""])
        }
    }
    func setUserExposureBiasEV(_ value: Double) {
        controlQueue.async {
            self.bias = value.isFinite ? min(2, max(-2, value)) : 0
            self.hysteresis.forceEngage()
        }
    }
    func setLutHeadroomBiasEV(_ value: Double) {
        controlQueue.async { self.lutHeadroomBiasEV = value.isFinite ? min(0.25, max(-0.6, value)) : 0 }
    }
    func setMainsFrequency(_ frequency: AEMainsFrequency, professional50Hz: Bool = false) {
        controlQueue.async { self.mains = frequency; self.professional50Hz = professional50Hz }
    }
    private func resetFeedback() {
        gate = AESyncGate(); lastPTS = -.infinity; lastMeterTime = nil; ndGate = AENDRecommendationGate()
        initialSerial = nil; desiredProduct = nil; exposureHistory = []; lastRampTime = nil
        hysteresis.reset(); faceTracker.reset()
        if ndRecommended { ndRecommended = false; onNDRecommendation?(false) }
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
        guard let targetProduct = desiredProduct else { return }
        let currentProduct = current.seconds * current.iso
        let remEV = log2(targetProduct / max(currentProduct, 1e-12))
        controlEpoch.withLock {
            if $0.epoch == context.epoch { $0.settled = abs(remEV) < 0.035 }
        }
        if abs(remEV) < 0.03 { return }
        if let lastRampTime {
            let elapsed = now - lastRampTime
            guard elapsed >= 0.014 else { return }
            let dt = min(0.05, max(1.0 / 120.0, elapsed))
            self.lastRampTime = now
            applyRampStep(remEV: remEV, rampDt: dt, context: context, limits: limits, now: now)
        } else {
            lastRampTime = now
            applyRampStep(remEV: remEV, rampDt: 1.0 / Double(max(1, fps)), context: context, limits: limits, now: now)
        }
        _ = latestError
    }

    private func applyRampStep(remEV: Double, rampDt: Double, context: Context, limits: AEHardwareLimits, now: Double) {
        let step = AEMeter.smoothStep(remEV, dt: rampDt, recording: context.recording)
        let preferred = AEShutterPolicy.defaultSeconds(fps: fps, mains: mains, professional50Hz: professional50Hz)
        let safeDefault = AEShutterPolicy.safeRungs(mains: mains, limits: limits, fps: fps)
            .first(where: { $0 <= preferred + 1e-12 }) ?? min(preferred, limits.maxSeconds, 1.0 / Double(fps))
        let ultraDark = ultraDarkGate.update(current: current, error: remEV, defaultSeconds: safeDefault, maxISO: limits.maxISO)
        let target = AEShutterPolicy.target(current: current, step: step, limits: limits,
            preferredSeconds: preferred, mains: mains, fps: fps, ultraDark: ultraDark)
        let smooth = smoothMode || context.recording
        let evThreshold = smooth ? 0.005 : 0.01
        let shutterUnchanged = abs(log2(target.seconds / current.seconds)) <= evThreshold
        let isoUnchanged = abs(log2(target.iso / current.iso)) <= evThreshold
        guard !shutterUnchanged || !isoUnchanged else { return }
        guard let apply else { return }
        let serial = gate.begin(at: now)
        let previous = current
        apply(target, context) { accepted, sync in
            self.controlQueue.async {
                guard self.accepts(context) else { return }
                if self.gate.serial == serial {
                    if !accepted { self.current = previous }
                    self.gate.complete(serial: serial, syncPTS: sync.isNumeric ? sync.seconds : nil)
                }
                if accepted, sync.isNumeric {
                    let product = target.seconds * target.iso
                    self.exposureHistory.append((sync.seconds, product))
                    self.trimExposureHistory()
                }
                self.telemetry?.update(["syncPTS": sync.isNumeric ? String(sync.seconds) : ""])
            }
        }
        current = target
    }
    func submit(counts: [UInt32], pts: CMTime, context: Context, spotCounts: [UInt32]? = nil,
                grid: [SIMD4<Float>]? = nil) {
        controlQueue.async {
            guard self.accepts(context), let limits = self.limits, pts.isNumeric,
                  pts.seconds > self.lastPTS else { return }
            if self.feedbackEpoch != context.epoch {
                // Recording/focus changes invalidate queued setters. Rebase
                // on the last hardware claim, retaining its in-flight sync gate.
                self.current = self.lastCommittedExposure ?? self.current
                self.lastMeterTime = nil; self.feedbackEpoch = context.epoch
                self.desiredProduct = nil
                self.exposureHistory = [(-Double.infinity, self.current.seconds * self.current.iso)]
                self.lastRampTime = nil
                self.hysteresis.reset(); self.faceTracker.reset()
            }
            let now = ProcessInfo.processInfo.systemUptime
            var admitted = self.gate.admits(pts: pts.seconds, now: now)
            if admitted, self.initialSerial != nil { self.initialSerial = nil }
            if (self.smoothMode || context.recording), self.initialSerial == nil { admitted = true }
            self.telemetry?.update(["aeSyncTimeouts": String(self.gate.timeoutCount), "aePreSyncDrops": String(self.gate.preSyncDrops)])
            guard admitted, let l = self.meter.percentiles(counts) else { return }
            self.lastPTS = pts.seconds
            let spotMean = context.meteringPoint == nil ? nil : spotCounts.flatMap { self.meter.mean($0) }
            if self.smoothMode || context.recording {
                let frameProduct = self.exposureProduct(at: pts.seconds)
                let sceneEV100: Double? = (grid != nil)
                    ? self.latestAperture.map { 2.0 * log2($0) - log2(max(frameProduct / 100.0, 1e-12)) }
                    : nil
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
                let error = AEMeter.s9Error(l, mode: self.meter.mode, biasEV: self.bias + self.lutHeadroomBiasEV,
                    spotMean: spotMean, matrixLogY: mat?.matrixLogY, faceLogY: tracked.faceLogY,
                    faceWeight: tracked.weight, sceneEV100: sceneEV100)
                let minProduct = limits.minSeconds * limits.minISO
                let maxProduct = limits.maxSeconds * limits.maxISO
                let rawDesired = min(maxProduct, max(minProduct, frameProduct * exp2(error)))
                let currentProduct = self.current.seconds * self.current.iso
                let remEV = log2(rawDesired / max(currentProduct, 1e-12))
                if self.hysteresis.shouldAdjust(errorEV: remEV, now: now, recording: context.recording) {
                    self.desiredProduct = rawDesired
                } else {
                    self.desiredProduct = nil
                    self.controlEpoch.withLock {
                        if $0.epoch == context.epoch { $0.settled = true }
                    }
                }
                self.lastMeterTime = now
                let encoded = counts.withUnsafeBufferPointer { HistogramStatistics.evaluate($0) }
                self.telemetry?.update(["meterPTS": String(pts.seconds), "inputMode": String(context.mode.rawValue),
                    "meterEpoch": String(context.epoch), "Y_p50": String(encoded.values[0]), "Y_p95": String(encoded.values[1]),
                    "Y_p99": String(encoded.values[2]), "L_p50": String(l.p50), "L_p95": String(l.p95), "L_p99": String(l.p99),
                    "deltaEV": String(error), "stepEV": "0", "userExposureBiasEV": String(self.bias),
                    "lutBiasEV": String(self.lutHeadroomBiasEV), "L_p25": String(l.p25),
                    "L_p75": String(l.p75), "L_p98": String(l.p98)])
                self.stepRamp(now: now, context: context, limits: limits, latestError: error)
                return
            }
            let error = AEMeter.s9Error(l, mode: self.meter.mode, biasEV: self.bias + self.lutHeadroomBiasEV, spotMean: spotMean)
            let step = AEMeter.step(error)
            let encoded = counts.withUnsafeBufferPointer { HistogramStatistics.evaluate($0) }
            self.telemetry?.update(["meterPTS": String(pts.seconds), "inputMode": String(context.mode.rawValue),
                "meterEpoch": String(context.epoch), "Y_p50": String(encoded.values[0]), "Y_p95": String(encoded.values[1]),
                "Y_p99": String(encoded.values[2]), "L_p50": String(l.p50), "L_p95": String(l.p95), "L_p99": String(l.p99),
                "deltaEV": String(error), "stepEV": String(step), "userExposureBiasEV": String(self.bias),
                "lutBiasEV": String(self.lutHeadroomBiasEV), "L_p25": String(l.p25),
                "L_p75": String(l.p75), "L_p98": String(l.p98)])
            let preferred = AEShutterPolicy.defaultSeconds(fps: self.fps, mains: self.mains,
                professional50Hz: self.professional50Hz)
            let safeDefault = AEShutterPolicy.safeRungs(mains: self.mains, limits: limits, fps: self.fps)
                .first(where: { $0 <= preferred + 1e-12 }) ?? min(preferred, limits.maxSeconds, 1.0 / Double(self.fps))
            let ultraDark = self.ultraDarkGate.update(current: self.current, error: error,
                defaultSeconds: safeDefault, maxISO: limits.maxISO)
            self.lastMeterTime = now
            let target = AEShutterPolicy.target(current: self.current, step: step, limits: limits,
                preferredSeconds: preferred, mains: self.mains, fps: self.fps, ultraDark: ultraDark)
            let shutterUnchanged = abs(log2(target.seconds / self.current.seconds)) <= 0.01
            let isoUnchanged = abs(log2(target.iso / self.current.iso)) <= 0.01
            self.controlEpoch.withLock {
                if $0.epoch == context.epoch {
                    $0.settled = (shutterUnchanged && isoUnchanged) || (self.smoothMode && abs(error) < 0.04)
                }
            }
            let short = target.iso <= limits.minISO * 1.001 && target.seconds < AEShutterPolicy.flickerLimit(self.mains) - 1e-7
            let nd = self.ndGate.update(shortAtMinISO: short, now: now)
            if nd != self.ndRecommended { self.ndRecommended = nd; self.onNDRecommendation?(nd) }
            guard !shutterUnchanged || !isoUnchanged else { return }
            guard let apply = self.apply else { return }
            let serial = self.gate.begin(at: now)
            let previous = self.current
            apply(target, context) { accepted, sync in
                self.controlQueue.async {
                    guard self.accepts(context), self.gate.serial == serial else { return }
                    if !accepted { self.current = previous }
                    self.gate.complete(serial: serial, syncPTS: sync.isNumeric ? sync.seconds : nil)
                    self.telemetry?.update(["syncPTS": sync.isNumeric ? String(sync.seconds) : ""])
                }
            }
            self.current = target
        }
    }
}
#endif
