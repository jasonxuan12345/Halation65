import Foundation

enum LiveCapturePolicy {
    static func orientationRotation(_ orientation: RecordingOrientation) -> UInt32 {
        switch orientation {
        case .portrait: return 1
        case .portraitUpsideDown: return 3
        case .landscapeLeft: return 0
        case .landscapeRight: return 2
        }
    }

    static func focusPoint(_ point: FocusPoint, orientation: RecordingOrientation, xpan: Bool = false) -> FocusPoint {
        var p = FocusPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
        if xpan {
            let natural = orientation == .portrait || orientation == .portraitUpsideDown ? 9.0 / 16 : 16.0 / 9
            p.y = 0.5 + (p.y - 0.5) * natural / 2.39
        }
        switch orientation {
        case .landscapeLeft: return p
        case .landscapeRight: return .init(x: 1 - p.x, y: 1 - p.y)
        case .portrait: return .init(x: p.y, y: 1 - p.x)
        case .portraitUpsideDown: return .init(x: 1 - p.y, y: p.x)
        }
    }

    static func usesNativeAutoExposure(_ settings: ExposureSettings) -> Bool {
        !settings.locked && settings.autoShutter && settings.autoISO
    }

    static func shouldLockExposureDuringRecording(_ settings: ExposureSettings) -> Bool {
        !usesNativeAutoExposure(settings)
    }

    static func exposure(_ settings: ExposureSettings, hardware: AEHardwareLimits,
                         current: AEExposure) -> (limits: AEHardwareLimits, initial: AEExposure) {
        let iso = min(hardware.maxISO, max(hardware.minISO,
            settings.locked || settings.autoISO ? current.iso : settings.iso))
        let seconds = min(hardware.maxSeconds, max(hardware.minSeconds,
            settings.locked || settings.autoShutter ? current.seconds : 1 / Double(settings.shutter)))
        return (AEHardwareLimits(
            minISO: settings.autoISO && !settings.locked ? hardware.minISO : iso,
            maxISO: settings.autoISO && !settings.locked ? hardware.maxISO : iso,
            minSeconds: settings.autoShutter && !settings.locked ? hardware.minSeconds : seconds,
            maxSeconds: settings.autoShutter && !settings.locked ? hardware.maxSeconds : seconds),
                AEExposure(seconds: seconds, iso: iso))
    }
}

/// Original lightweight Rec.709 presets for the first live build. These are not
/// film-stock emulations; external .cube assets retain their original name hints.
enum LiveBuiltinLUTs {
    static func cube(id: String) -> Data {
        var lines = ["TITLE \"Halation65 \(id) Rec709\"", "LUT_3D_SIZE 17", "DOMAIN_MIN 0 0 0", "DOMAIN_MAX 1 1 1"]
        lines.reserveCapacity(4917)
        for b in 0..<17 {
            for g in 0..<17 {
                for r in 0..<17 {
                    let x = SIMD3<Double>(Double(r) / 16, Double(g) / 16, Double(b) / 16)
                    let y = transform(x, id: id)
                    lines.append(String(format: "%.6f %.6f %.6f", locale: Locale(identifier: "en_US_POSIX"),
                                        y.x, y.y, y.z))
                }
            }
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    static func transform(_ x: SIMD3<Double>, id: String) -> SIMD3<Double> {
        let luma = x.x * 0.2126 + x.y * 0.7152 + x.z * 0.0722
        var y = x
        switch id {
        case "soft-neutral": y = x * 0.97 + SIMD3(repeating: 0.015)
        case "kodak-2383": y = (x - SIMD3(repeating: 0.5)) * 1.04 + SIMD3(repeating: 0.5)
        case "mono-base": y = SIMD3(repeating: luma)
        case "amber-fade": y = x * SIMD3(1.035, 1.0, 0.95) + SIMD3(0.012, 0.008, 0.004)
        case "clean-crisp": y = (x - SIMD3(repeating: 0.5)) * 1.06 + SIMD3(repeating: 0.5)
        case "cool-sage": y = x * SIMD3(0.96, 1.018, 1.015) + SIMD3(repeating: 0.008)
        case "fine-grain": y = x * 0.96 + SIMD3(repeating: 0.02)
        default: break
        }
        return SIMD3(min(1, max(0, y.x)), min(1, max(0, y.y)), min(1, max(0, y.z)))
    }
}
