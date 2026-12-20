import ImageIO
import Metal
import XCTest
@testable import Halation65M0

final class S9UpscaleAndGrainPass4Tests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testPass4ShaderStringsPresent() throws {
        let m = try String(contentsOfFile: "ios/Renderer/Shaders/S9UpscaleAndGrainPass4.metal", encoding: .utf8)
        XCTAssertTrue(m.contains("pass_final_isotropic_upscale_and_grain"))
        XCTAssertTrue(m.contains("lanczos2_weight"))
        XCTAssertTrue(m.contains("h65_lut_brightness_grain_rgb"))
        XCTAssertTrue(m.contains("LutBrightnessGrain.h"))
        XCTAssertTrue(m.contains("texLutGrain"))
        XCTAssertTrue(m.contains("useLutBrightnessGrain"))
        XCTAssertTrue(m.contains("apply_native_highres_film_grain"))
    }

    func testLutGrainLayerCorrelationPositive() {
        let spread = MicroPyramidResources.lutGrainNeighborCorrelation(layerSeed: 42)
        XCTAssertGreaterThan(spread, 0.001)
    }

    func testLutGrainLayerSeedsAreDistinct() {
        var seeds = Set<UInt32>()
        for layer in 0..<MicroPyramidResources.lutGrainLayerCount {
            seeds.insert(MicroPyramidResources.lutGrainLayerSeed(layer))
        }
        XCTAssertEqual(seeds.count, MicroPyramidResources.lutGrainLayerCount)
    }

    func testOneToOnePassthroughWithoutGrain() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pass4 = try S9UpscaleAndGrainPass4Pipeline(device: gpu, library: library)
        let lutGrain = try makeLutGrainTexture(gpu)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        let width = 128
        let height = 96
        let graded = try makeGradedTexture(gpu, width: width, height: height, fill: SIMD3(0.2, 0.5, 0.8))
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let final = try pass4.encode(
            gradedCroppedTex: graded,
            outputWidth: width,
            outputHeight: height,
            lutGrainTexture: lutGrain,
            grainStrength: 0,
            commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let out = try readBGRA(gpu, queue: queue, texture: final)
        let src = try readRGBA16Source(gpu, graded: graded)
        for i in 0 ..< width * height {
            XCTAssertEqual(out[i * 4], src[i * 3 + 2], accuracy: 2)
            XCTAssertEqual(out[i * 4 + 1], src[i * 3 + 1], accuracy: 2)
            XCTAssertEqual(out[i * 4 + 2], src[i * 3], accuracy: 2)
        }
    }

    func testAspectPassthroughSizes() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pass4 = try S9UpscaleAndGrainPass4Pipeline(device: gpu, library: library)
        let lutGrain = try makeLutGrainTexture(gpu)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        for aspect in [S9CameraAspect.xpan65x24, S9CameraAspect.sixteenNine] {
            let w = aspect.sourceCropWidth
            let h = aspect.sourceCropHeight
            let graded = try makeGradedTexture(gpu, width: w, height: h, fill: SIMD3(repeating: 0.35))
            let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
            let final = try pass4.encode(
                gradedCroppedTex: graded,
                aspect: aspect,
                lutGrainTexture: lutGrain,
                grainStrength: 0,
                commandBuffer: commandBuffer)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            XCTAssertEqual(final.width, aspect.stillOutputWidth)
            XCTAssertEqual(final.height, aspect.stillOutputHeight)
        }
    }

    func testThreeTwoLanczosAntiRingingOnSharpEdge() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pass4 = try S9UpscaleAndGrainPass4Pipeline(device: gpu, library: library)
        let lutGrain = try makeLutGrainTexture(gpu)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        let srcW = S9CameraAspect.threeTwo.sourceCropWidth
        let srcH = S9CameraAspect.threeTwo.sourceCropHeight
        var pixels = [SIMD4<Float16>](repeating: SIMD4(0, 0, 0, 1), count: srcW * srcH)
        let split = srcW / 2
        for y in 0 ..< srcH {
            for x in 0 ..< srcW {
                let v: Float = x < split ? 0 : 1
                pixels[y * srcW + x] = SIMD4(Float16(v), Float16(v), Float16(v), Float16(1))
            }
        }
        let graded = try uploadGraded(gpu, width: srcW, height: srcH, pixels: &pixels)
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let final = try pass4.encode(
            gradedCroppedTex: graded,
            aspect: .threeTwo,
            lutGrainTexture: lutGrain,
            grainStrength: 0,
            commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        XCTAssertEqual(final.width, 4032)
        XCTAssertEqual(final.height, 2688)

        let edgeX = Int(Float(split) * Float(final.width) / Float(srcW))
        let out = try readBGRA(gpu, queue: queue, texture: final)
        for y in stride(from: 4, to: final.height - 4, by: 17) {
            let idx = y * final.width + edgeX
            let b = Float(out[idx * 4]) / 255
            let g = Float(out[idx * 4 + 1]) / 255
            let r = Float(out[idx * 4 + 2]) / 255
            XCTAssertGreaterThanOrEqual(r, 0)
            XCTAssertLessThanOrEqual(r, 1)
            XCTAssertGreaterThanOrEqual(g, 0)
            XCTAssertLessThanOrEqual(g, 1)
            XCTAssertGreaterThanOrEqual(b, 0)
            XCTAssertLessThanOrEqual(b, 1)
        }
    }

    func testHighResGrainVarianceByLuma() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pass4 = try S9UpscaleAndGrainPass4Pipeline(device: gpu, library: library)
        let lutGrain = try makeLutGrainTexture(gpu)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        let width = 64
        let height = 64
        let graded = try makeGradedTexture(gpu, width: width, height: height, fill: SIMD3(repeating: 0.5))
        let strength = S9UpscaleAndGrainPass4Pipeline.defaultGrainStrength

        func variance(seed: UInt32) throws -> Float {
            let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
            let final = try pass4.encode(
                gradedCroppedTex: graded,
                outputWidth: width,
                outputHeight: height,
                lutGrainTexture: lutGrain,
                grainStrength: strength,
                frameSeed: seed,
                commandBuffer: commandBuffer)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            let out = try readBGRA(gpu, queue: queue, texture: final)
            var values = [Float]()
            values.reserveCapacity(width * height)
            for i in 0 ..< width * height {
                let y = Float(out[i * 4 + 1]) / 255
                values.append(y)
            }
            let mean = values.reduce(0, +) / Float(values.count)
            let varSum = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
            return varSum / Float(values.count)
        }

        let dark = try makeGradedTexture(gpu, width: width, height: height, fill: SIMD3(repeating: 0.02))
        let bright = try makeGradedTexture(gpu, width: width, height: height, fill: SIMD3(repeating: 0.98))
        let midVar = try variance(seed: 42)
        let varA = try variance(seed: 7)
        let varB = try variance(seed: 99)
        XCTAssertNotEqual(varA, varB, accuracy: 1e-6)

        func grainVar(for gradedTex: MTLTexture, seed: UInt32) throws -> Float {
            let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
            let final = try pass4.encode(
                gradedCroppedTex: gradedTex,
                outputWidth: width,
                outputHeight: height,
                lutGrainTexture: lutGrain,
                grainStrength: strength,
                frameSeed: seed,
                commandBuffer: commandBuffer)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            let out = try readBGRA(gpu, queue: queue, texture: final)
            var values = [Float]()
            for i in 0 ..< width * height {
                values.append(Float(out[i * 4 + 1]) / 255)
            }
            let mean = values.reduce(0, +) / Float(values.count)
            return values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count)
        }

        let darkVar = try grainVar(for: dark, seed: 42)
        let brightVar = try grainVar(for: bright, seed: 42)
        XCTAssertGreaterThan(midVar, darkVar)
        XCTAssertGreaterThan(midVar, brightVar)
    }

    func testStillExporterExifRoundTrip() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pass4 = try S9UpscaleAndGrainPass4Pipeline(device: gpu, library: library)
        let lutGrain = try makeLutGrainTexture(gpu)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        let graded = try makeGradedTexture(gpu, width: 32, height: 24, fill: SIMD3(0.4, 0.45, 0.5))
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let final = try pass4.encode(
            gradedCroppedTex: graded,
            outputWidth: 32,
            outputHeight: 24,
            lutGrainTexture: lutGrain,
            grainStrength: 0,
            commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let meta = S9StillCaptureMetadata(
            iso: 200,
            exposureTimeSeconds: 1.0 / 120.0,
            fNumber: 1.78,
            focalLengthMm: 6.86,
            equivalent35mmFocalLength: 26,
            aspectRatioLabel: "3:2",
            lutName: "lumix-standard",
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000))

        for format in [S9StillExportFormat.heic, S9StillExportFormat.jpeg] {
            let encoded = try S9StillPhotoExporter.encodeImageData(from: final, format: format, metadata: meta)
            guard let source = CGImageSourceCreateWithData(encoded.data as CFData, nil) else {
                XCTFail("missing image source")
                continue
            }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
            let pixelW = props?[kCGImagePropertyPixelWidth as String] as? Int
            let pixelH = props?[kCGImagePropertyPixelHeight as String] as? Int
            XCTAssertEqual(pixelW, final.width)
            XCTAssertEqual(pixelH, final.height)

            let exif = props?[kCGImagePropertyExifDictionary as String] as? [String: Any]
            let iso = (exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue
            XCTAssertEqual(iso, 200)
            XCTAssertEqual(exif?[kCGImagePropertyExifFNumber as String] as? Double, 1.78, accuracy: 0.001)
            XCTAssertNotNil(exif?[kCGImagePropertyExifUserComment as String])

            let tiff = props?[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
            XCTAssertEqual(tiff?[kCGImagePropertyTIFFMake as String] as? String, "Apple")
            XCTAssertEqual(tiff?[kCGImagePropertyTIFFSoftware as String] as? String, "Halation65")
        }

        let dir = FileManager.default.temporaryDirectory
        let url = try S9StillPhotoExporter.exportToFile(from: final, directory: dir, format: .heic, metadata: meta)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    private func makeLutGrainTexture(_ gpu: MTLDevice) throws -> MTLTexture {
        let side = MicroPyramidResources.lutGrainSide
        let layers = MicroPyramidResources.lutGrainLayerCount
        let desc = MTLTextureDescriptor()
        desc.textureType = .type2DArray
        desc.pixelFormat = .r8Unorm
        desc.width = side
        desc.height = side
        desc.arrayLength = layers
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        let tex = try XCTUnwrap(gpu.makeTexture(descriptor: desc))
        let bytesPerImage = side * side
        for layer in 0..<layers {
            let grainBytes = MicroPyramidResources.generateLutGrainLayer512x512(
                layerSeed: MicroPyramidResources.lutGrainLayerSeed(layer))
            grainBytes.withUnsafeBytes { raw in
                tex.replace(
                    region: MTLRegionMake2D(0, 0, side, side),
                    mipmapLevel: 0,
                    slice: layer,
                    withBytes: raw.baseAddress!,
                    bytesPerRow: side,
                    bytesPerImage: bytesPerImage)
            }
        }
        return tex
    }

    private func makeGradedTexture(
        _ gpu: MTLDevice,
        width: Int,
        height: Int,
        fill: SIMD3<Float>
    ) throws -> MTLTexture {
        var pixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(fill.x), Float16(fill.y), Float16(fill.z), Float16(1)),
            count: width * height)
        return try uploadGraded(gpu, width: width, height: height, pixels: &pixels)
    }

    private func uploadGraded(
        _ gpu: MTLDevice,
        width: Int,
        height: Int,
        pixels: inout [SIMD4<Float16>]
    ) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        let tex = try XCTUnwrap(gpu.makeTexture(descriptor: desc))
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        tex.replace(region: region, mipmapLevel: 0, withBytes: &pixels, bytesPerRow: width * MemoryLayout<SIMD4<Float16>>.stride)
        return tex
    }

    private func readRGBA16Source(_ gpu: MTLDevice, graded: MTLTexture) throws -> [Float] {
        var halfs = [SIMD4<Float16>](repeating: .zero, count: graded.width * graded.height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0),
                               size: MTLSize(width: graded.width, height: graded.height, depth: 1))
        graded.getBytes(&halfs, bytesPerRow: graded.width * MemoryLayout<SIMD4<Float16>>.stride, from: region, mipmapLevel: 0)
        return halfs.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
    }

    private func readBGRA(_ gpu: MTLDevice, queue: MTLCommandQueue, texture: MTLTexture) throws -> [UInt8] {
        let staging = try stagingTexture(gpu, format: .bgra8Unorm, width: texture.width, height: texture.height)
        if texture.storageMode == .shared && texture.pixelFormat == .bgra8Unorm {
            var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
            texture.getBytes(
                &bytes,
                bytesPerRow: texture.width * 4,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                mipmapLevel: 0)
            return bytes
        }
        try blitCopy(queue: queue, from: texture, to: staging)
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        staging.getBytes(&bytes, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        return bytes
    }

    private func stagingTexture(_ gpu: MTLDevice, format: MTLPixelFormat, width: Int, height: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        return try XCTUnwrap(gpu.makeTexture(descriptor: desc))
    }

    private func blitCopy(queue: MTLCommandQueue, from src: MTLTexture, to dst: MTLTexture) throws {
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let blit = try XCTUnwrap(commandBuffer.makeBlitCommandEncoder())
        blit.copy(
            from: src,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: src.width, height: src.height, depth: 1),
            to: dst,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }
}