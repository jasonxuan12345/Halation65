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

    private func finishSDRSignal(_ color: SIMD3<Float>) -> SIMD3<Float> {
        var rgb = simd_clamp(color, SIMD3(repeating: 0), SIMD3(repeating: 32))
        let peak = max(rgb.x, max(rgb.y, rgb.z))
        let knee: Float = 0.85
        let span: Float = 0.15
        let compressed = min(peak, knee) + span * tanh(max(peak - knee, 0) / span)
        rgb *= compressed / max(peak, 1e-4)
        return simd_clamp(rgb, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }

    private func luma709(_ c: SIMD3<Float>) -> Float {
        0.2126390059 * c.x + 0.7151686788 * c.y + 0.0721923154 * c.z
    }

    private func loadLumixCubeGrid() throws -> [SIMD4<Float16>] {
        let candidates = [
            "ios/UI/Resources/LUTs/lumix-standard.cube",
            "../ios/UI/Resources/LUTs/lumix-standard.cube",
            "../../ios/UI/Resources/LUTs/lumix-standard.cube",
        ]
        let cubePath = candidates.first { FileManager.default.fileExists(atPath: $0) }
        guard let path = cubePath else {
            throw XCTSkip("lumix-standard.cube not found from MetalPipelineTests cwd")
        }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        var grid: [SIMD3<Float>] = []
        for raw in text.split(separator: "\n") {
            let line = raw.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let first = trimmed.first, first.isNumber || first == "-" else { continue }
            let parts = trimmed.split(whereSeparator: \.isWhitespace).compactMap { Float($0) }
            if parts.count >= 3 {
                grid.append(SIMD3(parts[0], parts[1], parts[2]))
            }
        }
        guard grid.count == 33 * 33 * 33 else {
            throw XCTSkip("lumix-standard.cube grid size \(grid.count) unexpected")
        }
        return grid.map { SIMD4(Float16($0.x), Float16($0.y), Float16($0.z), Float16(1)) }
    }

    func testLumixStandardHighlightMonotonicityAndColorFidelityOnGPU() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9RenderBackendLutPipeline") else {
            throw XCTSkip("s9RenderBackendLutPipeline not in default metallib")
        }

        let dim = 33
        let lutData = try loadLumixCubeGrid()
        let lutDesc = MTLTextureDescriptor()
        lutDesc.textureType = .type3D
        lutDesc.pixelFormat = .rgba16Float
        lutDesc.width = dim
        lutDesc.height = dim
        lutDesc.depth = dim
        lutDesc.usage = [.shaderRead]
        let lutTex = try XCTUnwrap(gpu.makeTexture(descriptor: lutDesc))
        let lutRegion = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: dim, height: dim, depth: dim))
        lutTex.replace(
            region: lutRegion, mipmapLevel: 0, slice: 0,
            withBytes: lutData, bytesPerRow: dim * 8, bytesPerImage: dim * dim * 8)

        let pipeline = try XCTUnwrap(gpu.makeComputePipelineState(function: function))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        func sampleHLG(_ hlg: SIMD3<Float>) throws -> SIMD3<Float> {
            let inputDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
            inputDesc.usage = [.shaderRead]
            let dstDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
            dstDesc.usage = [.shaderWrite]
            let inputTex = try XCTUnwrap(gpu.makeTexture(descriptor: inputDesc))
            let dstTex = try XCTUnwrap(gpu.makeTexture(descriptor: dstDesc))
            var px = SIMD4(hlg.x, hlg.y, hlg.z, 1)
            let region2D = MTLRegion(
                origin: MTLOrigin(x: 0, y: 0, z: 0),
                size: MTLSize(width: 1, height: 1, depth: 1))
            inputTex.replace(region: region2D, mipmapLevel: 0, withBytes: &px, bytesPerRow: 16)

            var tier: Int32 = 1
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
            encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            encoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            var out = SIMD4<Float>(repeating: 0)
            dstTex.getBytes(&out, bytesPerRow: 16, from: region2D, mipmapLevel: 0)
            return finishSDRSignal(SIMD3(out.x, out.y, out.z))
        }

        let maxRev: Float = 1.0 / 876.0
        var prevY: Float = -1
        for code in 64 ... 940 {
            let yCode = Float(code) / 1023.0
            let out = try sampleHLG(SIMD3(repeating: yCode))
            let y = luma709(out)
            if prevY >= 0 {
                XCTAssertLessThanOrEqual(prevY - y, maxRev + 1e-5, "HLG gray reversal")
            }
            prevY = y
        }

        let mid = try sampleHLG(SIMD3(repeating: 0.5))
        let midY = luma709(mid)
        XCTAssertGreaterThanOrEqual(midY, 0.404)
        XCTAssertLessThanOrEqual(midY, 0.415)

        let rays: [SIMD3<Float>] = [
            SIMD3(0.90, 0.92, 1.00),
            SIMD3(1.00, 0.96, 0.88),
            SIMD3(0.78, 0.88, 1.00),
        ]
        for base in rays {
            var prevRayY: Float = -1
            for i in 0 ... 4000 {
                let t = Float(i) / 4000.0
                let gain = 0.55 + 0.45 * t
                let hlg = simd_clamp(base * gain, SIMD3(repeating: 0), SIMD3(repeating: 1))
                let out = try sampleHLG(hlg)
                let y = luma709(out)
                if prevRayY >= 0 {
                    XCTAssertLessThanOrEqual(prevRayY - y, maxRev + 2e-4)
                }
                prevRayY = y
            }
        }
    }
}