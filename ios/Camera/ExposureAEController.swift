import Foundation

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
        case .bt1886: return pow(max(0, p), 2.2) * 1.283
        }
    }
    var highlightTarget: Double {
        ceilP98
    }
    var keyTarget: Double { self == .appleLog ? 0.165 : 0.148 }
    var ceilP95: Double { self == .appleLog ? 0.90 : 0.72 }
    var ceilP98: Double { self == .appleLog ? 1.35 : 0.95 }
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
                biasEV: log2(max(target, Double.leastNormalMagnitude) / AEInputMode.appleLog.highlightTarget))
    }
    private static func smoothMin(_ a: Double, _ b: Double, eps: Double) -> Double {
        0.5 * (a + b - hypot(a - b, eps))
    }
    private static func smoothMax(_ a: Double, _ b: Double, eps: Double) -> Double {
        0.5 * (a + b + hypot(a - b, eps))
    }
    static func s9Error(_ l: AELinearPercentiles, mode: AEInputMode, biasEV: Double = 0) -> Double {
        // Keep all positive samples proportional under scene scaling. Only
        // nonpositive Log toe/black samples need a numerical log floor.
        func logLuma(_ value: Double) -> Double { log2(max(value, Double.leastNormalMagnitude)) }
        let keyLog = 0.65 * logLuma(l.p50) + 0.35 * logLuma(l.p75)
        let evKey = log2(mode.keyTarget) + biasEV - keyLog
        let evCeil95 = log2(mode.ceilP95) + biasEV - logLuma(l.p95)
        let evCeil98 = log2(mode.ceilP98) + biasEV - logLuma(l.p98)
        let evCeil = smoothMin(evCeil95, evCeil98, eps: 0.12)
        let evProtect = smoothMin(evKey, evCeil, eps: 0.14)
        let evGuarded = smoothMax(evProtect, evKey - mode.maxPullDownEV, eps: 0.14)
        let evFloor = log2(mode.darkFloorP50) - logLuma(l.p50)
        // p99 intentionally does not meter sub-1% point lights. Every branch
        // shifts by -log2(scale), so positive scene scaling has slope -1 EV/EV.
        return smoothMax(evGuarded, evFloor, eps: 0.14)
    }
    static func step(_ error: Double) -> Double {
        error.isFinite && abs(error) >= 0.08 ? min(0.25, max(-0.25, error)) : 0
    }
    static func smoothStep(_ error: Double, dt: Double) -> Double {
        guard error.isFinite, abs(error) >= 0.03 else { return 0 }
        let clampedDt = dt.isFinite ? min(0.2, max(1.0 / 120.0, dt)) : (1.0 / 30.0)
        // 指数趋近（时间常数 ~0.22s），大误差收敛快、小误差细腻，单步上限 0.12 EV 防台阶
        let alpha = 1.0 - exp(-clampedDt / 0.22)
        let raw = error * alpha
        let minStep = 0.015
        let magnitude = min(0.12, max(min(abs(error), minStep), abs(raw)))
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
        return 1 / (2 * Double(fps))
    }
    static func flickerLimit(_ mains: AEMainsFrequency) -> Double { mains == .hz50 ? 1 / 100 : 1 / 120 }
    static func motionAdjustedSeconds(_ seconds: Double, rotationMagnitude: Double) -> Double {
        seconds / (rotationMagnitude > 0.6 ? min(2, rotationMagnitude / 0.6) : 1)
    }
    static func target(current: AEExposure, step: Double, limits: AEHardwareLimits,
                       preferredSeconds: Double, mains: AEMainsFrequency) -> AEExposure {
        let ceiling = min(limits.maxSeconds, max(limits.minSeconds, preferredSeconds))
        let product = current.seconds * current.iso * exp2(step)
        var seconds = ceiling
        if product < limits.minISO * ceiling {
            // At the ISO floor first use the last useful anti-flicker shutter.
            // Below it, vary continuously; there is deliberately no 1/200 rung.
            seconds = min(ceiling, max(limits.minSeconds, flickerLimit(mains)))
        }
        let iso = min(limits.maxISO, max(limits.minISO, product / seconds))
        seconds = min(ceiling, max(limits.minSeconds, product / iso))
        return AEExposure(seconds: seconds, iso: iso)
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

struct AEControlContext: Sendable { let epoch: UInt64; let mode: AEInputMode }
struct AEControlAdmission {
    var epoch: UInt64 = 0
    var mode: AEInputMode = .bt1886
    var active = false, recording = false, waking = false
    var settled = false
    var recordingToken: UInt64?
    var committedExposure: AEExposure?
    var context: AEControlContext? { active && !recording && !waking ? AEControlContext(epoch: epoch, mode: mode) : nil }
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
    private var filteredShutter = 1.0 / 60
    private var lastMeterTime: Double?
    // These closures are installed once before capture.
    var apply: ((AEExposure, Context, @escaping (Bool, CMTime) -> Void) -> Void)?
    var onNDRecommendation: ((Bool) -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?
    private var bias = 0.0
    private var lutHeadroomBiasEV = 0.0
    private var mains: AEMainsFrequency = .hz50
    private var professional50Hz = false
    var smoothMode = false

    var frameContext: Context? { controlEpoch.withLock { $0.context } }
    var recordingToken: UInt64? { controlEpoch.withLock { $0.recordingToken } }
    var currentControlEpoch: UInt64 { controlEpoch.withLock { $0.epoch } }
    var lastCommittedExposure: AEExposure? { controlEpoch.withLock { $0.committedExposure } }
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
            controlQueue.async { self.resetFeedback() }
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
            self.filteredShutter = AEShutterPolicy.defaultSeconds(fps: fps, mains: self.mains)
            self.resetFeedback()
            if waitForInitialSync { self.initialSerial = self.gate.begin(at: ProcessInfo.processInfo.systemUptime) }
        }
        return context
    }
    func initialExposureDidApply(_ sync: CMTime, context: Context) {
        controlQueue.async {
            guard self.accepts(context), let serial = self.initialSerial else { return }
            self.gate.complete(serial: serial, syncPTS: sync.isNumeric ? sync.seconds : nil)
            self.telemetry?.update(["syncPTS": sync.isNumeric ? String(sync.seconds) : ""])
        }
    }
    func setUserExposureBiasEV(_ value: Double) {
        controlQueue.async { self.bias = value.isFinite ? min(2, max(-2, value)) : 0 }
    }
    func setLutHeadroomBiasEV(_ value: Double) {
        controlQueue.async { self.lutHeadroomBiasEV = value.isFinite ? min(0.25, max(-0.6, value)) : 0 }
    }
    func setMainsFrequency(_ frequency: AEMainsFrequency, professional50Hz: Bool = false) {
        controlQueue.async { self.mains = frequency; self.professional50Hz = professional50Hz }
    }
    private func resetFeedback() {
        gate = AESyncGate(); lastPTS = -.infinity; lastMeterTime = nil; ndGate = AENDRecommendationGate()
        initialSerial = nil
        if ndRecommended { ndRecommended = false; onNDRecommendation?(false) }
    }
    func submit(counts: [UInt32], pts: CMTime, context: Context) {
        controlQueue.async {
            guard self.accepts(context), let limits = self.limits, pts.isNumeric,
                  pts.seconds > self.lastPTS else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let admitted = self.gate.admits(pts: pts.seconds, now: now)
            self.telemetry?.update(["aeSyncTimeouts": String(self.gate.timeoutCount), "aePreSyncDrops": String(self.gate.preSyncDrops)])
            guard admitted, let l = self.meter.percentiles(counts) else { return }
            self.lastPTS = pts.seconds
            let error = AEMeter.s9Error(l, mode: self.meter.mode, biasEV: self.bias + self.lutHeadroomBiasEV)
            let dt = max(0, now - (self.lastMeterTime ?? now))
            let step = self.smoothMode ? AEMeter.smoothStep(error, dt: dt) : AEMeter.step(error)
            let encoded = counts.withUnsafeBufferPointer { HistogramStatistics.evaluate($0) }
            self.telemetry?.update(["meterPTS": String(pts.seconds), "inputMode": String(context.mode.rawValue),
                "meterEpoch": String(context.epoch), "Y_p50": String(encoded.values[0]), "Y_p95": String(encoded.values[1]),
                "Y_p99": String(encoded.values[2]), "L_p50": String(l.p50), "L_p95": String(l.p95), "L_p99": String(l.p99),
                "deltaEV": String(error), "stepEV": String(step), "userExposureBiasEV": String(self.bias),
                "lutBiasEV": String(self.lutHeadroomBiasEV), "L_p25": String(l.p25),
                "L_p75": String(l.p75), "L_p98": String(l.p98)])
            let motion = MotionTelemetryService.shared.snapshot(at: now)?.rotationMagnitude ?? 0
            let preferred = AEShutterPolicy.motionAdjustedSeconds(
                AEShutterPolicy.defaultSeconds(fps: self.fps, mains: self.mains,
                    professional50Hz: self.professional50Hz), rotationMagnitude: motion)
            self.filteredShutter += (preferred - self.filteredShutter) * (1 - exp(-dt / 0.25))
            self.lastMeterTime = now
            let target = AEShutterPolicy.target(current: self.current, step: step, limits: limits,
                preferredSeconds: self.filteredShutter, mains: self.mains)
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
