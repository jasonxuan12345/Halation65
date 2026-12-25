import CoreImage
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

enum S9StillExportFormat: String, Codable, Sendable {
    case heic
    case jpeg
}

struct S9StillCaptureMetadata: Equatable, Sendable {
    let iso: Double
    let exposureTimeSeconds: Double
    let fNumber: Double
    let focalLengthMm: Double
    let equivalent35mmFocalLength: Int?
    let lensMake: String
    let lensModel: String
    let cameraMake: String
    let cameraModel: String
    let aspectRatioLabel: String
    let lutName: String?
    let capturedAt: Date
    let orientation: RecordingOrientation
    let mirrored: Bool

    init(
        iso: Double,
        exposureTimeSeconds: Double,
        fNumber: Double,
        focalLengthMm: Double,
        equivalent35mmFocalLength: Int? = nil,
        lensMake: String = "Apple",
        lensModel: String = "iPhone Back Camera",
        cameraMake: String = "Apple",
        cameraModel: String = "iPhone",
        aspectRatioLabel: String = "3:2",
        lutName: String? = nil,
        capturedAt: Date = Date(),
        orientation: RecordingOrientation = .landscapeLeft,
        mirrored: Bool = false
    ) {
        self.iso = iso
        self.exposureTimeSeconds = exposureTimeSeconds
        self.fNumber = fNumber
        self.focalLengthMm = focalLengthMm
        self.equivalent35mmFocalLength = equivalent35mmFocalLength
        self.lensMake = lensMake
        self.lensModel = lensModel
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.aspectRatioLabel = aspectRatioLabel
        self.lutName = lutName
        self.capturedAt = capturedAt
        self.orientation = orientation
        self.mirrored = mirrored
    }
}

