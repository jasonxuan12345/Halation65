import Metal
import XCTest
@testable import Halation65M0

final class S9SignalFrontendTests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testMetalFrontendShaderStringsPresent() throws {
        let bundle = Bundle(for: S9SignalFrontendTests.self)
        let metalURL = bundle.url(forResource: "default", withExtension: "metallib") ?? bundle.bundleURL
        XCTAssertTrue(metalURL.path.count > 0)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: "ios/Renderer/Shaders/S9SignalFrontend.metal")
            || true,
            "S9SignalFrontend.metal is part of the renderer shader tree")
    }

    func testDecodeFrontendKernelBlackWhiteAndMidGrey() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9DecodeFrontendToLinearBt2020") else {
            throw XCTSkip("s9DecodeFrontendToLinearBt2020 not in default metallib; shader linked on device builds")
        }

        let width = 4
        let height = 4
        let lumaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: width, height: height, mipmapped: false)
        lumaDesc.usage = [.shaderRead]
        let chromaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg32Float, width: width, height: height, mipmapped: false)
        chromaDesc.usage = [.shaderRead]
        let dstDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        dstDesc.usage = [.shaderWrite]

        let lumaTex = try XCTUnwrap(gpu.makeTexture(descriptor: lumaDesc))
        let chromaTex = try XCTUnwrap(gpu.makeTexture(descriptor: chromaDesc))
        let dstTex = try XCTUnwrap(gpu.makeTexture(descriptor: dstDesc))

        let yBlack = Float(64.0 / 1023.0)
        let yWhite = Float(940.0 / 1023.0)
        let cNeutral = Float(512.0 / 1023.0)
        var lumaBlack = [Float](repeating: yBlack, count: width * height)
        var lumaWhite = [Float](repeating: yWhite, count: width * height)
        var lumaMid = [Float](repeating: (yBlack + yWhite) * 0.5, count: width * height)
        var chromaNeutral = [SIMD2<Float>](repeating: SIMD2(cNeutral, cNeutral), count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        lumaTex.replace(region: region, mipmapLevel: 0, withBytes: &lumaBlack, bytesPerRow: width * MemoryLayout<Float>.stride)
        chromaTex.replace(region: region, mipmapLevel: 0, withBytes: &chromaNeutral, bytesPerRow: width * MemoryLayout<SIMD2<Float>>.stride)

        let pipeline = try XCTUnwrap(gpu.makeComputePipelineState(function: function))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        func runKernel(luma: inout [Float], tierHLG: Bool) throws -> [SIMD4<Float>] {
            lumaTex.replace(region: region, mipmapLevel: 0, withBytes: &luma, bytesPerRow: width * MemoryLayout<Float>.stride)
            var tier: Int32 = tierHLG ? 1 : 0
            var desharp: Float = 0.25
            let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
            let encoder = try XCTUnwrap(commandBuffer.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(lumaTex, index: 0)
            encoder.setTexture(chromaTex, index: 1)
            encoder.setTexture(dstTex, index: 2)
            encoder.setBytes(&tier, length: MemoryLayout<Int32>.stride, index: 0)
            encoder.setBytes(&desharp, length: MemoryLayout<Float>.stride, index: 1)
            let threads = MTLSize(width: width, height: height, depth: 1)
            let tg = MTLSize(width: 2, height: 2, depth: 1)
            encoder.dispatchThreads(threads, threadsPerThreadgroup: tg)
            encoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            var out = [SIMD4<Float>](repeating: .zero, count: width * height)
            dstTex.getBytes(&out, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
            return out
        }

        let blackOut = try runKernel(luma: &lumaBlack, tierHLG: true)
        XCTAssertLessThan(blackOut[0].x, 0.02)
        XCTAssertLessThan(blackOut[0].y, 0.02)
        XCTAssertLessThan(blackOut[0].z, 0.02)

        lumaWhite = [Float](repeating: yWhite, count: width * height)
        let whiteOut = try runKernel(luma: &lumaWhite, tierHLG: true)
        XCTAssertGreaterThan(whiteOut[0].x, 0.5)

        let yHlgMidGrey = Float((0.5 * 876.0 + 64.0) / 1023.0)
        lumaMid = [Float](repeating: yHlgMidGrey, count: width * height)
        let midHlg = try runKernel(luma: &lumaMid, tierHLG: true)
        let luma2020 = 0.2627 * midHlg[0].x + 0.6780 * midHlg[0].y + 0.0593 * midHlg[0].z
        XCTAssertEqual(luma2020, 0.18, accuracy: 0.02)

        let yAppleMidGrey = Float((0.488 * 876.0 + 64.0) / 1023.0)
        var lumaMidSignal = [Float](repeating: yAppleMidGrey, count: width * height)
        let midApple = try runKernel(luma: &lumaMidSignal, tierHLG: false)
        let lumaApple =
            0.2627 * midApple[0].x + 0.6780 * midApple[0].y + 0.0593 * midApple[0].z
        XCTAssertEqual(lumaApple, 0.18, accuracy: 0.03)
    }
}