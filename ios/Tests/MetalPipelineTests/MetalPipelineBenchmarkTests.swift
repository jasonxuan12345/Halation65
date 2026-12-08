import XCTest
import Metal
@testable import Halation65M0

final class MetalPipelineBenchmarkTests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testFullRecipeBridgeAndMalformedInput() throws {
        let bridge = LutEngineBridge()
        XCTAssertEqual(bridge.loadCubes(base:M2StressFixtures.baseCube,look:M2StressFixtures.lookCube),0)
        func checksum(_ recipe: H65ColorRecipe) -> UInt32 {
            let slot = bridge.reserveWriteSlot()
            XCTAssertGreaterThanOrEqual(slot,0)
            guard slot >= 0 else { return 0 }
            let status = bridge.bake(slot:slot,recipe:recipe)
            XCTAssertEqual(status,0)
            guard status == 0 else { bridge.cancelWrite(); return 0 }
            let value = bridge.checksum(forSlot:slot)
            bridge.publishSlot(slot)
            return value
        }
        var recipe = LutEngineBridge.defaultRecipe(mode:2)
        let original = checksum(recipe)
        recipe.lookOpacity = 0
        XCTAssertNotEqual(checksum(recipe),original,"Look opacity must reach the core")
        recipe = LutEngineBridge.defaultRecipe(mode:2); recipe.baseOpacity = 0
        XCTAssertNotEqual(checksum(recipe),original,"Base opacity must reach the core")
        recipe = LutEngineBridge.defaultRecipe(mode:2); recipe.whiteBalanceGM = 0.4
        XCTAssertNotEqual(checksum(recipe),original,"Second WB axis must reach the core")
        let slot = bridge.reserveWriteSlot()
        recipe.whiteBalanceAB = .nan
        XCTAssertEqual(bridge.bake(slot:slot,recipe:recipe),-1)
        bridge.cancelWrite()
        XCTAssertNotEqual(bridge.loadCubes(base:Data("bad".utf8),look:M2StressFixtures.lookCube),0)
        recipe = LutEngineBridge.defaultRecipe(mode:2)
        XCTAssertEqual(checksum(recipe),original,"Failed parse must preserve the previously installed pair")
    }

    func testProductionPass0AndMockDualPlaneCorrectness() throws {
        let gpu = try device()
        let pass0 = try M2Step3Validation(device:gpu,progress:{ _ in }).run()
        XCTAssertTrue(pass0.correctnessPassed)
        XCTAssertEqual(pass0.cases.count,18)
        let pass1 = try M2Step4Validation(device:gpu,progress:{ _ in }).run()
        XCTAssertTrue(pass1.passed)
        XCTAssertEqual(pass1.cases.count,3)
    }

    func testProductionPass2CorrectnessAndBenchmarkEvidence() throws {
        let result = try M2Step5Validation.run(device:device())
        XCTAssertTrue(result.passed)
        XCTAssertEqual(result.cases.count,432)
        XCTAssertTrue(result.dither.passed)
        let attachment = XCTAttachment(data:try JSONEncoder().encode(result),uniformTypeIdentifier:"public.json")
        attachment.name = "Pass2 production GPU numerical and isolated command timing"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSDRRecordingMatchesPass2ForEveryInputTierAndOutputDepth() throws {
        let gpu = try device()
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let library = try XCTUnwrap(gpu.makeDefaultLibrary())
        let optical = try OpticalPipeline(device: gpu, library: library)
        let display = try DisplayPipeline(device: gpu, library: library)
        func texture(_ format: MTLPixelFormat, _ size: Int, render: Bool = false) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size, height: size, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = render ? [.renderTarget, .shaderRead] : [.shaderRead, .shaderWrite]
            return try XCTUnwrap(gpu.makeTexture(descriptor: descriptor))
        }
        let lutDescriptor = MTLTextureDescriptor()
        lutDescriptor.textureType = .type3D; lutDescriptor.pixelFormat = .rgba16Float
        lutDescriptor.width = 33; lutDescriptor.height = 33; lutDescriptor.depth = 33
        lutDescriptor.storageMode = .shared; lutDescriptor.usage = .shaderRead
        let lut = try XCTUnwrap(gpu.makeTexture(descriptor: lutDescriptor))
        let preview = try texture(.rgba16Float, 32)
        let pyramid = try texture(.rgba16Float, 1)
        let noise = try texture(.r16Float, 1)
        var half = Float16(0.5)
        noise.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &half, bytesPerRow: 2)
        var zero = SIMD4<Float16>(repeating: 0)
        pyramid.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 8)
        let target = try texture(.bgr10a2Unorm, 32, render: true)
        for tier in CaptureTier.allCases {
            let inputY = try texture(tier == .b ? .r8Unorm : .r16Unorm, 32)
            let inputUV = try texture(tier == .b ? .rg8Unorm : .rg16Unorm, 16)
            for (texture, channels) in [(inputY, 1), (inputUV, 2)] {
                if tier == .b {
                    let bytes = [UInt8](repeating: 128, count: texture.width * texture.height * channels)
                    bytes.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, texture.width, texture.height),
                        mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: texture.width * channels) }
                } else {
                    let words = [UInt16](repeating: 512 << 6, count: texture.width * texture.height * channels)
                    words.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, texture.width, texture.height),
                        mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: texture.width * channels * 2) }
                }
            }
            // A constant LUT isolates output transfer from camera IDT and optics.
            var params = OpticalControlParams.defaults(for: tier)
            params.desharpStrength = 0; params.invLtmStrength = 0; params.halationStrength = 0
            params.vignetteStrength = 0; params.grainSigma = 0
            for eightBit in [false, true] {
                let outY = try texture(eightBit ? .r8Unorm : .r16Unorm, 32)
                let outUV = try texture(eightBit ? .rg8Unorm : .rg16Unorm, 16)
                let codes: [Float] = [0, 0.02, 0.18, 0.409, 0.5, 0.85, 0.95, 1]
                for code in codes {
                    let nodes = [SIMD4<Float16>](repeating: SIMD4(Float16(code), Float16(code), Float16(code), 1), count: 35937)
                    nodes.withUnsafeBytes { lut.replace(region: MTLRegionMake3D(0, 0, 0, 33, 33, 33), mipmapLevel: 0,
                        slice: 0, withBytes: $0.baseAddress!, bytesPerRow: 33 * 8, bytesPerImage: 33 * 33 * 8) }
                    var uniforms = OpticalModulator().makeUniforms(tier: tier, topLeftChroma: false, params: params,
                        rotationQuadrants: 0, histSlot: 0, frameSeq: 0, debugViewMode: 0, sourceWidth: 32, sourceHeight: 32)
                    uniforms.maxEdrHeadroom = 1
                    let command = try XCTUnwrap(queue.makeCommandBuffer())
                    let textures: [MTLTexture?] = [inputY, inputUV, lut, pyramid, pyramid, noise, preview, outY, outUV]
                    try optical.encode(command: command, tier: tier, mode: .idle1080p, topLeft: false, serious: false,
                        recordingTransfer: false, uniforms: &uniforms, textures: textures)
                    try optical.encode(command: command, tier: tier, mode: .recNoPreviewWrite, topLeft: false, serious: false,
                        recordingTransfer: true, uniforms: &uniforms, textures: textures)
                    let descriptor = MTLRenderPassDescriptor()
                    descriptor.colorAttachments[0].texture = target
                    descriptor.colorAttachments[0].loadAction = .dontCare; descriptor.colorAttachments[0].storeAction = .store
                    let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: descriptor))
                    encoder.setRenderPipelineState(try XCTUnwrap(display.state(tier: tier, debug: false, assist: false, format: target.pixelFormat)))
                    encoder.setFragmentTexture(preview, index: 0)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
                    XCTAssertEqual(command.status, .completed)
                    var pixel: UInt32 = 0
                    target.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(8, 8, 1, 1), mipmapLevel: 0)
                    let displayed = Float((pixel >> 20) & 1023) / 1023
                    var packed: UInt16 = 0
                    outY.getBytes(&packed, bytesPerRow: eightBit ? 1 : 2, from: MTLRegionMake2D(8, 8, 1, 1), mipmapLevel: 0)
                    let recorded = eightBit ? (Float(packed & 255) - 16) / 219 : (Float(packed >> 6) - 64) / 876
                    XCTAssertEqual(recorded, displayed, accuracy: eightBit ? 0.003 : 0.0015,
                        "tier=\(tier) eightBit=\(eightBit) code=\(code)")
                }
            }
        }
    }

    func testStrictPass2CommandBudgetWhenExplicitlyRequested() throws {
        guard ProcessInfo.processInfo.environment["H65_STRICT_GPU_GATES"] == "1" else {
            throw XCTSkip("Enable H65_STRICT_GPU_GATES=1 on the target device; pending gates must not be silently waived")
        }
        let result = try M2Step5Validation.run(device:device())
        for benchmark in result.benchmarks {
            XCTAssertEqual(benchmark.commandMS.samples,120)
            XCTAssertLessThan(benchmark.commandMS.max,0.25,"Strict Step5 command interval proxy; exclusive GPU execution still requires Trace")
        }
    }

    func testAutomatedSuccessCannotCloseExternalExitGates() {
        var facts = M2SuiteFacts()
        facts.complete = true; facts.routesCompleted = 3; facts.syntheticPassed = true
        facts.completedFrames = 10_000; facts.auditedFrames = 100
        facts.switches = 50; facts.successfulWakes = 50; facts.stressRoutes = 3
        XCTAssertTrue(M2ExitGatePolicy.automatedChecksPassed(facts))
        XCTAssertFalse(M2ExitGatePolicy.evaluate(facts).allSatisfy { $0.status == .passed })
        facts.encodeViolations = 1
        XCTAssertFalse(M2ExitGatePolicy.automatedChecksPassed(facts))
        XCTAssertEqual(M2ExitGatePolicy.evaluate(facts)[2].status,.failed)
    }
}
