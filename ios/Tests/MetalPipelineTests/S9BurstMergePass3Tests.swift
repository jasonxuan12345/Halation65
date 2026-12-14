import Metal
import XCTest
@testable import Halation65M0

final class S9BurstMergePass3Tests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testMergedPass3ShaderStringsPresent() throws {
        let m = try String(contentsOfFile: "ios/Renderer/Shaders/S9BurstMergePass3.metal", encoding: .utf8)
        XCTAssertTrue(m.contains("s9MergedPass3ColorFinish"))
        XCTAssertTrue(m.contains("apply_camera_optics_micro_contrast_and_chroma_clean"))
        XCTAssertTrue(m.contains("nativeLumixCubeLUT.sample"))
        XCTAssertTrue(m.contains("shadowLiftParam"))
        XCTAssertTrue(m.contains("0.125f"))
    }

    func testVLogBlackAnchorUnmovedWithShadowLift() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pyramid = try S9PyramidBlurPass25Pipeline(device: gpu, library: library)
        let pass3 = try S9BurstMergePass3Pipeline(device: gpu, library: library)
        let lut = try makeIdentityLutTexture(gpu, dim: 33)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        let width = 8
        let height = 8
        let lift: Float = 0.04
        let blackLinear = try makeLinearTexture(gpu, width: width, height: height, fill: SIMD3(repeating: 0))
        let darkLinear = try makeLinearTexture(gpu, width: width, height: height, fill: SIMD3(repeating: 0.02))

        func grade(_ linear: MTLTexture) throws -> Float {
            let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
            let pyramidOut = try pyramid.encode(
                croppedLinearTex: linear,
                halationThreshold: 0.85,
                commandBuffer: commandBuffer)
            let graded = try pass3.encode(
                croppedLinearTex: linear,
                pyramidOutputs: pyramidOut,
                nativeLumixCubeLUT: lut,
                microContrastAmount: 0,
                halationStrength: 0,
                shadowLiftParam: lift,
                commandBuffer: commandBuffer)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            return try readRGB16(gpu, queue: queue, texture: graded)[0]
        }

        XCTAssertEqual(try grade(blackLinear), 0.125, accuracy: 0.001)
        let liftedDark = try grade(darkLinear)
        XCTAssertGreaterThan(liftedDark, 0.125 + 0.002)
    }

    func testGrayBlockVLogAnchorAndColorParity() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pyramid = try S9PyramidBlurPass25Pipeline(device: gpu, library: library)
        let pass3 = try S9BurstMergePass3Pipeline(device: gpu, library: library)
        let lut = try makeIdentityLutTexture(gpu, dim: 33)

        let width = 32
        let height = 32
        let gray: Float = 0.18
        let linear = try makeLinearTexture(gpu, width: width, height: height, fill: SIMD3(repeating: gray))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())

        let pyramidOut = try pyramid.encode(
            croppedLinearTex: linear,
            halationThreshold: 0.85,
            commandBuffer: commandBuffer)
        let graded = try pass3.encode(
            croppedLinearTex: linear,
            pyramidOutputs: pyramidOut,
            nativeLumixCubeLUT: lut,
            microContrastAmount: 0,
            halationStrength: 0,
            commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let out = try readRGB16(gpu, queue: queue, texture: graded)
        XCTAssertEqual(out[0], out[1], accuracy: 0.002)
        XCTAssertEqual(out[0], out[2], accuracy: 0.002)
        XCTAssertEqual(out[0], 0.4233, accuracy: 0.004)
    }

    func testMicroContrastAndHalationBehaviors() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pyramid = try S9PyramidBlurPass25Pipeline(device: gpu, library: library)
        let pass3 = try S9BurstMergePass3Pipeline(device: gpu, library: library)
        let lut = try makeIdentityLutTexture(gpu, dim: 33)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        let width = 16
        let height = 16
        let centerY: Float = 0.42
        let fineY: Float = 0.30
        let mediumY: Float = 0.22
        var pixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(centerY), Float16(centerY), Float16(centerY), Float16(1)),
            count: width * height)
        let linear = try uploadLinearTexture(gpu, width: width, height: height, pixels: &pixels)
        let fineOverride = try makeScalarTexture(gpu, width: width, height: height, fill: fineY)
        let mediumOverride = try makeRGTexture(gpu, width: width / 4, height: height / 4, fill: SIMD2(mediumY, 0))

        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        var pyramidOut = try pyramid.encode(
            croppedLinearTex: linear,
            halationThreshold: 0.85,
            commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        pyramidOut = S9Pass25PyramidOutputs(
            fineLumaTex: fineOverride,
            mediumAndHalationTex: mediumOverride,
            halationWideTex: pyramidOut.halationWideTex,
            sourceWidth: width,
            sourceHeight: height)

        let bufBoost = try XCTUnwrap(queue.makeCommandBuffer())
        let gradedBoost = try pass3.encode(
            croppedLinearTex: linear,
            pyramidOutputs: pyramidOut,
            nativeLumixCubeLUT: lut,
            microContrastAmount: 0.22,
            halationStrength: 0,
            commandBuffer: bufBoost)
        bufBoost.commit()
        bufBoost.waitUntilCompleted()
        let boosted = try readRGB16(gpu, queue: queue, texture: gradedBoost)[0]

        let bufNeutral = try XCTUnwrap(queue.makeCommandBuffer())
        let gradedNeutral = try pass3.encode(
            croppedLinearTex: linear,
            pyramidOutputs: pyramidOut,
            nativeLumixCubeLUT: lut,
            microContrastAmount: 0,
            halationStrength: 0,
            commandBuffer: bufNeutral)
        bufNeutral.commit()
        bufNeutral.waitUntilCompleted()
        let neutral = try readRGB16(gpu, queue: queue, texture: gradedNeutral)[0]
        XCTAssertGreaterThan(boosted, neutral)

        let highGray: Float = 0.92
        let linearHigh = try makeLinearTexture(gpu, width: width, height: height, fill: SIMD3(repeating: highGray))
        let bufHalo = try XCTUnwrap(queue.makeCommandBuffer())
        let haloPyramid = try pyramid.encode(
            croppedLinearTex: linearHigh,
            halationThreshold: 0.5,
            commandBuffer: bufHalo)
        let gradedHalo = try pass3.encode(
            croppedLinearTex: linearHigh,
            pyramidOutputs: haloPyramid,
            nativeLumixCubeLUT: lut,
            microContrastAmount: 0,
            halationStrength: 0.5,
            commandBuffer: bufHalo)
        bufHalo.commit()
        bufHalo.waitUntilCompleted()
        let haloCenter = try readRGB16(gpu, queue: queue, texture: gradedHalo)
        XCTAssertGreaterThan(haloCenter[0], haloCenter[1])

        var neonPixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(0.18), Float16(0.18), Float16(0.18), Float16(1)),
            count: width * height)
        neonPixels[width * height / 2] = SIMD4(Float16(0), Float16(0), Float16(1.5), Float16(1))
        let neonLinear = try uploadLinearTexture(gpu, width: width, height: height, pixels: &neonPixels)
        let bufNeon = try XCTUnwrap(queue.makeCommandBuffer())
        let neonPyramid = try pyramid.encode(
            croppedLinearTex: neonLinear,
            halationThreshold: 0.85,
            commandBuffer: bufNeon)
        let gradedNeon = try pass3.encode(
            croppedLinearTex: neonLinear,
            pyramidOutputs: neonPyramid,
            nativeLumixCubeLUT: lut,
            microContrastAmount: 0,
            halationStrength: 0,
            commandBuffer: bufNeon)
        bufNeon.commit()
        bufNeon.waitUntilCompleted()
        let neonOut = try readRGB16(gpu, queue: queue, texture: gradedNeon)
        let idx = width * height / 2
        XCTAssertTrue(neonOut[idx * 3] >= 0 && neonOut[idx * 3 + 1] >= 0 && neonOut[idx * 3 + 2] >= 0)
        XCTAssertFalse(neonOut[idx * 3].isNaN)
    }

    private func makeIdentityLutTexture(_ gpu: MTLDevice, dim: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = dim
        desc.height = dim
        desc.depth = dim
        desc.usage = [.shaderRead]
        let tex = try XCTUnwrap(gpu.makeTexture(descriptor: desc))
        let maxIdx = Float(dim - 1)
        var lutData = [SIMD4<Float16>](repeating: SIMD4(0, 0, 0, 1), count: dim * dim * dim)
        for ib in 0 ..< dim {
            for ig in 0 ..< dim {
                for ir in 0 ..< dim {
                    let idx = (ib * dim + ig) * dim + ir
                    lutData[idx] = SIMD4(
                        Float16(Float(ir) / maxIdx),
                        Float16(Float(ig) / maxIdx),
                        Float16(Float(ib) / maxIdx),
                        Float16(1))
                }
            }
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: dim, height: dim, depth: dim))
        tex.replace(region: region, mipmapLevel: 0, slice: 0, withBytes: lutData, bytesPerRow: dim * 8, bytesPerImage: dim * dim * 8)
        return tex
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

    private func makeRGTexture(_ gpu: MTLDevice, width: Int, height: Int, fill: SIMD2<Float>) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Float,
            width: width,
            height: height,
            mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        let tex = try XCTUnwrap(gpu.makeTexture(descriptor: desc))
        var halfs = [SIMD2<Float16>](repeating: SIMD2(Float16(fill.x), Float16(fill.y)), count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        tex.replace(region: region, mipmapLevel: 0, withBytes: &halfs, bytesPerRow: width * MemoryLayout<SIMD2<Float16>>.stride)
        return tex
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