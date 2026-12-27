import XCTest
import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO
import Metal
import UniformTypeIdentifiers
@testable import Halation65M0

final class StillPhotoHdrPipelineTests: XCTestCase {
    func testMiddleGrayZeroShiftAcrossP3ToAppleLogBridge() throws {
        let device = try metalDevice()
        let pipeline = try StillPhotoMetalPipeline(device: device)
        let ring = try neutralAppleLogRing(device: device)
        let image = try solidDisplayP3(width: 64, height: 64, code: 0.4618)
        let rendered = try pipeline.render(
            primaryCGImage: image, inputGainMap: nil,
            inGainMinLog2: 0, inGainMaxLog2: 0, inGamma: 1,
            lutRing: ring, xpan: false, hdrEnabled: true,
            opticalParams: neutralOptical())
        let center = centerBGRA(rendered.sdr)
        let yOut = meanLinearLuma(rendered.sdr, inset: 8)
        XCTAssertLessThan(abs(center.r - 0.4618), 0.004)
        XCTAssertLessThan(abs(center.g - 0.4618), 0.004)
        XCTAssertLessThan(abs(center.b - 0.4618), 0.004)
        XCTAssertLessThan(abs(log2(yOut / 0.18)), 0.01)
        XCTAssertEqual(maxGainCode(rendered.gainMap), 0)
    }

    func testHighlightRecoveryAndFilmGainMapRoundTrip() throws {
        let device = try metalDevice()
        let pipeline = try StillPhotoMetalPipeline(device: device)
        let ring = try neutralAppleLogRing(device: device)
        let primary = try solidDisplayP3(width: 64, height: 64, code: 0.98)
        let gain = try solidGainMap(width: 64, height: 64, code: 255)
        let rendered = try pipeline.render(
            primaryCGImage: primary, inputGainMap: gain,
            inGainMinLog2: 0.0, inGainMaxLog2: 2.2, inGamma: 1.0,
            lutRing: ring, xpan: false, hdrEnabled: true,
            opticalParams: neutralOptical())
        let stats = sdrField(rendered.sdr)
        XCTAssertFalse(stats.meanLinear.isNaN)
        XCTAssertGreaterThan(stats.meanLinear, 0.05)
        XCTAssertLessThan(stats.meanLinear, 1.0)
        XCTAssertGreaterThan(stats.minCode, 0)
        XCTAssertLessThan(stats.maxCode, 255)
        XCTAssertLessThanOrEqual(stats.maxCode - stats.minCode, 3)
        let peak = maxGainCode(rendered.gainMap)
        XCTAssertGreaterThanOrEqual(peak, 210)
        XCTAssertLessThanOrEqual(peak, 255)
        let heic = try IsoHdrHeicEncoder.encodeFilmHdrHeic(
            gradedBaseBuffer: rendered.sdr,
            filmGainMapBuffer: rendered.gainMap,
            filmMaxHeadroomLog2: log2f(2.45),
            sourceMetadata: [:])
        XCTAssertFalse(heic.isEmpty)
        let decoded = try IsoHdrHeicEncoder.decodeCapturedPackage(from: heic)
        XCTAssertLessThan(abs(decoded.inGainMaxLog2 - log2f(2.45)), Float(1e-3))
    }

    func testExifOrientationAndMetadataPreservation() throws {
        let cases: [(orientation: Int, primary: (Int, Int), gain: (Int, Int))] = [
            (6, (48, 64), (24, 32)),
            (3, (64, 48), (32, 24))
        ]
        for spec in cases {
            let heic = try syntheticOrientedHeic(orientation: spec.orientation)
            let decoded = try IsoHdrHeicEncoder.decodeCapturedPackage(from: heic)
            XCTAssertEqual(decoded.orientedPrimaryCGImage.width, spec.primary.0)
            XCTAssertEqual(decoded.orientedPrimaryCGImage.height, spec.primary.1)
            let gain = try XCTUnwrap(decoded.orientedGainMapCGImage)
            let gainImage = CIImage(cgImage: gain)
            XCTAssertEqual(gain.width, spec.gain.0)
            XCTAssertEqual(gain.height, spec.gain.1)
            XCTAssertEqual(Int(gainImage.extent.width), spec.gain.0)
            XCTAssertEqual(Int(gainImage.extent.height), spec.gain.1)
            XCTAssertEqual(decoded.sanitizedMetadata[kCGImagePropertyOrientation as String] as? Int, 1)
            let exif = try XCTUnwrap(decoded.sanitizedMetadata[kCGImagePropertyExifDictionary as String] as? [String: Any])
            XCTAssertEqual(try XCTUnwrap((exif[kCGImagePropertyExifFocalLength as String] as? NSNumber)?.doubleValue), 24.0, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap((exif[kCGImagePropertyExifFNumber as String] as? NSNumber)?.doubleValue), 1.78, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap((exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue), 0.01, accuracy: 0.0001)
            let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue }
            XCTAssertEqual(iso, [100])
        }
    }

