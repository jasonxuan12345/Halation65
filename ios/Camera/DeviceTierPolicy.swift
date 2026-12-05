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

struct CaptureSelection: Codable, Equatable {
    let deviceID: String
    let formatIndex: Int
    let fps: Int
    let tier: CaptureTier
    let forceTierBMock: Bool
}

enum DeviceTierPolicy {
    static func select(lens: LensCapability, fps: Int, requested: CaptureTier? = nil,
                       forceTierBMock: Bool = false) -> CaptureSelection? {
        guard !lens.isVirtual, [24, 30, 60].contains(fps) else { return nil }
        let tiers: [CaptureTier] = forceTierBMock ? [.b] : requested.map { [$0] } ?? [.s, .a, .b]
        for tier in tiers {
            if let row = lens.formats.first(where: {
                $0.width == 3840 && $0.height == 2160 && $0.standardStabilization &&
                $0.fps == fps && $0.colorSpace == tier.rawValue && $0.error == nil &&
                $0.outputPixelFormats.contains(tier.pixelFormat)
            }) {
                return CaptureSelection(deviceID: lens.id, formatIndex: row.formatIndex,
                                        fps: fps, tier: tier, forceTierBMock: forceTierBMock)
            }
        }
        return nil
    }
}
