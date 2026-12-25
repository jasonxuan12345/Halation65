import CoreImage
import ImageIO
import Metal
import UniformTypeIdentifiers

enum StillPhotoEncoder {
    static let xpanAspect = 2.39
    static let xpan24MPAspect = 65.0 / 24.0
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    static func cropRectForXPAN(width: Int, height: Int) -> CGRect {
        if Double(width) >= Double(height) * xpanAspect {
            let cropW = min(width, Int((Double(height) * xpanAspect).rounded()))
            return CGRect(x: (width - cropW) / 2, y: 0, width: cropW, height: height)
        }
        let cropH = min(height, Int((Double(width) / xpanAspect).rounded()))
        return CGRect(x: 0, y: (height - cropH) / 2, width: width, height: cropH)
    }

    // Movie buffers remain in sensor orientation; the track rotates afterwards,
    // just as the still rotates before cropping. HEVC 4:2:0 needs even dimensions.
    static func livePhotoCrop(xpan: Bool, orientation: RecordingOrientation,
                              sourceWidth: Int = 1920, sourceHeight: Int = 1080) -> CGRect {
        guard xpan else { return CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight) }
        let portrait = orientation == .portrait || orientation == .portraitUpsideDown
        let rotated = cropRectForXPAN(width: portrait ? sourceHeight : sourceWidth,
                                      height: portrait ? sourceWidth : sourceHeight)
        let width = portrait ? rotated.height : rotated.width
        let height = portrait ? rotated.width : rotated.height
        let evenWidth = min(sourceWidth, Int((width / 2).rounded()) * 2)
        let evenHeight = min(sourceHeight, Int((height / 2).rounded()) * 2)
        return CGRect(x: (sourceWidth - evenWidth) / 2, y: (sourceHeight - evenHeight) / 2,
                      width: evenWidth, height: evenHeight)
    }

    static func cropSizeAlignedTo4(width: Int, height: Int, xpan: Bool) -> (width: Int, height: Int) {
        let rawOutW: Int
        let rawOutH: Int
        if xpan {
            if Double(width) / Double(height) >= xpan24MPAspect {
                rawOutH = height
                rawOutW = Int(Double(height) * 65.0 / 24.0)
            } else {
                rawOutW = width
                rawOutH = Int(Double(width) * 24.0 / 65.0)
            }
        } else {
            rawOutW = width
            rawOutH = height
        }
        return (rawOutW & ~3, rawOutH & ~3)
    }

    static func encodeAndSave(texture: MTLTexture, orientation: RecordingOrientation, xpan: Bool, directory: URL,
                              assetIdentifier: String? = nil, mirrored: Bool = false) throws -> URL {
        let image = try rotate(try makeCGImage(texture), orientation: orientation, mirrored: mirrored)
        let cropped: CGImage
        if xpan {
            let rect = cropRectForXPAN(width: image.width, height: image.height)
            guard let sliced = image.cropping(to: rect) else {
                throw NSError(domain: "Halation65.StillPhoto", code: 5,
                              userInfo: [NSLocalizedDescriptionKey: "XPAN 裁切失败"])
            }
            cropped = sliced
        } else {
            cropped = image
        }
        let types = CGImageDestinationCopyTypeIdentifiers() as! [String]
        let utType: UTType = types.contains(UTType.heic.identifier) ? .heic : .jpeg
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        let unique = UUID().uuidString.prefix(8)
        let url = directory.appendingPathComponent(
            "H65_\(formatter.string(from: Date()))_\(unique).\(utType == .heic ? "heic" : "jpg")")
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, utType.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Halation65.StillPhoto", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建图片编码器"])
        }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]
        if let assetIdentifier {
            properties[kCGImagePropertyMakerAppleDictionary] = ["17": assetIdentifier]
        }
        CGImageDestinationAddImage(destination, cropped, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "Halation65.StillPhoto", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: "图片编码失败"])
        }
        try (data as Data).write(to: url, options: .atomic)
        return url
    }

    static func saveHeicData(_ data: Data, directory: URL) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        let unique = UUID().uuidString.prefix(8)
        let url = directory.appendingPathComponent("H65_\(formatter.string(from: Date()))_\(unique).heic")
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func makeCGImage(_ texture: MTLTexture) throws -> CGImage {
        let row = texture.width * 4
        var bytes = [UInt8](repeating: 0, count: row * texture.height)
        texture.getBytes(&bytes, bytesPerRow: row,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        let data = Data(bytes) as CFData
        guard let provider = CGDataProvider(data: data),
              // Pass2 SDR signal uses the same 709 color space as the preview
              // layer and paired movie. An sRGB tag changes midtone rendering.
              let space = CGColorSpace(name: CGColorSpace.itur_709),
              let image = CGImage(
                  width: texture.width, height: texture.height,
                  bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: space,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                      .union(.byteOrder32Little),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw NSError(domain: "Halation65.StillPhoto", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "无法从纹理生成图像"])
        }
        return image
    }

    private static func rotate(_ image: CGImage, orientation: RecordingOrientation, mirrored: Bool = false) throws -> CGImage {
        if orientation == .landscapeLeft && !mirrored { return image }
        var output = CIImage(cgImage: image)
        switch orientation {
        case .landscapeLeft: break
        case .portrait: output = output.oriented(.right)
        case .portraitUpsideDown: output = output.oriented(.left)
        case .landscapeRight: output = output.oriented(.down)
        }
        if mirrored { output = output.oriented(.upMirrored) }
        guard let space = CGColorSpace(name: CGColorSpace.itur_709),
              let out = ciContext.createCGImage(output, from: output.extent, format: .BGRA8, colorSpace: space) else {
            throw NSError(domain: "Halation65.StillPhoto", code: 8,
                          userInfo: [NSLocalizedDescriptionKey: "照片旋转失败"])
        }
        return out
    }
}
