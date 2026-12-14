import Metal
import XCTest
@testable import Halation65M0

final class S9PanasonicBackendTests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testMetalBackendShaderStringsPresent() throws {
        let h = try String(contentsOfFile: "ios/Renderer/Shaders/S9PanasonicBackend.h", encoding: .utf8)
        let m = try String(contentsOfFile: "ios/Renderer/Shaders/S9PanasonicBackend.metal", encoding: .utf8)
        XCTAssertTrue(h.contains("apply_lightweight_aces_rgc"))
        XCTAssertTrue(h.contains("render_s9_realtime_lut_pipeline"))
        XCTAssertTrue(h.contains("texture3d<half>"))
        XCTAssertTrue(m.contains("s9RenderBackendLutPipeline"))
    }

    func testBackendKernelIdentityLutAndVLog() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9RenderBackendLutPipeline") else {
            throw XCTSkip("s9RenderBackendLutPipeline not in default metallib; shader linked on device builds")
        }

        let width = 2
        let height = 2
        let dim = 33

        let inputDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        inputDesc.usage = [.shaderRead]
        let dstDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        dstDesc.usage = [.shaderWrite]

        let lutDesc = MTLTextureDescriptor()
        lutDesc.textureType = .type3D
        lutDesc.pixelFormat = .rgba16Float
        lutDesc.width = dim
        lutDesc.height = dim
        lutDesc.depth = dim
        lutDesc.usage = [.shaderRead]

        let inputTex = try XCTUnwrap(gpu.makeTexture(descriptor: inputDesc))
        let dstTex = try XCTUnwrap(gpu.makeTexture(descriptor: dstDesc))
        let lutTex = try XCTUnwrap(gpu.makeTexture(descriptor: lutDesc))

        let maxIdx = Float(dim - 1)
        var lutData = [SIMD4<Float16>](repeating: SIMD4<Float16>(0, 0, 0, 1), count: dim * dim * dim)
        for ib in 0 ..< dim {
            for ig in 0 ..< dim {
                for ir in 0 ..< dim {
                    let idx = (ib * dim + ig) * dim + ir
                    lutData[idx] = SIMD4<Float16>(
                        Float16(Float(ir) / maxIdx),
                        Float16(Float(ig) / maxIdx),
                        Float16(Float(ib) / maxIdx),
                        Float16(1))
                }
            }
        }
        let lutRegion = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: dim, height: dim, depth: dim))
        lutTex.replace(region: lutRegion, mipmapLevel: 0, slice: 0, withBytes: lutData, bytesPerRow: dim * 8, bytesPerImage: dim * dim * 8)

        let midApple = Float(0.488)
        var inputPixels = [SIMD4<Float>](repeating: SIMD4(midApple, midApple, midApple, 1), count: width * height)
        let region2D = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        inputTex.replace(region: region2D, mipmapLevel: 0, withBytes: &inputPixels, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride)

        let pipeline = try XCTUnwrap(gpu.makeComputePipelineState(function: function))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        var tier: Int32 = 0
        var gain: Float = 1.0
        var scatter = SIMD3<Float>(repeating: 0)
        var halo: Float = 0

        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(commandBuffer.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inputTex, index: 0)
        encoder.setTexture(lutTex, index: 1)
        encoder.setTexture(dstTex, index: 2)
        encoder.setBytes(&tier, length: MemoryLayout<Int32>.stride, index: 0)
        encoder.setBytes(&gain, length: MemoryLayout<Float>.stride, index: 1)
        encoder.setBytes(&scatter, length: MemoryLayout<SIMD3<Float>>.stride, index: 2)
        encoder.setBytes(&halo, length: MemoryLayout<Float>.stride, index: 3)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        var out = [SIMD4<Float>](repeating: .zero, count: width * height)
        dstTex.getBytes(&out, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region2D, mipmapLevel: 0)
        XCTAssertGreaterThan(out[0].x, 0.35)
        XCTAssertLessThan(out[0].x, 0.55)
        XCTAssertGreaterThanOrEqual(out[0].y, 0)
        XCTAssertGreaterThanOrEqual(out[0].z, 0)
    }
}