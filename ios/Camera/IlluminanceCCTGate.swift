import Foundation

struct CameraColorControls: Sendable, Equatable {
    static let ndStops = [0, 2, 3, 4, 5, 6]
    var ndCompensationStops = 0
    var preserveAmbientWarmth = false
    var baseOpacity: Float = 1
    var lookOpacity: Float = 1
    var neutralRec709 = false
    var naturalSDR = false
    var standardDisplayHLG = false
    var pureLutOnly = false
    var freezeIlluminant = false
    var whiteBalanceAB: Float = 0
    var whiteBalanceGM: Float = 0
    var sanitized: Self {
        var value = self
        if !Self.ndStops.contains(value.ndCompensationStops) { value.ndCompensationStops = 0 }
        func clamp(_ x: Float, _ lower: Float, _ upper: Float, _ fallback: Float) -> Float {
            x.isFinite ? min(upper, max(lower, x)) : fallback
        }
        value.baseOpacity = clamp(baseOpacity, 0, 1, 1); value.lookOpacity = clamp(lookOpacity, 0, 1, 1)
        value.whiteBalanceAB = clamp(whiteBalanceAB, -1, 1, 0); value.whiteBalanceGM = clamp(whiteBalanceGM, -1, 1, 0)
        return value
    }
}

struct CameraIlluminanceSample: Sendable {
    let aperture: Double, shutterSeconds: Double, iso: Double, cctKelvin: Double
}

