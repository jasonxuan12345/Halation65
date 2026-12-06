import CoreVideo
import Metal
import QuartzCore

struct M2ReplayCase: Encodable, Sendable {
    let name: String
    let paced: Bool
    let rotateSurfaces: Bool
    let cameraActive: Bool
    let arithmeticOnly: Bool
    var rotateInputsOnly: Bool? = nil
    var rotateOutputsOnly: Bool? = nil

    var intervalMS: Double? = nil
    var measuredFrames: Int = 120
    var inlineProbes: Bool = false
    var pass1Copies: Int = 1

    static let expertOffline: [Self] = [
        .init(name: "long_fixed_control", paced: true, rotateSurfaces: false, cameraActive: false, arithmeticOnly: false, intervalMS: 16.666667, measuredFrames: 600),
        .init(name: "long_fixed_probes", paced: true, rotateSurfaces: false, cameraActive: false, arithmeticOnly: false, intervalMS: 16.666667, measuredFrames: 600, inlineProbes: true),
        .init(name: "double_pass1", paced: true, rotateSurfaces: false, cameraActive: false, arithmeticOnly: false, intervalMS: 16.666667, measuredFrames: 600, inlineProbes: true, pass1Copies: 2)
    ] + [3.0, 6.0, 10.0, 13.0, 16.666667].map { (ms: Double) -> Self in
        Self(name: "scan_\(ms)ms", paced: true, rotateSurfaces: false, cameraActive: false, arithmeticOnly: false,
             intervalMS: ms, measuredFrames: 180, inlineProbes: true)
    }
    static let expertCamera: [Self] = [
        .init(name: "camera_fixed_control", paced: true, rotateSurfaces: false, cameraActive: true, arithmeticOnly: false, intervalMS: 16.666667, measuredFrames: 600),
        .init(name: "camera_fixed_probes", paced: true, rotateSurfaces: false, cameraActive: true, arithmeticOnly: false, intervalMS: 16.666667, measuredFrames: 600, inlineProbes: true)
    ]

    static let offline: [Self] = [
        .init(name: "burst_fixed", paced: false, rotateSurfaces: false, cameraActive: false, arithmeticOnly: false),
        .init(name: "paced_fixed", paced: true, rotateSurfaces: false, cameraActive: false, arithmeticOnly: false),
        .init(name: "burst_rotating", paced: false, rotateSurfaces: true, cameraActive: false, arithmeticOnly: false),
        .init(name: "paced_rotating", paced: true, rotateSurfaces: true, cameraActive: false, arithmeticOnly: false),
        .init(name: "paced_rotate_inputs", paced: true, rotateSurfaces: false, cameraActive: false, arithmeticOnly: false, rotateInputsOnly: true),
        .init(name: "paced_rotate_outputs", paced: true, rotateSurfaces: false, cameraActive: false, arithmeticOnly: false, rotateOutputsOnly: true),
        .init(name: "alu_burst", paced: false, rotateSurfaces: false, cameraActive: false, arithmeticOnly: true),
        .init(name: "alu_paced", paced: true, rotateSurfaces: false, cameraActive: false, arithmeticOnly: true)
    ]
    static let withCamera: [Self] = [
        .init(name: "camera_active_paced_fixed", paced: true, rotateSurfaces: false, cameraActive: true, arithmeticOnly: false),
        .init(name: "camera_active_paced_rotating", paced: true, rotateSurfaces: true, cameraActive: true, arithmeticOnly: false),
        .init(name: "camera_active_alu_paced", paced: true, rotateSurfaces: false, cameraActive: true, arithmeticOnly: true)
    ]
}

struct M2ReplaySample: Encodable, Sendable {
    let index: Int
    let commit: Double
    let gpuStart: Double
    let gpuEnd: Double
    let inputSurfaceID: UInt32?
    let outputSurfaceID: UInt32?
    let histogram: Bool
    let probeResult: Float?
    var stageTicks: [String]? = nil
    var gpuSecondsPerTick: Double? = nil
    var inlineProbeResult: Float? = nil

    var gpuMS: Double { (gpuEnd - gpuStart) * 1000 }
}

struct M2ReplayWindow: Encodable {
    let config: M2ReplayCase
    let round: Int
    let thermalStart: String
    let thermalEnd: String
    let gpuMS: TimingDistribution
    let commitIntervalMS: TimingDistribution
    let framesAtOrAbove5MS: Int
    let captureReceivedDelta: Int?
    let samples: [M2ReplaySample]
}

struct M2Pass1OutputCheck: Encodable, Sendable {
    let name: String
    let samples: Int
    let changedY: Int
    let changedUV: Int
    let changedPreview: Int
    let maxYCodeDelta: Double
    let maxUVCodeDelta: Double
    let maxPreviewCodeDelta: UInt32
    let invalidMasterCodes: Int
}

