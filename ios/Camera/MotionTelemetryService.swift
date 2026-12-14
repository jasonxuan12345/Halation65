import Foundation

enum MotionTelemetryRate: Double { case stopped = 0, recording = 4, preview = 25 }
struct MotionTelemetrySample: Sendable {
    let uptime: Double, rotationMagnitude: Double, gravityZ: Double
    let attitudeQuat: simd_quatf
}

#if os(iOS)
import CoreMotion
import os
import simd

// The sole CMMotionManager owner. Consumers read a small fused-value snapshot;
// neither AE nor sleep monitoring starts a second sensor stream.
final class MotionTelemetryService: @unchecked Sendable {
    static let shared = MotionTelemetryService()
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.halation65.camera.motion"; queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    private let stateQueue = DispatchQueue(label: "com.halation65.camera.motion.lifecycle")
    private struct SampleState { var epoch: UInt64 = 0; var sample: MotionTelemetrySample? }
    private let latest = OSAllocatedUnfairLock(initialState: SampleState())
    private var active = false, recording = false
    private var rate: MotionTelemetryRate = .stopped
    private var physicalOrientation = RecordingOrientation.portrait
    var onPhysicalOrientationChanged: ((RecordingOrientation) -> Void)?
    private(set) var currentPhysicalOrientation: RecordingOrientation = .portrait
    let available: Bool
    private init() {
        available = manager.isDeviceMotionAvailable && CMMotionManager.availableAttitudeReferenceFrames().contains(.xArbitraryZVertical)
    }
    func setActive(_ active: Bool) { stateQueue.async { self.active = active; self.update() } }
    func setRecording(_ recording: Bool) { stateQueue.async { self.recording = recording; self.update() } }
    func snapshot(at now: Double) -> MotionTelemetrySample? {
        latest.withLock { state in
            guard let value = state.sample, now >= value.uptime, now - value.uptime < 0.5 else { return nil }
            return value
        }
    }
    private func update() {
        let next: MotionTelemetryRate = active ? (recording ? .recording : .preview) : .stopped
        guard next != rate else { return }
        manager.stopDeviceMotionUpdates()
        let epoch = latest.withLock { $0.epoch &+= 1; $0.sample = nil; return $0.epoch }
        rate = next
        guard available, next != .stopped else { return }
        manager.deviceMotionUpdateInterval = 1 / next.rawValue
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let r = motion.rotationRate
            let speed = sqrt(r.x * r.x + r.y * r.y + r.z * r.z)
            let gravity = motion.gravity
            guard speed.isFinite, gravity.z.isFinite else { return }
            let resolved = Self.resolvePhysicalOrientation(gravity: gravity, last: self.physicalOrientation)
            if resolved != self.physicalOrientation {
                self.physicalOrientation = resolved
                self.currentPhysicalOrientation = resolved
                DispatchQueue.main.async { self.onPhysicalOrientationChanged?(resolved) }
            }
            let q = motion.attitude.quaternion
            let attitudeQuat = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
            let value = MotionTelemetrySample(
                uptime: motion.timestamp, rotationMagnitude: speed, gravityZ: gravity.z,
                attitudeQuat: attitudeQuat)
            self.latest.withLock { if $0.epoch == epoch { $0.sample = value } }
        }
    }

    private static func resolvePhysicalOrientation(gravity: CMAcceleration, last: RecordingOrientation) -> RecordingOrientation {
        let x = gravity.x, y = gravity.y, z = gravity.z
        if abs(z) >= 0.78 { return last }
        let ax = abs(x), ay = abs(y)
        if ax > ay * 0.58 && ax > ay {
            return x < 0 ? .landscapeLeft : .landscapeRight
        }
        if ay > ax * 0.58 && ay > ax {
            return y < 0 ? .portrait : .portraitUpsideDown
        }
        return last
    }
}
#endif
