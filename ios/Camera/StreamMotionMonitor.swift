import CoreMotion
import Foundation

@MainActor
final class StreamMotionMonitor {
    private let manager = CMMotionManager()
    private var stationarySince: Double?
    private var sampledAt = -Double.infinity
    private var gravityZ = 0.0
    var onMovement: (() -> Void)?
    var available: Bool { manager.isDeviceMotionAvailable }

    func start() {
        guard available, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 0.05
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            let r = motion.rotationRate
            let speed = sqrt(r.x * r.x + r.y * r.y + r.z * r.z)
            let z = motion.gravity.z
            let now = ProcessInfo.processInfo.systemUptime
            Task { @MainActor in self?.sample(speed: speed, gravityZ: z, now: now) }
        }
    }
    func stop() {
        manager.stopDeviceMotionUpdates()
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