struct IlluminanceCCTGate {
    private(set) var lastPublishedDamp: Double?
    private(set) var lastPublishedAt: Double?
    private var lastAutomaticAttempt: Double?
    static func sceneEV100(_ sample: CameraIlluminanceSample, ndStops: Int) -> Double? {
        guard [sample.aperture, sample.shutterSeconds, sample.iso, sample.cctKelvin].allSatisfy({ $0.isFinite && $0 > 0 }),
              CameraColorControls.ndStops.contains(ndStops) else { return nil }
        let ev = 2 * log2(sample.aperture) - log2(sample.shutterSeconds) - log2(sample.iso / 100) + Double(ndStops)
        return ev.isFinite ? ev : nil
    }
    static func smoothstep(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
    static func effectiveDamp(_ sample: CameraIlluminanceSample, controls: CameraColorControls) -> Double? {
        if controls.preserveAmbientWarmth { return 0 }
        guard let ev = sceneEV100(sample, ndStops: controls.ndCompensationStops) else { return nil }
        let cctWeight = smoothstep((3800 - sample.cctKelvin) / 1100)
        let evWeight = 1 - smoothstep((ev - 7) / 1.5)
        return 0.30 * cctWeight * evWeight
    }
    // Frozen M1 uses d = 0.55 * smoothstep((4200 - CCT)/1500).
    // Closed-form inverse of 3x²-2x³, covering both scalar and SIMD M1 paths.
    static func equivalentCCT(for damp: Double) -> Double {
        let d = damp.isFinite ? min(0.30, max(0, damp)) : 0
        let t = d / 0.55
        let x = 0.5 - sin(asin(1 - 2 * t) / 3)
        return 4200 - 1500 * x
    }
    mutating func shouldRequestAutomatic(damp: Double, now: Double, recording: Bool) -> Bool {
        guard !recording, damp.isFinite, now.isFinite else { return false }
        if let lastPublishedAt, now - lastPublishedAt < 0.250 { return false }
        if let lastAutomaticAttempt, now - lastAutomaticAttempt < 0.250 { return false }
        if let previous = lastPublishedDamp {
            let changedEndpoint = (damp == 0 || damp == 0.30) && damp != previous
            guard abs(damp - previous) >= 0.02 - 1e-12 || changedEndpoint else { return false }
        }
        lastAutomaticAttempt = now
        return true
    }
    mutating func published(damp: Double, at now: Double) {
        lastPublishedDamp = damp; lastPublishedAt = now
    }
}

#if canImport(os)
import os

// One control queue for AE and scene math; one separate producer for M1 baking.
// Only the tiny final LUT publication is serialized with recording admission.
final class CameraColorController: @unchecked Sendable {
    struct Request: Sendable {
        let revision: UInt64, serial: UInt64, mode: AEInputMode, controls: CameraColorControls, damp: Double, automatic: Bool
        var equivalentCCT: Double { IlluminanceCCTGate.equivalentCCT(for: damp) }
    }
    private struct Admission {
        var revision: UInt64 = 0; var serial: UInt64 = 0; var recording = false; var suspended = false
        var mode: AEInputMode?; var staticReadOnlyLut = false
    }
    private let admission = OSAllocatedUnfairLock(initialState: Admission())
    private let queue: DispatchQueue
    private var gate = IlluminanceCCTGate()
    private var latest: CameraIlluminanceSample?
    private var controls = CameraColorControls()
    // Installed before capture, with the same single M1 producer as manual LUTs.
    var onBakeRequest: ((Request) -> Void)?
    var onTelemetry: (([String: String]) -> Void)?
    var automaticPublication: ((() -> Void) -> Bool)?
    init(queue: DispatchQueue) { self.queue = queue }
    var isRecording: Bool { admission.withLock { $0.recording } }
    #if H65_LIVE_UI
    var uiRequestSerial: UInt64 { admission.withLock { $0.serial } }
    #endif
    func configure(mode: AEInputMode) {
        let revision = admission.withLock { $0.revision &+= 1; $0.mode = mode; return $0.revision }
        queue.async {
            self.latest = nil; self.gate = IlluminanceCCTGate()
            self.request(manual: true, revision: revision)
        }
    }
    func setRecording(_ recording: Bool) {
        admission.withLock { if $0.recording != recording { $0.revision &+= 1; $0.recording = recording } }
    }
    func setAutomaticSuspended(_ suspended: Bool) {
        admission.withLock { $0.revision &+= 1; $0.suspended = suspended }
    }
    func setStaticReadOnlyLut(_ enabled: Bool) {
        admission.withLock { $0.staticReadOnlyLut = enabled }
    }
    func setControls(_ controls: CameraColorControls) {
        let revision = admission.withLock { $0.revision &+= 1; return $0.revision }
        queue.async {
            self.controls = controls.sanitized
            self.onTelemetry?(["ndStops": String(self.controls.ndCompensationStops), "preserveAmbientWarmth": String(self.controls.preserveAmbientWarmth),
                "baseOpacity": String(self.controls.baseOpacity), "lookOpacity": String(self.controls.lookOpacity),
                "wbAB": String(self.controls.whiteBalanceAB), "wbGM": String(self.controls.whiteBalanceGM)])
            self.request(manual: true, revision: revision)
        }
    }
    func observe(_ sample: CameraIlluminanceSample) {
        let revision = admission.withLock { $0.revision }
        queue.async {
            guard self.admission.withLock({
                    $0.revision == revision && !$0.recording && !$0.suspended && !$0.staticReadOnlyLut
                }),
                  IlluminanceCCTGate.sceneEV100(sample, ndStops: self.controls.ndCompensationStops) != nil else { return }
            self.latest = sample
            self.request(manual: false, revision: revision)
        }
    }
    private func request(manual: Bool, revision: UInt64) {
        let state = admission.withLock { $0 }
        guard state.revision == revision, let mode = state.mode, manual || (!state.recording && !state.suspended) else { return }
        let measuredDamp = latest.flatMap { IlluminanceCCTGate.effectiveDamp($0, controls: controls) } ?? 0
        // A hardware WB lock must not simultaneously change the published look.
        // Keep the last published illuminant compensation until AWB resumes.
        let damp = controls.freezeIlluminant ? (gate.lastPublishedDamp ?? measuredDamp) : measuredDamp
        onTelemetry?(["requestedDamp": String(damp)])
        let now = ProcessInfo.processInfo.systemUptime
        guard manual || gate.shouldRequestAutomatic(damp: damp, now: now, recording: state.recording) else { return }
        let serial = admission.withLock { $0.serial &+= 1; return $0.serial }
        onBakeRequest?(Request(revision: revision, serial: serial, mode: mode, controls: controls, damp: damp, automatic: !manual))
    }
    // Runs on the M1 producer; no bake, upload or hardware lock under this lock.
    func publish(_ request: Request, action: () -> Void) -> Bool {
        admission.withLock {
            guard $0.revision == request.revision, $0.mode == request.mode,
                  $0.serial == request.serial,
                  !request.automatic || (!$0.recording && !$0.suspended) else { return false }
            if request.automatic, let automaticPublication { return automaticPublication(action) }
            action(); return true
        }
    }
    func isCurrent(_ request: Request) -> Bool {
        admission.withLock { $0.revision == request.revision && $0.serial == request.serial &&
            (!request.automatic || (!$0.recording && !$0.suspended)) }
    }
    func didPublish(_ request: Request, at time: Double) {
        queue.async {
            self.onTelemetry?(["d_eff": String(request.damp), "equivalentCCT": String(request.equivalentCCT)])
            guard self.admission.withLock({ $0.revision == request.revision }) else { return }
            self.gate.published(damp: request.damp, at: time)
        }
    }
}
#endif
