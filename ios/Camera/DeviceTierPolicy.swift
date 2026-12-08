import AVFoundation
import CoreVideo

enum CaptureTier: String, CaseIterable, Codable, Identifiable {
    case s = "S AppleLog", a = "A HLG", b = "B Mock 8-bit"
    var id: String { rawValue }
    var colorSpace: AVCaptureColorSpace {
        switch self { case .s: .appleLog; case .a: .HLG_BT2020; case .b: .sRGB }
    }
    var pixelFormat: OSType {
        self == .b ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                   : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    }
    var idtMode: Int { switch self { case .s: 2; case .a: 0; case .b: 1 } }
}

enum CaptureResolution: String, CaseIterable, Codable, Equatable {
    case uhd4k = "4K"
    case fhd1080p = "1080p"
    var width: Int32 { self == .uhd4k ? 3840 : 1920 }
    var height: Int32 { self == .uhd4k ? 2160 : 1080 }
}

struct CaptureSelection: Codable, Equatable {
    let deviceID: String
    let formatIndex: Int
    let fps: Int
    let tier: CaptureTier
    let forceTierBMock: Bool
    let resolution: CaptureResolution
    var width: Int32 { resolution.width }
    var height: Int32 { resolution.height }
}

enum DeviceTierPolicy {
    static func select(lens: LensCapability, fps: Int, requested: CaptureTier? = nil,
                       forceTierBMock: Bool = false,
                       resolution: CaptureResolution = .uhd4k) -> CaptureSelection? {
        guard !lens.isVirtual, [24, 30, 60].contains(fps) else { return nil }
        let tiers: [CaptureTier] = forceTierBMock ? [.b] : requested.map { [$0] } ?? [.s, .a, .b]
        let requiresStabilization = lens.position == "back"
        for tier in tiers {
            let candidates = lens.formats.filter {
                $0.width == resolution.width && $0.height == resolution.height &&
                (!requiresStabilization || $0.standardStabilization) &&
                $0.fps == fps && $0.colorSpace == tier.rawValue && $0.error == nil &&
                $0.outputPixelFormats.contains(tier.pixelFormat)
            }
            if let row = candidates.min(by: { lhs, rhs in
                if !requiresStabilization, lhs.standardStabilization != rhs.standardStabilization {
                    return lhs.standardStabilization
                }
                if lhs.isVideoBinned != rhs.isVideoBinned { return !lhs.isVideoBinned }
                if lhs.videoFieldOfView != rhs.videoFieldOfView { return lhs.videoFieldOfView > rhs.videoFieldOfView }
                return lhs.formatIndex < rhs.formatIndex
            }) {
                return CaptureSelection(deviceID: lens.id, formatIndex: row.formatIndex,
                                        fps: fps, tier: tier, forceTierBMock: forceTierBMock,
                                        resolution: resolution)
            }
        }
        return nil
    }
}