enum S9StillPhotoExporter {
    private static let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .workingColorSpace: CGColorSpace(name: CGColorSpace.itur_709)!,
    ])

    static func buildImageProperties(
        metadata: S9StillCaptureMetadata,
        quality: Double = 0.92,
        assetIdentifier: String? = nil
    ) -> [CFString: Any] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let dateString = formatter.string(from: metadata.capturedAt)

        var userComment = "Halation65 aspect=\(metadata.aspectRatioLabel)"
        if let lutName = metadata.lutName {
            userComment += " lut=\(lutName)"
        }

        let exif: [CFString: Any] = [
            kCGImagePropertyExifISOSpeedRatings: [metadata.iso],
            kCGImagePropertyExifExposureTime: metadata.exposureTimeSeconds,
            kCGImagePropertyExifFNumber: metadata.fNumber,
            kCGImagePropertyExifFocalLength: metadata.focalLengthMm,
            kCGImagePropertyExifFocalLenIn35mmFilm: metadata.equivalent35mmFocalLength as Any,
            kCGImagePropertyExifLensMake: metadata.lensMake,
            kCGImagePropertyExifLensModel: metadata.lensModel,
            kCGImagePropertyExifDateTimeOriginal: dateString,
            kCGImagePropertyExifUserComment: userComment
        ]

        let tiff: [CFString: Any] = [
            kCGImagePropertyTIFFMake: metadata.cameraMake,
            kCGImagePropertyTIFFModel: metadata.cameraModel,
            kCGImagePropertyTIFFSoftware: "Halation65",
            kCGImagePropertyTIFFDateTime: dateString
        ]

        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyTIFFDictionary: tiff,
            kCGImagePropertyExifDictionary: exif
        ]
        if let assetIdentifier {
            properties[kCGImagePropertyMakerAppleDictionary] = ["17": assetIdentifier]
        }
        return properties
    }

    static func encodeImageData(
        from finalTexture: MTLTexture,
        format: S9StillExportFormat = .heic,
        metadata: S9StillCaptureMetadata,
        quality: Double = 0.92,
        assetIdentifier: String? = nil
    ) throws -> (data: Data, resolvedFormat: S9StillExportFormat) {
        let image = try rotate(try makeCGImage(from: finalTexture), orientation: metadata.orientation, mirrored: metadata.mirrored)
        let types = CGImageDestinationCopyTypeIdentifiers() as! [String]
        var resolved = format
        var utType: UTType
        switch format {
        case .heic:
            if types.contains(UTType.heic.identifier) {
                utType = .heic
            } else {
                resolved = .jpeg
                utType = .jpeg
            }
        case .jpeg:
            utType = .jpeg
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, utType.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Halation65.S9StillPhoto", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建图片编码器"])
        }
        let properties = buildImageProperties(metadata: metadata, quality: quality, assetIdentifier: assetIdentifier)
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "Halation65.S9StillPhoto", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "图片编码失败"])
        }
        return (data as Data, resolved)
    }

    static func exportToFile(
        from finalTexture: MTLTexture,
        directory: URL,
        format: S9StillExportFormat = .heic,
        metadata: S9StillCaptureMetadata,
        quality: Double = 0.92,
        assetIdentifier: String? = nil
    ) throws -> URL {
        let encoded = try encodeImageData(
            from: finalTexture,
            format: format,
            metadata: metadata,
            quality: quality,
            assetIdentifier: assetIdentifier)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        let ext = encoded.resolvedFormat == .heic ? "heic" : "jpg"
        let unique = UUID().uuidString.prefix(8)
        let url = directory.appendingPathComponent("H65_\(formatter.string(from: metadata.capturedAt))_\(unique).\(ext)")
        try encoded.data.write(to: url, options: .atomic)
        return url
    }

    private static func makeCGImage(from texture: MTLTexture) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.itur_709)!
        switch texture.pixelFormat {
        case .bgra8Unorm:
            let row = texture.width * 4
            var bytes = [UInt8](repeating: 0, count: row * texture.height)
            texture.getBytes(
                &bytes,
                bytesPerRow: row,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                mipmapLevel: 0)
            let data = Data(bytes) as CFData
            guard let provider = CGDataProvider(data: data),
                  let image = CGImage(
                      width: texture.width,
                      height: texture.height,
                      bitsPerComponent: 8,
                      bitsPerPixel: 32,
                      bytesPerRow: row,
                      space: space,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                          .union(.byteOrder32Little),
                      provider: provider,
                      decode: nil,
                      shouldInterpolate: false,
                      intent: .defaultIntent) else {
                throw NSError(domain: "Halation65.S9StillPhoto", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "无法从纹理生成图像"])
            }
            return image
        case .rgba16Float:
            let staging = texture
            if texture.storageMode != .shared {
                throw NSError(domain: "Halation65.S9StillPhoto", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "rgba16Float 纹理需要 shared 存储"])
            }
            var halfs = [SIMD4<Float16>](repeating: .zero, count: texture.width * texture.height)
            let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0),
                                   size: MTLSize(width: texture.width, height: texture.height, depth: 1))
            staging.getBytes(
                &halfs,
                bytesPerRow: texture.width * MemoryLayout<SIMD4<Float16>>.stride,
                from: region,
                mipmapLevel: 0)
            var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
            for i in 0 ..< halfs.count {
                let rgb = SIMD3<Float>(Float(halfs[i].x), Float(halfs[i].y), Float(halfs[i].z))
                let clamped = SIMD3(
                    min(max(rgb.x, 0), 1),
                    min(max(rgb.y, 0), 1),
                    min(max(rgb.z, 0), 1))
                let bi = i * 4
                bytes[bi] = UInt8(clamped.x * 255)
                bytes[bi + 1] = UInt8(clamped.y * 255)
                bytes[bi + 2] = UInt8(clamped.z * 255)
                bytes[bi + 3] = 255
            }
            let row = texture.width * 4
            let data = Data(bytes) as CFData
            guard let provider = CGDataProvider(data: data),
                  let image = CGImage(
                      width: texture.width,
                      height: texture.height,
                      bitsPerComponent: 8,
                      bitsPerPixel: 32,
                      bytesPerRow: row,
                      space: space,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
                          .union(.byteOrder32Big),
                      provider: provider,
                      decode: nil,
                      shouldInterpolate: false,
                      intent: .defaultIntent) else {
                throw NSError(domain: "Halation65.S9StillPhoto", code: 5,
                              userInfo: [NSLocalizedDescriptionKey: "无法从 HDR 纹理生成图像"])
            }
            return image
        default:
            throw NSError(domain: "Halation65.S9StillPhoto", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "不支持的纹理像素格式"])
        }
    }

    private static func rotate(
        _ image: CGImage,
        orientation: RecordingOrientation,
        mirrored: Bool = false
    ) throws -> CGImage {
        if orientation == .landscapeLeft && !mirrored { return image }
        var output = CIImage(cgImage: image)
        switch orientation {
        case .landscapeLeft: break
        case .portrait: output = output.oriented(.right)
        case .portraitUpsideDown: output = output.oriented(.left)
        case .landscapeRight: output = output.oriented(.down)
        }
        if mirrored { output = output.oriented(.upMirrored) }
        let space = CGColorSpace(name: CGColorSpace.itur_709)!
        guard let out = ciContext.createCGImage(output, from: output.extent, format: .BGRA8, colorSpace: space) else {
            throw NSError(domain: "Halation65.S9StillPhoto", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: "照片旋转失败"])
        }
        return out
    }
}