// Created, used, and destroyed on the render queue while the live renderer is paused.
final class M2Pass1Replay {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let inputs: [MappedCameraFrame]
    private let outputs: [MappedCameraFrame]
    private let topLeft: Bool
    private let ring: LutTextureRing
    private let lut: LutTextureRing.Lease
    private let pyramid: MicroPyramidResources
    private let pass0: PyramidPipeline
    private let pass1: OpticalPipeline
    private let display: MTLRenderPipelineState
    private let target: MTLTexture
    private let alu: MTLComputePipelineState
    private var inlineProbes: M2InlineProbes?
    private let counters: MTLCounterSampleBuffer?
    private let clockStart: (cpu: UInt64, gpu: UInt64)
    private let fixturePipeline: MTLComputePipelineState
    private let compare: MTLComputePipelineState
    private let aluResult: MTLBuffer
    private let params = OpticalControlParams.defaults(for: .s)
    private let modulator = OpticalModulator()
    private static let aluThreads = 16_384
    private static let checkSamples = 8_192

    init(device: MTLDevice, queue: MTLCommandQueue, mapper: MetalPipelineBridge,
         source: MappedCameraFrame, ring: LutTextureRing, pyramid: MicroPyramidResources,
         pass0: PyramidPipeline, pass1: OpticalPipeline, pass2: DisplayPipeline) throws {
        guard source.luma.width == 3840, source.luma.height == 2160,
              let library = device.makeDefaultLibrary(),
              let aluFunction = library.makeFunction(name: "m2ProfileALU"),
              let compareFunction = library.makeFunction(name: "m2ProfileCompare"),
              let display = pass2.state(tier: .s, debug: false, assist: false, format: .bgr10a2Unorm),
              let aluResult = device.makeBuffer(length: Self.aluThreads * 4, options: .storageModeShared),
              let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else {
            throw Self.failure("无法初始化 4K 重放")
        }
        let pool = try MockEncodeBufferPool(width: 3840, height: 2160, pixelFormat: CaptureTier.s.pixelFormat)
        let inputs = try (0..<6).map { _ in try pool.acquireFrame(mapper) }
        let outputs = try (0..<6).map { _ in try pool.acquireFrame(mapper) }
        guard Set((inputs + outputs).map(\.ioSurfaceID)).count == 12 else {
            throw Self.failure("重放缓冲表面没有独立分配")
        }
        for frame in inputs {
            for (src, dst) in [(source.luma, frame.luma), (source.chroma, frame.chroma)] {
                let origin = MTLOrigin(x: 0, y: 0, z: 0)
                blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin,
                          sourceSize: MTLSize(width: src.width, height: src.height, depth: 1),
                          to: dst, destinationSlice: 0, destinationLevel: 0, destinationOrigin: origin)
            }
        }
        blit.endEncoding()
        _ = try Self.submit(command)
        withExtendedLifetime(source) {}
        self.clockStart = device.sampleTimestamps()
        if device.supportsCounterSampling(.atStageBoundary),
           let set = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) {
            let d = MTLCounterSampleBufferDescriptor()
            d.counterSet = set; d.storageMode = .shared; d.sampleCount = 16
            self.counters = try device.makeCounterSampleBuffer(descriptor: d)
        } else { self.counters = nil }
        self.target = try Self.texture(device, .bgr10a2Unorm, width: 1080, height: 1920, usage: .renderTarget)
        self.alu = try device.makeComputePipelineState(function: aluFunction)
        guard let fixtureFunction = library.makeFunction(name: "m2ProfileFixture") else { throw Self.failure("缺少图像测试 kernel") }
        self.fixturePipeline = try device.makeComputePipelineState(function: fixtureFunction)
        self.compare = try device.makeComputePipelineState(function: compareFunction)
        guard let lut = ring.acquire() else { throw Self.failure("重放缺少 LUT") }
        self.lut = lut
        self.device = device
        self.queue = queue
        self.inputs = inputs
        self.outputs = outputs
        self.topLeft = source.chromaTopLeft
        self.ring = ring
        self.pyramid = pyramid
        self.pass0 = pass0
        self.pass1 = pass1
        self.display = display
        self.aluResult = aluResult
    }

    deinit { ring.release(lut) }

    static func failure(_ message: String) -> NSError {
        NSError(domain: "M2.Pass1Replay", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func texture(_ device: MTLDevice, _ format: MTLPixelFormat, width: Int, height: Int,
                                usage: MTLTextureUsage = [.shaderRead, .shaderWrite]) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = usage
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw failure("重放纹理分配失败") }
        return texture
    }

    static func makePrivateMaster(_ device: MTLDevice) throws -> (MTLTexture, MTLTexture) {
        (try texture(device, .r16Unorm, width: 3840, height: 2160),
         try texture(device, .rg16Unorm, width: 1920, height: 1080))
    }

    private func command() throws -> MTLCommandBuffer {
        guard let command = queue.makeCommandBuffer() else { throw Self.failure("重放命令分配失败") }
        return command
    }

    private static func submit(_ command: MTLCommandBuffer) throws -> Double {
        let commit = CACurrentMediaTime()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed, command.gpuStartTime.isFinite, command.gpuEndTime.isFinite,
              command.gpuStartTime > 0, command.gpuEndTime > command.gpuStartTime else {
            throw failure(command.error?.localizedDescription ?? "重放 GPU 时间戳无效")
        }
        return commit
    }

    private func uniforms(_ index: Int) -> FrameUniforms {
        modulator.makeUniforms(tier: .s, topLeftChroma: topLeft, params: params,
            rotationQuadrants: 1, histSlot: 0, frameSeq: UInt32(index), debugViewMode: 0)
    }

    private func encodePass1(_ cmd: MTLCommandBuffer, source: MappedCameraFrame,
                             output: (MTLTexture, MTLTexture), preview: MTLTexture, uniforms: inout FrameUniforms,
                             variant: M2Pass1Variant = .foundation, oneTap: Bool = false,
                             transfer: Bool = true, counters: MTLCounterSampleBuffer? = nil, counterBase: Int = 2) throws {
        try pass1.encode(command: cmd, tier: .s, mode: .recDualOut, topLeft: topLeft,
            serious: oneTap, recordingTransfer: transfer, uniforms: &uniforms,
            textures: [source.luma, source.chroma, lut.texture, pyramid.texPyr0B, pyramid.texPyr0C,
                       pyramid.texBlueNoise, preview, output.0, output.1], counters: counters, counterBase: counterBase, variant: variant)
    }

    func measure(_ config: M2ReplayCase, number: Int) throws -> M2ReplaySample {
        if config.inlineProbes && inlineProbes == nil { inlineProbes = try M2InlineProbes(device: device, queue: queue) }
        let cmd = try command()
        let sampleBuffer = config.inlineProbes ? counters : nil
        let slot = number % inputs.count
        let input = inputs[config.rotateSurfaces || config.rotateInputsOnly == true ? slot : 0]
        let output = outputs[config.rotateSurfaces || config.rotateOutputsOnly == true ? slot : 0]
        let histogram = !config.arithmeticOnly && number % 4 == 0
        if config.arithmeticOnly {
            guard let encoder = cmd.makeComputeCommandEncoder() else { throw Self.failure("ALU 探针编码失败") }
            var seed = UInt32(number)
            encoder.setComputePipelineState(alu)
            encoder.setBuffer(aluResult, offset: 0, index: 0)
            encoder.setBytes(&seed, length: 4, index: 1)
            encoder.dispatchThreads(MTLSize(width: Self.aluThreads, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
            encoder.endEncoding()
        } else {
            var u = uniforms(number)
            try pass0.encode(command: cmd, luma: input.luma, uniforms: &u, mode: CaptureTier.s.idtMode,
                             histogram: histogram, slot: 0, counters: sampleBuffer, counterBase: 0)
            if config.inlineProbes {
                try inlineProbes?.encode(cmd, bandwidthOnly: false, slot: 0, sequence: UInt32(number), counters: sampleBuffer, base: 6)
            }
            try encodePass1(cmd, source: input, output: (output.luma, output.chroma),
                            preview: pyramid.texPreview1080p, uniforms: &u, counters: sampleBuffer)
            if config.pass1Copies == 2 {
                try encodePass1(cmd, source: input, output: (output.luma, output.chroma),
                    preview: pyramid.texPreview1080p, uniforms: &u, counters: sampleBuffer, counterBase: 10)
            }
            if config.inlineProbes {
                try inlineProbes?.encode(cmd, bandwidthOnly: true, slot: 0, sequence: UInt32(number), counters: sampleBuffer, base: 8)
            }
            let descriptor = MTLRenderPassDescriptor()
            if let sampleBuffer {
                let a = descriptor.sampleBufferAttachments[0]!
                a.sampleBuffer = sampleBuffer
                a.startOfVertexSampleIndex = 4; a.endOfVertexSampleIndex = MTLCounterDontSample
                a.startOfFragmentSampleIndex = MTLCounterDontSample; a.endOfFragmentSampleIndex = 5
            }
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].loadAction = .dontCare
            descriptor.colorAttachments[0].storeAction = .store
            guard let encoder = cmd.makeRenderCommandEncoder(descriptor: descriptor) else { throw Self.failure("重放预览编码失败") }
            encoder.setRenderPipelineState(display)
            encoder.setFragmentTexture(pyramid.texPreview1080p, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<FrameUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        let commit = try Self.submit(cmd)
        let probe = config.arithmeticOnly ? aluResult.contents().load(as: Float.self) : nil
        if let probe, !probe.isFinite { throw Self.failure("ALU 探针输出无效") }
        let clock = device.sampleTimestamps()
        let scale = PyramidDiagnosticMath.millisecondsPerTick(cpuStart: clockStart.cpu, cpuEnd: clock.cpu,
            gpuStart: clockStart.gpu, gpuEnd: clock.gpu).map { $0 / 1000 }
        return M2ReplaySample(index: number, commit: commit, gpuStart: cmd.gpuStartTime, gpuEnd: cmd.gpuEndTime,
            inputSurfaceID: config.arithmeticOnly ? nil : input.ioSurfaceID,
            outputSurfaceID: config.arithmeticOnly ? nil : output.ioSurfaceID, histogram: histogram, probeResult: probe,
            stageTicks: M2InlineProbes.ticks(sampleBuffer, range: 0..<(config.pass1Copies == 2 ? 12 : 10)),
            gpuSecondsPerTick: scale, inlineProbeResult: config.inlineProbes ? inlineProbes?.result(slot: 0) : nil)
    }

    func checkOutput(_ config: M2LiveGPUCase) throws -> M2Pass1OutputCheck {
        let baseline = outputs[0], alternate = outputs[1], source = inputs[config.fixture == nil || config.fixture == 0 ? 0 : 1]
        let output = config.privateMaster == true
            ? try Self.makePrivateMaster(device) : (alternate.luma, alternate.chroma)
        let preview = try Self.texture(device, .bgr10a2Unorm, width: 1920, height: 1080)
        let cmd = try command()
        if let fixture = config.fixture, fixture > 0 {
            guard let e = cmd.makeComputeCommandEncoder() else { throw Self.failure("测试图像编码失败") }
            e.setComputePipelineState(fixturePipeline)
            e.setTexture(source.luma, index: 0); e.setTexture(source.chroma, index: 1)
            var kind = UInt32(fixture)
            e.setBytes(&kind, length: 4, index: 0)
            e.dispatchThreads(MTLSize(width: 3840, height: 2160, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            e.endEncoding()
        }
        var u = uniforms(0)
        try pass0.encode(command: cmd, luma: source.luma, uniforms: &u, mode: CaptureTier.s.idtMode, histogram: false, slot: 0)
        try encodePass1(cmd, source: source, output: (baseline.luma, baseline.chroma),
                        preview: pyramid.texPreview1080p, uniforms: &u)
        try encodePass1(cmd, source: source, output: output, preview: preview, uniforms: &u,
                        variant: config.variant ?? .foundation, oneTap: config.oneTap ?? false,
                        transfer: config.recordingTransfer)
        guard let result = device.makeBuffer(length: Self.checkSamples * MemoryLayout<SIMD4<UInt32>>.stride, options: .storageModeShared),
              let encoder = cmd.makeComputeCommandEncoder() else { throw Self.failure("输出比对资源分配失败") }
        encoder.setComputePipelineState(compare)
        for (i, tex) in [baseline.luma, baseline.chroma, pyramid.texPreview1080p, output.0, output.1, preview].enumerated() {
            encoder.setTexture(tex, index: i)
        }
        encoder.setBuffer(result, offset: 0, index: 0)
        encoder.dispatchThreads(MTLSize(width: Self.checkSamples, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
        encoder.endEncoding()
        _ = try Self.submit(cmd)
        let comparisons = result.contents().bindMemory(to: SIMD4<UInt32>.self, capacity: Self.checkSamples)
        var counts = SIMD4<Int>(repeating: 0)
        var maximum = SIMD3<UInt32>(repeating: 0)
        for i in 0..<Self.checkSamples {
            let value = comparisons[i]
            for channel in 0..<4 where value[channel] != 0 { counts[channel] += 1 }
            for channel in 0..<3 { maximum[channel] = max(maximum[channel], value[channel]) }
        }
        return M2Pass1OutputCheck(name: config.name + "_fixture" + String(config.fixture ?? 0), samples: Self.checkSamples, changedY: counts.x,
            changedUV: counts.y, changedPreview: counts.z, maxYCodeDelta: Double(maximum.x) / 64,
            maxUVCodeDelta: Double(maximum.y) / 64, maxPreviewCodeDelta: maximum.z, invalidMasterCodes: counts.w)
    }
}
