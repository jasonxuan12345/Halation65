import Metal
import XCTest
@testable import Halation65M0

final class S9MicroContrastAndChromaCleanTests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testUniformGrayPreservesLuminance() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pso = try makePassPSO(gpu: gpu, library: library)
        let width = 32
        let height = 32
        let gray: Float = 0.18
        let linear = try makeLinearTexture(gpu, width: width, height: height, fill: SIMD3(repeating: gray))
        let fine = try makeScalarTexture(gpu, width: width, height: height, fill: gray)
        let medium = try makeScalarTexture(gpu, width: width, height: height, fill: gray)
        let dst = try makeLinearTexture(gpu, width: width, height: height, fill: .zero)

        try encodePass(
            gpu: gpu,
            pso: pso,
            linear: linear,
            fine: fine,
            medium: medium,
            dst: dst,
            microContrast: 0.22)

        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let out = try readRGB16(gpu, queue: queue, texture: dst)
        XCTAssertEqual(out.min() ?? 0, out.max() ?? 0, accuracy: 0.01)
        XCTAssertEqual(out[0], gray, accuracy: 0.03)
    }

    func testMidBoostAndHighFrequencyAttenuation() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pso = try makePassPSO(gpu: gpu, library: library)
        let width = 16
        let height = 16
        let centerY: Float = 0.42
        let fineY: Float = 0.30
        let mediumY: Float = 0.22

        var pixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(centerY), Float16(centerY), Float16(centerY), Float16(1)),
            count: width * height)
        let linear = try uploadLinearTexture(gpu, width: width, height: height, pixels: &pixels)
        let fine = try makeScalarTexture(gpu, width: width, height: height, fill: fineY)
        let medium = try makeScalarTexture(gpu, width: width, height: height, fill: mediumY)
        let dst = try makeLinearTexture(gpu, width: width, height: height, fill: .zero)

        try encodePass(gpu: gpu, pso: pso, linear: linear, fine: fine, medium: medium, dst: dst, microContrast: 0.22)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let boosted = try readRGB16(gpu, queue: queue, texture: dst)[0]

        try encodePass(gpu: gpu, pso: pso, linear: linear, fine: fine, medium: medium, dst: dst, microContrast: 0.0)
        let neutral = try readRGB16(gpu, queue: queue, texture: dst)[0]

        XCTAssertGreaterThan(boosted, neutral)
        XCTAssertLessThan(boosted, centerY + 0.05)
    }

    func testChromaNoiseSuppressionOnFlatLuma() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pso = try makePassPSO(gpu: gpu, library: library)
        let width = 9
        let height = 9
        let base: Float = 0.20
        var pixels = [SIMD4<Float16>](repeating: SIMD4(0, 0, 0, 1), count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let hotR = (x + y) % 2 == 0
                let r = hotR ? base + 0.07 : base - 0.07
                let b = hotR ? base - 0.07 : base + 0.07
                pixels[y * width + x] = SIMD4(Float16(r), Float16(base), Float16(b), Float16(1))
            }
        }
        let linear = try uploadLinearTexture(gpu, width: width, height: height, pixels: &pixels)
        let fine = try makeScalarTexture(gpu, width: width, height: height, fill: base)
        let medium = try makeScalarTexture(gpu, width: width, height: height, fill: base)
        let dst = try makeLinearTexture(gpu, width: width, height: height, fill: .zero)

        try encodePass(gpu: gpu, pso: pso, linear: linear, fine: fine, medium: medium, dst: dst, microContrast: 0.0)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let centerIdx = (height / 2) * width + (width / 2)
        let out = try readRGB16(gpu, queue: queue, texture: dst)
        let chromaErr = abs(out[centerIdx * 3] - out[centerIdx * 3 + 2])
        XCTAssertLessThan(chromaErr, 0.05)
    }

    private func makePassPSO(gpu: MTLDevice, library: MTLLibrary) throws -> MTLComputePipelineState {
        guard let function = library.makeFunction(name: "s9MicroContrastAndChromaCleanPass") else {
            throw XCTSkip("s9MicroContrastAndChromaCleanPass not in default library")
        }
        return try gpu.makeComputePipelineState(function: function)
    }

    private func encodePass(
        gpu: MTLDevice,
        pso: MTLComputePipelineState,
        linear: MTLTexture,
        fine: MTLTexture,
        medium: MTLTexture,
        dst: MTLTexture,
        microContrast: Float
    ) throws {
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(commandBuffer.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pso)
        encoder.setTexture(linear, index: 0)
        encoder.setTexture(fine, index: 1)
        encoder.setTexture(medium, index: 2)
        encoder.setTexture(dst, index: 3)
        var amount = microContrast
        encoder.setBytes(&amount, length: MemoryLayout<Float>.stride, index: 0)

        let threads = MTLSize(width: dst.width, height: dst.height, depth: 1)
        let tgWidth = min(pso.threadExecutionWidth, dst.width)
        let tgHeight = max(1, pso.maxTotalThreadsPerThreadgroup / tgWidth)
        let threadgroup = MTLSize(width: tgWidth, height: tgHeight, depth: 1)
        if h65SupportsNonUniformThreadgroups(gpu) {
            encoder.dispatchThreads(threads, threadsPerThreadgroup: threadgroup)
        } else {
            encoder.dispatchThreadgroups(
                MTLSize(
                    width: (dst.width + tgWidth - 1) / tgWidth,
                    height: (dst.height + tgHeight - 1) / tgHeight,
                    depth: 1),
                threadsPerThreadgroup: threadgroup)
        }
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }

    private func makeLinearTexture(
        _ gpu: MTLDevice,
        width: Int,
        height: Int,
        fill: SIMD3<Float>
    ) throws -> MTLTexture {
        var pixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(fill.x), Float16(fill.y), Float16(fill.z), Float16(1)),
            count: width * height)
        return try uploadLinearTexture(gpu, width: width, height: height, pixels: &pixels)
    }

    private func makeScalarTexture(_ gpu: MTLDevice, width: Int, height: Int, fill: Float) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float,
            width: width,
            height: height,
            mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        let tex = try XCTUnwrap(gpu.makeTexture(descriptor: desc))
        var halfs = [Float16](repeating: Float16(fill), count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        tex.replace(region: region, mipmapLevel: 0, withBytes: &halfs, bytesPerRow: width * MemoryLayout<Float16>.stride)
        return tex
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
        desc.usage = [.shaderRead, .shaderWrite]
        let tex = try XCTUnwrap(gpu.makeTexture(descriptor: desc))
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        tex.replace(region: region, mipmapLevel: 0, withBytes: &pixels, bytesPerRow: width * MemoryLayout<SIMD4<Float16>>.stride)
        return tex
    }

    private func readRGB16(_ gpu: MTLDevice, queue: MTLCommandQueue, texture: MTLTexture) throws -> [Float] {
        let staging = try stagingTexture(gpu, format: .rgba16Float, width: texture.width, height: texture.height)
        try blitCopy(queue: queue, from: texture, to: staging)
        var halfs = [SIMD4<Float16>](repeating: .zero, count: texture.width * texture.height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: texture.width, height: texture.height, depth: 1))
        staging.getBytes(&halfs, bytesPerRow: texture.width * MemoryLayout<SIMD4<Float16>>.stride, from: region, mipmapLevel: 0)
        return halfs.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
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