    func testStillPhotoBlackMistAndGND2EVStayFiniteAndDarkenSky() throws {
        let device = try metalDevice()
        let pipeline = try StillPhotoMetalPipeline(device: device)
        let ring = try neutralAppleLogRing(device: device)
        let image = try solidDisplayP3(width: 256, height: 192, code: 0.55)
        let off = try pipeline.render(
            primaryCGImage: image, inputGainMap: nil,
            inGainMinLog2: 0, inGainMaxLog2: 0, inGamma: 1,
            lutRing: ring, xpan: false, hdrEnabled: true,
            opticalParams: neutralOptical())
        var filteredOptical = neutralOptical()
        filteredOptical.opticalFilter = OpticalFilterState(
            diffusionKind: .blackMist, diffusionStrength: 0.45,
            gndStops: 2, gndCenterX: 0.5, gndCenterY: 0.33,
            gndAngleDeg: 0, gndWidth: 0.35, gndFlipped: false)
        let filtered = try pipeline.render(
            primaryCGImage: image, inputGainMap: nil,
            inGainMinLog2: 0, inGainMaxLog2: 0, inGamma: 1,
            lutRing: ring, xpan: false, hdrEnabled: true,
            opticalParams: filteredOptical)
        assertFiniteSDR(off.sdr)
        assertFiniteSDR(filtered.sdr)
        let offTop = meanLinearLumaBand(off.sdr, y0: 0, y1Ratio: 0.22)
        let onTop = meanLinearLumaBand(filtered.sdr, y0: 0, y1Ratio: 0.22)
        XCTAssertGreaterThan(offTop, 0.02)
        XCTAssertLessThan(onTop, offTop * 0.72)
        XCTAssertTrue(onTop.isFinite && offTop.isFinite)
    }

    func testXpan24MPCropExactGeometry() throws {
        let geo = PhotoCropGeometry24MP.make(srcWidth: 5712, srcHeight: 4284, xpan: true)
        let aligned = StillPhotoEncoder.cropSizeAlignedTo4(width: 5712, height: 4284, xpan: true)
        XCTAssertEqual(geo.outWidth, 5712)
        XCTAssertEqual(geo.outHeight, 2108)
        XCTAssertEqual(aligned.width, 5712)
        XCTAssertEqual(aligned.height, 2108)
        XCTAssertEqual(geo.outWidth % 4, 0)
        XCTAssertEqual(geo.outHeight % 4, 0)
        XCTAssertEqual(geo.outWidth / 2, 2856)
        XCTAssertEqual(geo.outHeight / 2, 1054)
        XCTAssertEqual((geo.outWidth / 2) % 2, 0)
        XCTAssertEqual((geo.outHeight / 2) % 2, 0)

        let device = try metalDevice()
        let pipeline = try StillPhotoMetalPipeline(device: device)
        let ring = try neutralAppleLogRing(device: device)
        let image = try solidDisplayP3(width: 5712, height: 4284, code: 0.4618)
        let rendered = try pipeline.render(
            primaryCGImage: image, inputGainMap: nil,
            inGainMinLog2: 0, inGainMaxLog2: 0, inGamma: 1,
            lutRing: ring, xpan: true, hdrEnabled: true,
            opticalParams: neutralOptical())
        XCTAssertEqual(CVPixelBufferGetWidth(rendered.sdr), 5712)
        XCTAssertEqual(CVPixelBufferGetHeight(rendered.sdr), 2108)
        XCTAssertEqual(CVPixelBufferGetWidth(rendered.gainMap), 2856)
        XCTAssertEqual(CVPixelBufferGetHeight(rendered.gainMap), 1054)
    }

