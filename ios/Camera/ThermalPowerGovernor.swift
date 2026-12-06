import Foundation

struct M4DebugOverrides {
    var accelerated = false
    var thermal: CameraThermalState?
    var motionMagnitude: Double?
    static var available: Bool {
        #if DEBUG || M4_VALIDATION
        return true
        #else
        return false
        #endif
    }
    var hysteresis: Double { Self.available && accelerated ? 3 : 15 }
    var tripodDelay: Double { Self.available && accelerated ? 3 : 30 }
}

struct ThermalPowerGovernor {
    private(set) var state: CameraThermalState = .nominal
    private var recovery: CameraThermalState?
    private var recoverySince = 0.0
    mutating func update(_ input: CameraThermalState, at now: Double, hysteresis: Double = 15) {
        if input >= state { state = input; recovery = nil; return }
        if recovery != input { recovery = input; recoverySince = now }
        if now - recoverySince >= hysteresis { state = input; recovery = nil }
    }
}

#if os(iOS)
// All mutable governor/tripod state belongs to ExposureAEController.controlQueue.
final class CameraPowerController: @unchecked Sendable {
    struct Snapshot {
        let thermal: CameraThermalState
        let tripod: Bool
        let policy: EffectivePreviewPowerPolicy
    }
    private let queue: DispatchQueue
    private var governor = ThermalPowerGovernor()
    private var tripod = TripodCinemaDimController()
    private var overrides = M4DebugOverrides()
    init(queue: DispatchQueue) { self.queue = queue }
    func configureValidation(_ enabled: Bool, thermal: CameraThermalState? = nil, motion: Double? = nil) {
        queue.async {
            guard M4DebugOverrides.available else { return }
            self.overrides.accelerated = enabled; self.overrides.thermal = thermal; self.overrides.motionMagnitude = motion
        }
    }
    func touch() { queue.async { self.tripod.wake(at: ProcessInfo.processInfo.systemUptime) } }
    func tick(fps: Int, recording: Bool, active: Bool) async -> Snapshot {
        await withCheckedContinuation { c in queue.async {
            let now = ProcessInfo.processInfo.systemUptime
            let actual = CameraThermalState(rawValue: ProcessInfo.processInfo.thermalState.rawValue) ?? .critical
            let requested = M4DebugOverrides.available ? self.overrides.thermal ?? actual : actual
            self.governor.update(max(actual, requested), at: now, hysteresis: self.overrides.hysteresis)
            let sample = MotionTelemetryService.shared.snapshot(at: now)
            let simulated = M4DebugOverrides.available ? self.overrides.motionMagnitude : nil
            self.tripod.update(recording: recording && active, at: now,
                sampleTime: simulated == nil ? sample?.uptime : floor(now * 4) / 4,
                magnitude: simulated ?? sample?.rotationMagnitude, delay: self.overrides.tripodDelay)
            let p = PreviewPowerPolicyResolver.resolve(fps: fps, thermal: self.governor.state, tripod: self.tripod.dimmed)
            c.resume(returning: Snapshot(thermal: self.governor.state, tripod: self.tripod.dimmed, policy: p))
        } }
    }
}
#endif
