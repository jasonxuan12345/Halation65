import Metal
import XCTest
@testable import Halation65M0

final class S9PyramidBlurPass25Tests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testUniformGrayPreservesDCAndZeroHalationBelowThreshold() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pipeline = try S9PyramidBlurPass25Pipeline(device: gpu, library: library)
        let width = 64
        let height = 64
        let gray: Float = 0.18
        let linear = try makeLinearTexture(gpu, width: width, height: height, fill: SIMD3(repeating: gray))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let outputs = try pipeline.encode(croppedLinearTex: linear, halationThreshold: 0.85, commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        XCTAssertEqual(outputs.halationWideTex.pixelFormat, .rg16Float)
        let fine = try readR16(gpu, queue: queue, texture: outputs.fineLumaTex)
        let mediumR = try readRG16(gpu, queue: queue, texture: outputs.mediumAndHalationTex).map(\.x)
        let wide = try readRG16(gpu, queue: queue, texture: outputs.halationWideTex)
        let halation = wide.map(\.x)
        let wideMuY = wide.map(\.y)

        XCTAssertEqual(fine.min() ?? 0, fine.max() ?? 0, accuracy: 0.004)
        XCTAssertEqual(fine[0], gray, accuracy: 0.02)
        XCTAssertEqual(mediumR.min() ?? 0, mediumR.max() ?? 0, accuracy: 0.004)
        XCTAssertEqual(mediumR[0], gray, accuracy: 0.02)
        XCTAssertEqual(halation.max() ?? 0, 0, accuracy: 1.0e-4)
        XCTAssertTrue(wideMuY.allSatisfy(\.isFinite))
        XCTAssertEqual(wideMuY[0], gray, accuracy: 0.02)
    }

    func testPulseDualScaleSpreadAndHalationDiffusion() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pipeline = try S9PyramidBlurPass25Pipeline(device: gpu, library: library)
        let width = 128
        let height = 128
        let cx = width / 2
        let cy = height / 2
        let gray: Float = 0.18
        let hot: Float = 2.0

        var pixels = [SIMD4<Float16>](repeating: SIMD4(Float16(gray), Float16(gray), Float16(gray), Float16(1)), count: width * height)
        pixels[cy * width + cx] = SIMD4(Float16(hot), Float16(hot), Float16(hot), Float16(1))
        let linear = try uploadLinearTexture(gpu, width: width, height: height, pixels: &pixels)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let outputs = try pipeline.encode(croppedLinearTex: linear, halationThreshold: 0.85, commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        XCTAssertEqual(outputs.halationWideTex.pixelFormat, .rg16Float)
        let fine = try readR16(gpu, queue: queue, texture: outputs.fineLumaTex)
        let medium = try readRG16(gpu, queue: queue, texture: outputs.mediumAndHalationTex)
        let wide = try readRG16(gpu, queue: queue, texture: outputs.halationWideTex)
        let halation = wide.map(\.x)
        XCTAssertTrue(wide.map(\.y).allSatisfy(\.isFinite))

        let center = cy * width + cx
        let offset = 10
        let wing = cy * width + (cx + offset)

        XCTAssertGreaterThan(fine[center], fine[wing])
        XCTAssertGreaterThan(medium[wing].x, fine[wing])
        XCTAssertGreaterThan(fine[center], medium[center].x)
        XCTAssertGreaterThan(halation.max() ?? 0, 0.01)
    }

    func testTextureReuseAcrossConsecutiveEncodes() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pipeline = try S9PyramidBlurPass25Pipeline(device: gpu, library: library)
        let width = 32
        let height = 32
        let linear = try makeLinearTexture(gpu, width: width, height: height, fill: SIMD3(repeating: 0.18))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        let cb0 = try XCTUnwrap(queue.makeCommandBuffer())
        let out0 = try pipeline.encode(croppedLinearTex: linear, commandBuffer: cb0)
        cb0.commit()
        cb0.waitUntilCompleted()

        let cb1 = try XCTUnwrap(queue.makeCommandBuffer())
        let out1 = try pipeline.encode(croppedLinearTex: linear, commandBuffer: cb1)
        cb1.commit()
        cb1.waitUntilCompleted()

        XCTAssertTrue(out0.fineLumaTex === out1.fineLumaTex)
        XCTAssertTrue(out0.mediumAndHalationTex === out1.mediumAndHalationTex)
        XCTAssertTrue(out0.halationWideTex === out1.halationWideTex)
        XCTAssertEqual(out0.halationWideTex.pixelFormat, .rg16Float)
        XCTAssertEqual(out1.halationWideTex.pixelFormat, .rg16Float)
    }

    private func makeLinearTexture(_ gpu: MTLDevice, width: Int, height: Int, fill: SIMD3<Float>) throws -> MTLTexture {
        var pixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(fill.x), Float16(fill.y), Float16(fill.z), Float16(1)),
            count: width * height)
        return try uploadLinearTexture(gpu, width: width, height: height, pixels: &pixels)
    }

    private func uploadLinearTexture(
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
        desc.usage = [.shaderRead]
        let tex = try XCTUnwrap(gpu.makeTexture(descriptor: desc))
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        tex.replace(region: region, mipmapLevel: 0, withBytes: &pixels, bytesPerRow: width * MemoryLayout<SIMD4<Float16>>.stride)
        return tex
    }

    private func readR16(_ gpu: MTLDevice, queue: MTLCommandQueue, texture: MTLTexture) throws -> [Float] {
        let staging = try stagingTexture(gpu, format: .r16Float, width: texture.width, height: texture.height)
        try blitCopy(queue: queue, from: texture, to: staging)
        var halfs = [Float16](repeating: 0, count: texture.width * texture.height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: texture.width, height: texture.height, depth: 1))
        staging.getBytes(&halfs, bytesPerRow: texture.width * MemoryLayout<Float16>.stride, from: region, mipmapLevel: 0)
        return halfs.map { Float($0) }
    }

    private func readRG16(_ gpu: MTLDevice, queue: MTLCommandQueue, texture: MTLTexture) throws -> [SIMD2<Float>] {
        let staging = try stagingTexture(gpu, format: .rg16Float, width: texture.width, height: texture.height)
        try blitCopy(queue: queue, from: texture, to: staging)
        var halfs = [SIMD2<Float16>](repeating: .zero, count: texture.width * texture.height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: texture.width, height: texture.height, depth: 1))
        staging.getBytes(&halfs, bytesPerRow: texture.width * MemoryLayout<SIMD2<Float16>>.stride, from: region, mipmapLevel: 0)
        return halfs.map { SIMD2(Float($0.x), Float($0.y)) }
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