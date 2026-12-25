import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct DecodedInputPhotoPackage {
    let orientedPrimaryCGImage: CGImage
    let orientedGainMapCGImage: CGImage?
    let inGainMinLog2: Float
    let inGainMaxLog2: Float
    let inGamma: Float
    let sanitizedMetadata: [String: Any]
}

enum IsoHdrHeicEncoder {

    private static let gainMapOrientCIContext = CIContext(options: [.workingColorSpace: NSNull()])
    private static let filmHdrEncodeCIContext: CIContext = {
        let p3Space = CGColorSpace(name: CGColorSpace.displayP3)!
        return CIContext(options: [.workingColorSpace: p3Space, .cacheIntermediates: false])
    }()

    static func decodeCapturedPackage(from rawHeicData: Data) throws -> DecodedInputPhotoPackage {
        guard let source = CGImageSourceCreateWithData(rawHeicData as CFData, nil) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -201, userInfo: nil)
        }

        var rawProps = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let pixelW = (rawProps[kCGImagePropertyPixelWidth as String] as? Int) ?? 5712
        let pixelH = (rawProps[kCGImagePropertyPixelHeight as String] as? Int) ?? 4284

        let fullDecodeOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(pixelW, pixelH),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let primaryCG = CGImageSourceCreateThumbnailAtIndex(source, 0, fullDecodeOpts as CFDictionary) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -202, userInfo: nil)
        }

        let rawOrientation = (rawProps[kCGImagePropertyOrientation as String] as? UInt32) ?? 1
        rawProps[kCGImagePropertyOrientation as String] = 1
        if var tiff = rawProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            rawProps[kCGImagePropertyTIFFDictionary as String] = tiff
        }

        var auxDict: [String: Any]?
        if #available(iOS 18.0, *) {
            auxDict = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap) as? [String: Any]
        }
        if auxDict == nil {
            auxDict = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) as? [String: Any]
        }

        var gainCG: CGImage?
        var gMin: Float = 0.0
        var gMax: Float = 0.0
        var gGamma: Float = 1.0

        if let aux = auxDict,
           let auxData = aux[kCGImageAuxiliaryDataInfoData as String] as? Data,
           let desc = aux[kCGImageAuxiliaryDataInfoDataDescription as String] as? [String: Any],
           let gw = desc[kCGImagePropertyWidth as String] as? Int,
           let gh = desc[kCGImagePropertyHeight as String] as? Int,
           let bpr = desc[kCGImagePropertyBytesPerRow as String] as? Int {

            let graySpace = CGColorSpaceCreateDeviceGray()
            if let provider = CGDataProvider(data: auxData as CFData),
               let rawGainCG = CGImage(
                   width: gw, height: gh,
                   bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: bpr,
                   space: graySpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
               ) {
                let orientedCI = CIImage(cgImage: rawGainCG).oriented(forExifOrientation: Int32(rawOrientation))
                gainCG = gainMapOrientCIContext.createCGImage(
                    orientedCI, from: orientedCI.extent, format: .L8, colorSpace: graySpace)
            }

            if let metaRef = aux[kCGImageAuxiliaryDataInfoMetadata as String] {
                let meta = metaRef as! CGImageMetadata
                func readTagFloat(_ name: String) -> Float? {
                    guard let tag = CGImageMetadataCopyTagWithPath(meta, nil, "hdrgm:\(name)" as CFString),
                          let val = CGImageMetadataTagCopyValue(tag) else { return nil }
                    return Float("\(val)")
                }
                if let maxVal = readTagFloat("GainMapMax") ?? readTagFloat("HDRCapacityMax") {
                    gMin = readTagFloat("GainMapMin") ?? 0.0
                    gMax = maxVal
                    gGamma = readTagFloat("Gamma") ?? 1.0
                } else {
                    gGamma = -1.0
                }
            } else {
                gGamma = -1.0
            }

            if gGamma < 0.0 {
                let maker = rawProps[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]
                let appleGain = (maker?["33"] as? NSNumber)?.floatValue ?? 1.8
                let headroom = max(1.0, appleGain >= 1.0 ? appleGain : (1.0 + appleGain))
                gMax = log2f(headroom)
            }
        }

        return DecodedInputPhotoPackage(
            orientedPrimaryCGImage: primaryCG,
            orientedGainMapCGImage: gainCG,
            inGainMinLog2: gMin,
            inGainMaxLog2: gMax,
            inGamma: gGamma,
            sanitizedMetadata: rawProps
        )
    }

    static func encodeFilmHdrHeic(
        gradedBaseBuffer: CVPixelBuffer,
        filmGainMapBuffer: CVPixelBuffer?,
        filmMaxHeadroomLog2: Float,
        sourceMetadata: [String: Any],
        compressionQuality: Double = 0.92,
        livePhotoAssetID: String? = nil
    ) throws -> Data {
        guard let p3Space = CGColorSpace(name: CGColorSpace.displayP3) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -203, userInfo: nil)
        }

        let baseCI = CIImage(cvPixelBuffer: gradedBaseBuffer, options: [.colorSpace: p3Space])
        guard let baseCG = filmHdrEncodeCIContext.createCGImage(
            baseCI, from: baseCI.extent, format: .RGBA8, colorSpace: p3Space) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -204, userInfo: nil)
        }

        var mergedProps = sourceMetadata
        mergedProps[kCGImageDestinationLossyCompressionQuality as String] = compressionQuality
        mergedProps[kCGImagePropertyPixelWidth as String] = CVPixelBufferGetWidth(gradedBaseBuffer)
        mergedProps[kCGImagePropertyPixelHeight as String] = CVPixelBufferGetHeight(gradedBaseBuffer)

        var makerApple = (mergedProps[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]) ?? [:]
        if filmGainMapBuffer != nil && filmMaxHeadroomLog2 > 0.01 {
            makerApple["33"] = powf(2.0, filmMaxHeadroomLog2)
            makerApple["48"] = Float(0.0)
        } else {
            makerApple.removeValue(forKey: "33")
            makerApple.removeValue(forKey: "48")
        }
        if let assetID = livePhotoAssetID {
            makerApple["17"] = assetID
        }
        mergedProps[kCGImagePropertyMakerAppleDictionary as String] = makerApple

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.heic.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -205, userInfo: nil)
        }

        CGImageDestinationAddImage(dest, baseCG, mergedProps as CFDictionary)

        if let gainBuf = filmGainMapBuffer, filmMaxHeadroomLog2 > 0.01 {
            CVPixelBufferLockBaseAddress(gainBuf, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(gainBuf, .readOnly) }

            let gw = CVPixelBufferGetWidth(gainBuf)
            let gh = CVPixelBufferGetHeight(gainBuf)
            let bpr = CVPixelBufferGetBytesPerRow(gainBuf)
            if let baseAddr = CVPixelBufferGetBaseAddress(gainBuf) {
                let gainData = Data(bytes: baseAddr, count: bpr * gh)
                let auxMeta = buildHdrgmMetadata(maxHeadroomLog2: filmMaxHeadroomLog2)
                let auxInfo: [CFString: Any] = [
                    kCGImageAuxiliaryDataInfoData: gainData as CFData,
                    kCGImageAuxiliaryDataInfoDataDescription: [
                        kCGImagePropertyWidth: gw,
                        kCGImagePropertyHeight: gh,
                        kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8,
                        kCGImagePropertyBytesPerRow: bpr,
                        kCGImagePropertyColorModel: kCGImagePropertyColorModelGray
                    ] as CFDictionary,
                    kCGImageAuxiliaryDataInfoMetadata: auxMeta
                ]
                CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeHDRGainMap, auxInfo as CFDictionary)
            }
        }

        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -206, userInfo: nil)
        }
        return outData as Data
    }

    private static func buildHdrgmMetadata(maxHeadroomLog2: Float) -> CGImageMetadata {
        let meta = CGImageMetadataCreateMutable()
        let ns = "http://ns.adobe.com/hdr-gain-map/1.0/" as CFString
        CGImageMetadataRegisterNamespaceForPrefix(meta, ns, "hdrgm" as CFString, nil)

        func setTag(_ key: String, _ value: String) {
            if let tag = CGImageMetadataTagCreate(ns, "hdrgm" as CFString, key as CFString, .string, value as CFString) {
                CGImageMetadataSetTagWithPath(meta, nil, "hdrgm:\(key)" as CFString, tag)
            }
        }
        let maxStr = String(format: "%.5f", maxHeadroomLog2)
        setTag("Version", "1.0")
        setTag("GainMapMin", "0.00000")
        setTag("GainMapMax", maxStr)
        setTag("Gamma", "1.00000")
        setTag("OffsetSDR", "0.015625")
        setTag("OffsetHDR", "0.015625")
        setTag("HDRCapacityMin", "0.00000")
        setTag("HDRCapacityMax", maxStr)
        setTag("BaseRenditionIsHDR", "False")
        return meta
    }
}
