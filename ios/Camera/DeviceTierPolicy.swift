import Foundation
#if os(iOS)
import AVFoundation
import CoreVideo
#endif

enum CaptureTier: String, CaseIterable, Codable, Identifiable {
    case s = "S AppleLog", a = "A HLG", b = "B Mock 8-bit"
    var id: String { rawValue }
    var idtMode: Int { switch self { case .s: 2; case .a: 0; case .b: 1 } }
    /// Metal S9 shader tier: Apple Log 0, HLG 1 (independent of LUT engine idtMode).
    var s9ActiveTier: UInt32 { switch self { case .s: 0; case .a, .b: 1 } }
#if os(iOS)
    var colorSpace: AVCaptureColorSpace {
        switch self { case .s: .appleLog; case .a: .HLG_BT2020; case .b: .sRGB }
    }
    var pixelFormat: OSType {
        self == .b ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                   : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    }
#endif
}

enum CaptureResolution: String, CaseIterable, Codable, Equatable {
    case uhd4k = "4K"
    case fhd1080p = "1080p"
    var width: Int32 { self == .uhd4k ? 3840 : 1920 }
    var height: Int32 { self == .uhd4k ? 2160 : 1080 }
}

#if os(iOS)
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

struct FormatCapability: Codable {
    let formatIndex: Int
    let nativeSubtype: String
    let width: Int32
    let height: Int32
    let fps: Int
    let colorSpace: String
    let outputPixelFormats: [OSType]
    let outputPixelFormatNames: [String]
    let standardStabilization: Bool
    let error: String?
    var videoFieldOfView: Float = 0
    var maxZoomFactor: Double = 1
    var isVideoBinned: Bool = false
}

struct LensCapability: Codable, Identifiable {
    let id: String
    let name: String
    let type: String
    let position: String
    let isVirtual: Bool
    let formats: [FormatCapability]
    let supportsCameraControl: Bool
    let error: String?
    var supportedRoutes: [CaptureSelection] {
        CaptureResolution.allCases.flatMap { resolution in
            [24, 30, 60].flatMap { fps in
                [CaptureTier.s, .a].compactMap {
                    DeviceTierPolicy.select(lens: self, fps: fps, requested: $0, resolution: resolution)
                }
            }
        }
    }
}

enum DeviceTierPolicy {
    static func select(lens: LensCapability, fps: Int, requested: CaptureTier? = nil,
                       forceTierBMock: Bool = false,
                       resolution: CaptureResolution = .uhd4k) -> CaptureSelection? {
        guard !lens.isVirtual, [24, 30, 60].contains(fps) else { return nil }
        let tiers: [CaptureTier] = forceTierBMock ? [.b] : requested.map { [$0] } ?? [.s, .a]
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

    static func selectPhotoFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        PhotoCaptureOutputController.selectBestPhotoFormat(for: device)
    }
}

struct PhotoFormatCapability: Equatable {
    let formatIndex: Int
    let previewWidth: Int32
    let previewHeight: Int32
    let maxPhotoWidth: Int32
    let maxPhotoHeight: Int32
    let isVideoBinned: Bool
    var supports24MP: Bool { maxPhotoWidth >= 5712 }
    var supports12MP: Bool { maxPhotoWidth >= 4032 }
}

enum PhotoFormatPolicy {
    static func capability(of format: AVCaptureDevice.Format, index: Int) -> PhotoFormatCapability {
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let photo = format.supportedMaxPhotoDimensions.max {
            Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
        }
        return PhotoFormatCapability(formatIndex: index, previewWidth: dims.width, previewHeight: dims.height,
            maxPhotoWidth: photo?.width ?? 0, maxPhotoHeight: photo?.height ?? 0, isVideoBinned: format.isVideoBinned)
    }

    static func select(for device: AVCaptureDevice) -> PhotoFormatCapability? {
        guard let format = DeviceTierPolicy.selectPhotoFormat(for: device),
              let index = device.formats.firstIndex(where: { $0 === format }) else { return nil }
        return capability(of: format, index: index)
    }
}
#endif