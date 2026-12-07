import Foundation

@MainActor
final class StreamMotionMonitor {
    private var timer: Timer?
    private var stationarySince: Double?
    private var sampledAt = -Double.infinity
    private var gravityZ = 0.0
    var onMovement: (() -> Void)?
    var available: Bool { MotionTelemetryService.shared.available }

    func start() {
        guard available, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      let value = MotionTelemetryService.shared.snapshot(at: ProcessInfo.processInfo.systemUptime),
                      value.uptime > self.sampledAt else { return }
                self.sample(speed: value.rotationMagnitude, gravityZ: value.gravityZ, now: value.uptime)
            }
        }
    }
    func stop() {
        timer?.invalidate(); timer = nil
        stationarySince = nil; sampledAt = -Double.infinity
    }
    private func sample(speed: Double, gravityZ: Double, now: Double) {
        sampledAt = now; self.gravityZ = gravityZ
        if speed < 0.05 { if stationarySince == nil { stationarySince = now } }
        else { stationarySince = nil; onMovement?() }
    }
    func stationarySeconds(at now: Double) -> Double? {
        guard now - sampledAt < 0.5, let stationarySince else { return nil }
        return max(0, now - stationarySince)
    }
    func faceDown(at now: Double) -> Bool { now - sampledAt < 0.5 && gravityZ > 0.85 }
}
