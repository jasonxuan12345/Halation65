import Foundation

enum LiveCapturePolicy {
    static func effectiveOrientation(_ orientation: RecordingOrientation, isFront: Bool) -> RecordingOrientation {
        guard isFront else { return orientation }
        switch orientation {
        case .landscapeLeft: return .landscapeRight
        case .landscapeRight: return .landscapeLeft
        case .portrait, .portraitUpsideDown: return orientation
        }
    }

    static func orientationRotation(_ orientation: RecordingOrientation, isFront: Bool = false, mirrored: Bool? = nil) -> UInt32 {
        let base: UInt32
        switch effectiveOrientation(orientation, isFront: isFront) {
        case .portrait: base = 1
        case .portraitUpsideDown: base = 3
        case .landscapeLeft: base = 0
        case .landscapeRight: base = 2
        }
        return (mirrored ?? isFront) ? base | 4 : base
    }

    static func focusPoint(_ point: FocusPoint, orientation: RecordingOrientation, xpan: Bool = false,
                           mirrored: Bool = false, naturalAspect: Double? = nil) -> FocusPoint {
        var p = FocusPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
        if xpan {
            let natural = naturalAspect ?? (orientation == .portrait || orientation == .portraitUpsideDown
                ? 9.0 / 16 : 16.0 / 9)
            p.y = 0.5 + (p.y - 0.5) * natural / 2.39
        }
        if mirrored { p.x = 1 - p.x }
        switch orientation {
        case .landscapeLeft: return p
        case .landscapeRight: return .init(x: 1 - p.x, y: 1 - p.y)
        case .portrait: return .init(x: p.y, y: 1 - p.x)
        case .portraitUpsideDown: return .init(x: 1 - p.y, y: p.x)
        }
    }

    static func usesNativeAutoExposure(_ settings: ExposureSettings,
                                       isStandardNaturalColor: Bool = false) -> Bool {
        isStandardNaturalColor && settings.autoShutter && settings.autoISO && !settings.locked
    }

    static func shouldLockExposureDuringRecording(_ settings: ExposureSettings) -> Bool {
        settings.locked || (!settings.autoShutter && !settings.autoISO)
    }

    /// Feed-forward estimate in display-referred LUT space, evaluated only
    /// when a grade is published. It reserves headroom rather than metering
    /// the already graded preview (which would create another feedback loop).
    static func lutHeadroomBiasEV(base: LUTEntry?, look: LUTEntry?, grade: GradeSettings,
                                  comparing: Bool, directory: URL) -> Double {
        guard !comparing else { return 0 }
        let grade = grade.sanitized
        func cube(_ entry: LUTEntry?, strength: Double) -> CubeLUTImporter.ParsedCube? {
            guard let entry, entry.id != LUTEntry.noneID, strength > 0 else { return nil }
            let data: Data?
            if let file = entry.fileName {
                guard file == URL(fileURLWithPath: file).lastPathComponent else { return nil }
                data = try? Data(contentsOf: directory.appendingPathComponent(file), options: .mappedIfSafe)
            } else {
                data = try? LiveBuiltinLUTs.cube(id: entry.id)
            }
            guard let data, data.count <= CubeLUTImporter.maximumBytes,
                  var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else { return nil }
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            return try? CubeLUTImporter.parseCube(text)
        }
        let baseCube = cube(base, strength: grade.baseStrength)
        // Technical bases take Log coordinates; only display-domain bases
        // can contribute to the gray probes used by this headroom estimate.
        let displayBaseCube = baseCube?.isTechnicalLogBase == true ? nil : baseCube
        let lookCube = cube(look, strength: grade.lookStrength)
        func gainEV(_ t: Double) -> Double {
            var color = SIMD3<Double>(repeating: t)
            if let displayBaseCube { color += (displayBaseCube.sample(color) - color) * grade.baseStrength }
            if let lookCube { color += (lookCube.sample(color) - color) * grade.lookStrength }
            let y = 0.2126 * color.x + 0.7152 * color.y + 0.0722 * color.z
            return log2(max(1e-6, y) / t)
        }
        let lift = max(gainEV(0.50), gainEV(0.75))
        return min(0.15, max(-0.45, -lift - 0.25 * grade.halation))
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

    static func isStandardNaturalColor(grade: GradeSettings) -> Bool {
        grade.baseID == LUTEntry.noneID && grade.lookID == LUTEntry.noneID
    }

    static func photoUsesS9Pipeline(captureMode: CaptureMode, grade: GradeSettings) -> Bool {
        captureMode == .photo && !isStandardNaturalColor(grade: grade)
    }

    static func userOutputResolution(preferences: CameraPreferences) -> CaptureResolution {
        preferences.resolution == "1080p" ? .fhd1080p : .uhd4k
    }

    static func requestedCaptureTier(preferences: CameraPreferences) -> CaptureTier {
        preferences.captureColor == .appleLog ? .s : .a
    }

    /// S9 LUT photo is fixed 4K30; standard-natural photo and video honor user fps/resolution.
    static func streamTarget(captureMode: CaptureMode, grade: GradeSettings,
                             preferences: CameraPreferences) -> (fps: Int, resolution: CaptureResolution) {
        if photoUsesS9Pipeline(captureMode: captureMode, grade: grade) {
            return (30, .uhd4k)
        }
        return (preferences.frameRate, userOutputResolution(preferences: preferences))
    }

    /// Route fallbacks never cross 1080p/4K; S9 photo only tries 4K@30.
    static func captureRouteAttempts(captureMode: CaptureMode, grade: GradeSettings,
                                     preferences: CameraPreferences, requestedTier: CaptureTier,
                                     front: Bool) -> [(fps: Int, resolution: CaptureResolution, tier: CaptureTier?)] {
        let target = streamTarget(captureMode: captureMode, grade: grade, preferences: preferences)
        if photoUsesS9Pipeline(captureMode: captureMode, grade: grade) {
            var rows: [(Int, CaptureResolution, CaptureTier?)] = [(30, .uhd4k, requestedTier)]
            if requestedTier == .s { rows.append((30, .uhd4k, .a)) }
            if front {
                rows.append((30, .fhd1080p, requestedTier))
                if requestedTier == .s { rows.append((30, .fhd1080p, .a)) }
            }
            return rows
        }
        let res = target.resolution
        var fpsOrder = [target.fps]
        if target.fps != 30 { fpsOrder.append(30) }
        if target.fps != 24 { fpsOrder.append(24) }
        if front, !fpsOrder.contains(30) { fpsOrder.append(30) }
        var seen = Set<String>()
        var rows: [(Int, CaptureResolution, CaptureTier?)] = []
        let tierAttempts: [CaptureTier?] = requestedTier == .s ? [requestedTier, .a] : [requestedTier]
        for fps in fpsOrder {
            for requested in tierAttempts {
                let key = "\(fps)-\(res.rawValue)-\(requested?.rawValue ?? "primary")"
                guard seen.insert(key).inserted else { continue }
                rows.append((fps, res, requested))
            }
        }
        return rows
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