    func testRapidBurst20PhotosBoundedMemory() async throws {
        let device = try metalDevice()
        let pipeline = try StillPhotoMetalPipeline(device: device)
        let ring = try neutralAppleLogRing(device: device)
        let image = try solidDisplayP3(width: 1280, height: 960, code: 0.4618)
        let optical = neutralOptical()
        let baseline = LutEngineBridge.physicalFootprintBytes()
        var payloads = try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    let rendered = try pipeline.render(
                        primaryCGImage: image, inputGainMap: nil,
                        inGainMinLog2: 0, inGainMaxLog2: 0, inGamma: 1,
                        lutRing: ring, xpan: true, hdrEnabled: true,
                        opticalParams: optical)
                    return try IsoHdrHeicEncoder.encodeFilmHdrHeic(
                        gradedBaseBuffer: rendered.sdr,
                        filmGainMapBuffer: rendered.gainMap,
                        filmMaxHeadroomLog2: log2f(2.45),
                        sourceMetadata: [:])
                }
            }
            var collected: [Data] = []
            collected.reserveCapacity(20)
            for try await data in group {
                collected.append(data)
            }
            return collected
        }
        XCTAssertEqual(payloads.count, 20)
        XCTAssertTrue(payloads.allSatisfy { !$0.isEmpty })
        let budget = UInt64(165 * 1024 * 1024)
        let holding = LutEngineBridge.physicalFootprintBytes()
        XCTAssertLessThan(holding, baseline &+ budget)
        payloads.removeAll()
        let settled = LutEngineBridge.physicalFootprintBytes()
        let settledAgain = LutEngineBridge.physicalFootprintBytes()
        XCTAssertLessThan(settled, baseline &+ budget)
        XCTAssertLessThanOrEqual(settledAgain, settled &+ UInt64(16 * 1024 * 1024))
    }

    private func metalDevice() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU")
        }
        return device
    }

    private func neutralOptical() -> OpticalControlParams {
        OpticalControlParams(
            desharpStrength: 0, invLtmStrength: 0, halationStrength: 0, mistStrength: 0, halationDampRate: 8,
            vignetteStrength: 0, grainSigma: 0, previewGrainCompGain: 1, chromaOffsetScale: 1,
            seriousThermal1Tap: false)
    }

    private func neutralAppleLogRing(device: MTLDevice) throws -> LutTextureRing {
        let ring = try LutTextureRing(device: device)
        var recipe = LutEngineBridge.defaultRecipe(mode: 2)
        recipe.baseOpacity = 0
        recipe.lookOpacity = 0
        recipe.odtMode = 0
        recipe.density = 0
        recipe.highlightDesaturation = 0
        let baked = ring.bake(tier: .s, recipe: recipe)
        XCTAssertEqual(baked.status, 0)
        XCTAssertTrue(baked.published)
        return ring
    }

    private func solidDisplayP3(width: Int, height: Int, code: CGFloat) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: info))
        ctx.setFillColor(red: code, green: code, blue: code, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func solidGainMap(width: Int, height: Int, code: UInt8) throws -> CGImage {
        let bytes = Data(repeating: code, count: width * height)
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func withLockedBase<T>(_ buffer: CVPixelBuffer, _ body: (UnsafePointer<UInt8>, Int, Int, Int) -> T) -> T {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        return body(base, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), CVPixelBufferGetBytesPerRow(buffer))
    }

    private func bgra(_ base: UnsafePointer<UInt8>, _ x: Int, _ y: Int, _ bpr: Int) -> (r: Double, g: Double, b: Double) {
        let o = y * bpr + x * 4
        return (Double(base[o + 2]) / 255, Double(base[o + 1]) / 255, Double(base[o]) / 255)
    }

    private func srgbToLinear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private func linearLuma(_ p: (r: Double, g: Double, b: Double)) -> Double {
        0.2290 * srgbToLinear(p.r) + 0.6917 * srgbToLinear(p.g) + 0.0793 * srgbToLinear(p.b)
    }

    private func centerBGRA(_ buffer: CVPixelBuffer) -> (r: Double, g: Double, b: Double) {
        withLockedBase(buffer) { base, width, height, bpr in
            XCTAssertGreaterThan(width, 0)
            XCTAssertGreaterThan(height, 0)
            return bgra(base, width / 2, height / 2, bpr)
        }
    }

    private func meanLinearLuma(_ buffer: CVPixelBuffer, inset: Int) -> Double {
        withLockedBase(buffer) { base, width, height, bpr in
            var sum = 0.0
            var count = 0.0
            let x0 = max(0, width / 2 - inset)
            let y0 = max(0, height / 2 - inset)
            let x1 = min(width, width / 2 + inset)
            let y1 = min(height, height / 2 + inset)
            for y in y0..<y1 {
                for x in x0..<x1 {
                    sum += linearLuma(bgra(base, x, y, bpr))
                    count += 1
                }
            }
            return sum / count
        }
    }

    private func meanLinearLumaBand(_ buffer: CVPixelBuffer, y0: Int, y1Ratio: Double) -> Double {
        withLockedBase(buffer) { base, width, height, bpr in
            var sum = 0.0
            var count = 0.0
            let y1 = max(y0 + 1, min(height, Int((Double(height) * y1Ratio).rounded())))
            for y in y0..<y1 {
                for x in 0..<width {
                    sum += linearLuma(bgra(base, x, y, bpr))
                    count += 1
                }
            }
            return sum / count
        }
    }

    private func assertFiniteSDR(_ buffer: CVPixelBuffer) {
        withLockedBase(buffer) { base, width, height, bpr in
            XCTAssertGreaterThan(width, 0)
            XCTAssertGreaterThan(height, 0)
            for y in 0..<height {
                for x in 0..<width {
                    let p = bgra(base, x, y, bpr)
                    XCTAssertTrue(p.r.isFinite && p.g.isFinite && p.b.isFinite)
                    XCTAssertGreaterThanOrEqual(p.r, 0)
                    XCTAssertLessThanOrEqual(p.r, 1)
                }
            }
        }
    }

    private struct SDRField {
        var minCode: Int
        var maxCode: Int
        var meanLinear: Double
    }

    private func sdrField(_ buffer: CVPixelBuffer) -> SDRField {
        withLockedBase(buffer) { base, width, height, bpr in
            var minCode = 255
            var maxCode = 0
            var sum = 0.0
            var count = 0.0
            for y in 0..<height {
                for x in 0..<width {
                    let p = bgra(base, x, y, bpr)
                    let codes = [Int(base[y * bpr + x * 4]), Int(base[y * bpr + x * 4 + 1]), Int(base[y * bpr + x * 4 + 2])]
                    minCode = min(minCode, codes.min()!)
                    maxCode = max(maxCode, codes.max()!)
                    sum += linearLuma(p)
                    count += 1
                }
            }
            return SDRField(minCode: minCode, maxCode: maxCode, meanLinear: sum / count)
        }
    }

    private func maxGainCode(_ buffer: CVPixelBuffer) -> Int {
        withLockedBase(buffer) { base, width, height, bpr in
            var peak = 0
            for y in 0..<height {
                for x in 0..<width {
                    peak = max(peak, Int(base[y * bpr + x]))
                }
            }
            return peak
        }
    }

    private func syntheticOrientedHeic(orientation: Int) throws -> Data {
        let primary = try solidDisplayP3(width: 64, height: 48, code: 0.5)
        let gainBytes = Data(repeating: 180, count: 32 * 24)
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil))
        let exif: [CFString: Any] = [
            kCGImagePropertyExifFocalLength: 24.0,
            kCGImagePropertyExifFNumber: 1.78,
            kCGImagePropertyExifISOSpeedRatings: [100],
            kCGImagePropertyExifExposureTime: 0.01
        ]
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyPixelWidth: 64,
            kCGImagePropertyPixelHeight: 48,
            kCGImagePropertyExifDictionary: exif
        ]
        CGImageDestinationAddImage(dest, primary, props as CFDictionary)
        let aux: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: gainBytes as CFData,
            kCGImageAuxiliaryDataInfoDataDescription: [
                kCGImagePropertyWidth: 32,
                kCGImagePropertyHeight: 24,
                kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8,
                kCGImagePropertyBytesPerRow: 32,
                kCGImagePropertyColorModel: kCGImagePropertyColorModelGray
            ] as [CFString: Any],
            kCGImageAuxiliaryDataInfoMetadata: hdrgmMetadata(maxHeadroomLog2: log2f(2.45))
        ]
        CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeHDRGainMap, aux as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "Halation65.StillPhotoTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "HEIC 编码失败"])
        }
        return out as Data
    }

    private func hdrgmMetadata(maxHeadroomLog2: Float) -> CGImageMetadata {
        let meta = CGImageMetadataCreateMutable()
        let ns = "http://ns.adobe.com/hdr-gain-map/1.0/" as CFString
        CGImageMetadataRegisterNamespaceForPrefix(meta, ns, "hdrgm" as CFString, nil)
        func setTag(_ key: String, _ value: String) {
            let tag = CGImageMetadataTagCreate(ns, "hdrgm" as CFString, key as CFString, .string, value as CFString)!
            CGImageMetadataSetTagWithPath(meta, nil, "hdrgm:\(key)" as CFString, tag)
        }
        let maxStr = String(format: "%.5f", Double(maxHeadroomLog2))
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
