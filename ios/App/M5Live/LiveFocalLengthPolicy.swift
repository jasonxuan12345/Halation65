import AVFoundation

/// All options use a physical device's selected format, never a virtual camera's
/// aggregate zoom scale. The UI only sees Foundation value types.
enum LiveFocalLengthPolicy {
    static func equivalentFocalLengthMM(fieldOfView: Float) -> Int? {
        guard fieldOfView.isFinite, fieldOfView > 0, fieldOfView < 180 else { return nil }
        let mm = (18.0 / tan(Double(fieldOfView) * .pi / 360.0)).rounded()
        guard mm.isFinite, mm >= 1, mm < Double(Int.max) else { return nil }
        return Int(mm)
    }

    static func kind(for deviceType: String, position: String = "back") -> LensKind? {
        if position == "front", deviceType == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue {
            return .front
        }
        switch deviceType {
        case AVCaptureDevice.DeviceType.builtInUltraWideCamera.rawValue: return .ultraWide
        case AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue: return .wide
        case AVCaptureDevice.DeviceType.builtInTelephotoCamera.rawValue: return .telephoto
        default: return nil
        }
    }

    static func route(kind: LensKind, lenses: [LensCapability], fps: Int,
                      tier: CaptureTier?, resolution: CaptureResolution) -> CaptureSelection? {
        if kind == .front {
            return lenses.lazy.filter {
                $0.position == "front" && !$0.isVirtual &&
                $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue
            }
            .compactMap { DeviceTierPolicy.select(lens: $0, fps: fps, requested: tier, resolution: resolution) }
            .first
        }
        return lenses.lazy.filter {
            $0.position == "back" && !$0.isVirtual && Self.kind(for: $0.type, position: $0.position) == kind
        }
        .compactMap { DeviceTierPolicy.select(lens: $0, fps: fps, requested: tier, resolution: resolution) }
        .first
    }

    static func options(lenses: [LensCapability], fps: Int, tier: CaptureTier,
                        resolution: CaptureResolution, position: String = "back") -> [FocalLengthOption] {
        if position == "front" {
            for lens in lenses where lens.position == "front" && !lens.isVirtual &&
                lens.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue {
                guard let route = DeviceTierPolicy.select(lens: lens, fps: fps, requested: tier, resolution: resolution),
                      let format = Self.format(for: route, in: lens),
                      format.maxZoomFactor.isFinite, format.maxZoomFactor >= 1,
                      let mm = equivalentFocalLengthMM(fieldOfView: format.videoFieldOfView) else { continue }
                return [FocalLengthOption(id: lens.id, focalLengthMM: mm, kind: .front, zoomFactor: 1)]
            }
            return []
        }
        var physical: [FocalLengthOption] = []
        var wideFormat: FormatCapability?
        var wideBase: FocalLengthOption?
        for lens in lenses where lens.position == "back" && !lens.isVirtual {
            guard let kind = Self.kind(for: lens.type, position: lens.position),
                  let route = DeviceTierPolicy.select(lens: lens, fps: fps, requested: tier, resolution: resolution),
                  let format = Self.format(for: route, in: lens),
                  format.maxZoomFactor.isFinite, format.maxZoomFactor >= 1,
                  let mm = equivalentFocalLengthMM(fieldOfView: format.videoFieldOfView) else { continue }
            let option = FocalLengthOption(id: lens.id + ":native", focalLengthMM: mm, kind: kind, zoomFactor: 1)
            physical.append(option)
            if kind == .wide { wideFormat = format; wideBase = option }
        }
        var result = physical
        if let wide = wideBase, let format = wideFormat {
            for target in [28, 35, 48] {
                let zoom = Double(target) / Double(wide.focalLengthMM)
                guard zoom > 1, zoom <= format.maxZoomFactor,
                      !physical.contains(where: { abs($0.focalLengthMM - target) <= 3 }) else { continue }
                result.append(FocalLengthOption(id: wide.id + ":\(target)", focalLengthMM: target,
                                              kind: .wide, zoomFactor: zoom))
            }
        }
        return result.sorted { $0.focalLengthMM < $1.focalLengthMM }
    }

    private static func format(for route: CaptureSelection, in lens: LensCapability) -> FormatCapability? {
        lens.formats.first {
            $0.formatIndex == route.formatIndex && $0.fps == route.fps && $0.colorSpace == route.tier.rawValue &&
            $0.width == route.width && $0.height == route.height && $0.error == nil
        }
    }
}