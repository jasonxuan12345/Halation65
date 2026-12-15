import Foundation

enum StreamPowerState: String, Codable {
    case activeIdle, lightSleep30Hz, deepSleepStopped, recordingDualOut, previewSuspended
}

enum StreamPowerPolicy {
    static func desiredState(current: StreamPowerState, fps: Int, idleSeconds: Double,
                             stationarySeconds: Double?, faceDown: Bool, touchActive: Bool = false) -> StreamPowerState {
        if current == .recordingDualOut || current == .deepSleepStopped { return current }
        if faceDown { return .deepSleepStopped }
        if touchActive { return .activeIdle }
        if idleSeconds >= 45 { return .deepSleepStopped }
        if fps == 60, idleSeconds >= 8, let stationarySeconds, stationarySeconds >= 8 {
            return .lightSleep30Hz
        }
        return .activeIdle
    }
}

// Owned by the serial capture delegate queue. No sensor reconfiguration or lock.
struct CaptureFrameAdmission {
    struct Audit: Codable {
        var received = 0
        var forwarded = 0
        var lightDropped = 0
        var stoppedDropped = 0
    }
    var state: StreamPowerState = .activeIdle
    var fps = 30
    private var sequence: UInt64 = 0
    private(set) var audit = Audit()

    mutating func admit() -> Bool {
        sequence &+= 1
        audit.received += 1
        if state == .deepSleepStopped || state == .previewSuspended { audit.stoppedDropped += 1; return false }
        if state == .lightSleep30Hz && fps == 60 && sequence % 2 == 1 {
            audit.lightDropped += 1; return false
        }
        audit.forwarded += 1
        return true
    }
}

enum CameraControlLimits {
    static func clamp(_ value: Float, lower: Float, upper: Float) -> Float {
        let maximum = upper.isFinite ? max(lower, upper) : lower
        return value.isFinite ? min(maximum, max(lower, value)) : lower
    }
}

// A frame counts only when THAT frame both completed successfully and was
// actually presented. Epochs reject callbacks belonging to a previous wake.
struct WakePresentationGate {
    struct Token: Hashable { let epoch: UInt64; let frame: UInt64 }
    struct Snapshot: Codable {
        let epoch: UInt64
        let validPresentedFrames: Int
        let ready: Bool
    }
    private var epoch: UInt64 = 0
    private var sequence: UInt64 = 0
    private var armed = false
    private var flags: [UInt64: UInt8] = [:]
    private var validFrames = 0
    var snapshot: Snapshot { Snapshot(epoch: epoch, validPresentedFrames: validFrames, ready: validFrames >= 2) }

    mutating func begin() -> UInt64 {
        epoch &+= 1; sequence = 0; armed = true; flags.removeAll(); validFrames = 0
        return epoch
    }
    mutating func cancel() { _ = begin(); armed = false }
    mutating func token() -> Token? {
        guard armed else { return nil }
        sequence &+= 1
        return Token(epoch: epoch, frame: sequence)
    }
    mutating func completed(_ token: Token?, success: Bool) { mark(token, flag: success ? 1 : 4) }
    mutating func presented(_ token: Token?, visible: Bool) { mark(token, flag: visible ? 2 : 4) }
    private mutating func mark(_ token: Token?, flag: UInt8) {
        guard armed, let token, token.epoch == epoch else { return }
        let previous = flags[token.frame, default: 0]
        let next = previous | flag
        flags[token.frame] = next
        if previous != 3 && next == 3 {
            validFrames += 1
            if validFrames == 2 { armed = false; flags.removeAll() }
        }
    }
}
