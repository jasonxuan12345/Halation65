import Foundation

struct CameraWhiteBalanceSanitizer {
    struct Gains: Equatable, Sendable {
        let red: Float, green: Float, blue: Float
        var isFinite: Bool { red.isFinite && green.isFinite && blue.isFinite }
        func clamped(to maximum: Float) -> Gains {
            Gains(red: min(maximum, max(1, red)), green: min(maximum, max(1, green)), blue: min(maximum, max(1, blue)))
        }
    }
    private(set) var lastValidGains: Gains?

    // A broken calibration is reported as unavailable, never replaced by unity
    // gains. Callers can fail/skip the operation without writing invalid hardware.
    mutating func sanitize(_ gains: Gains, maximum: Float, calibration5500K: () -> Gains) -> Gains? {
        guard maximum.isFinite, maximum >= 1 else { return nil }
        let candidate: Gains
        if gains.isFinite { candidate = gains }
        else if let lastValidGains { candidate = lastValidGains }
        else { candidate = calibration5500K() }
        guard candidate.isFinite else { return nil }
        let valid = candidate.clamped(to: maximum)
        lastValidGains = valid
        return valid
    }
}

#if os(iOS)
import AVFoundation

extension CameraWhiteBalanceSanitizer.Gains {
    init(_ gains: AVCaptureDevice.WhiteBalanceGains) {
        self.init(red: gains.redGain, green: gains.greenGain, blue: gains.blueGain)
    }
    var deviceGains: AVCaptureDevice.WhiteBalanceGains {
        AVCaptureDevice.WhiteBalanceGains(redGain: red, greenGain: green, blueGain: blue)
    }
}
extension CameraWhiteBalanceSanitizer {
    // sessionQueue only. The cache is scoped to the current physical camera.
    mutating func sanitize(_ gains: AVCaptureDevice.WhiteBalanceGains, device: AVCaptureDevice) -> AVCaptureDevice.WhiteBalanceGains? {
        sanitize(Gains(gains), maximum: device.maxWhiteBalanceGain) {
            Gains(device.deviceWhiteBalanceGains(for: .init(temperature: 5500, tint: 0)))
        }?.deviceGains
    }
}
#endif
