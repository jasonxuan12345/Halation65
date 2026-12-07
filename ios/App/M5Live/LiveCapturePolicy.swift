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

/// Bundled 33^3 Rec.709 .cube LUTs located in `ios/UI/Resources/LUTs/`.
enum LiveBuiltinLUTs {
    static func cube(id: String) throws -> Data {
        guard let url = Bundle.main.url(forResource: id, withExtension: "cube") else {
            throw UIDataError.invalid("内置 LUT 资源缺失：\(id).cube")
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
}
