import Metal

// One encoding path shared by live capture and the Step 3 reference/benchmark.
final class PyramidPipeline {
    private let a: [MTLComputePipelineState]
    private let b: MTLComputePipelineState
    private let c: MTLComputePipelineState
    private let spot: [MTLComputePipelineState]
    private let awbGrid: [MTLComputePipelineState]
    private let chromaTnr: [MTLComputePipelineState]
    let resources: MicroPyramidResources
    let strategy: PyramidHistogramStrategy
    var plainThreadgroupBytes: [Int] { stride(from: 0, to: 6, by: 2).map { a[$0].staticThreadgroupMemoryLength } }
    var histogramThreadgroupBytes: [Int] { stride(from: 1, to: 6, by: 2).map { a[$0].staticThreadgroupMemoryLength } }
    var plainThreadExecutionWidth: [Int] { stride(from: 0, to: 6, by: 2).map { a[$0].threadExecutionWidth } }
    var plainMaxTotalThreads: [Int] { stride(from: 0, to: 6, by: 2).map { a[$0].maxTotalThreadsPerThreadgroup } }
    var histogramThreadExecutionWidth: [Int] { stride(from: 1, to: 6, by: 2).map { a[$0].threadExecutionWidth } }
    var histogramMaxTotalThreads: [Int] { stride(from: 1, to: 6, by: 2).map { a[$0].maxTotalThreadsPerThreadgroup } }

    init(device: MTLDevice, library: MTLLibrary, resources: MicroPyramidResources,
         strategy: PyramidHistogramStrategy = .coopGather1Bank) throws {
        self.resources = resources
        self.strategy = strategy
        var pipelines: [MTLComputePipelineState] = []
        for mode in UInt32(0)...2 {
            for histogram in [false, true] {
                let values = MTLFunctionConstantValues()
                var modeValue = mode, flag = histogram
                values.setConstantValue(&modeValue, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
                values.setConstantValue(&flag, type: .bool, index: Int(kFC_EnableHistogram.rawValue))
                let name = histogram ? "pass0APyramidAndHistCoopGather1Bank" : "pass0APyramid"
                let function = try library.makeFunction(name: name, constantValues: values)
                let pso = try device.makeComputePipelineState(function: function)
                guard pso.maxTotalThreadsPerThreadgroup >= 256,
                      histogram || pso.staticThreadgroupMemoryLength == 0 else { throw Self.failure("Pass0A PSO 契约不符") }
                pipelines.append(pso)
            }
        }
        a = pipelines
        spot = try (UInt32(0)...2).map { mode in
            let values = MTLFunctionConstantValues()
            var modeValue = mode
            values.setConstantValue(&modeValue, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
            return try device.makeComputePipelineState(function: library.makeFunction(name: "pass0MeterROI", constantValues: values))
        }
        awbGrid = try (UInt32(0)...2).map { mode in
            let values = MTLFunctionConstantValues()
            var modeValue = mode
            values.setConstantValue(&modeValue, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
            return try device.makeComputePipelineState(function: library.makeFunction(name: "pass0AwbGrid", constantValues: values))
        }
        guard let bf = library.makeFunction(name: "pass0BDownsample"),
              let cf = library.makeFunction(name: "pass0CHalationBlur") else { throw Self.failure("缺少 Pass0B/C") }
        b = try device.makeComputePipelineState(function: bf)
        c = try device.makeComputePipelineState(function: cf)
        chromaTnr = try (UInt32(0)...2).map { mode in
            let values = MTLFunctionConstantValues()
            var modeValue = mode
            values.setConstantValue(&modeValue, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
            return try device.makeComputePipelineState(
                function: library.makeFunction(name: "pass0DChromaTNR", constantValues: values))
        }
    }

    func encodeChromaTNR(command: MTLCommandBuffer, luma: MTLTexture, chroma: MTLTexture,
                         uniforms: inout FrameUniforms, mode: Int) throws {
        precondition((0..<3).contains(mode))
        guard let encoder = command.makeComputeCommandEncoder() else { throw Self.failure("ChromaTNR 编码失败") }
        encoder.label = "Pass0D.ChromaTNR"
        encoder.setComputePipelineState(chromaTnr[mode])
        encoder.setTexture(luma, index: 0)
        encoder.setTexture(chroma, index: 1)
        encoder.setTexture(resources.texChromaHistPrev, index: 2)
        encoder.setTexture(resources.texChromaHistCurr, index: 3)
        encoder.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        let w = MicroPyramidResources.chromaHistWidth
        let h = MicroPyramidResources.chromaHistHeight
        encoder.dispatchThreadgroups(
            MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
    }

    func encode(command: MTLCommandBuffer, luma: MTLTexture, uniforms: inout FrameUniforms,
                mode: Int, histogram: Bool, slot: Int,
                meteringPoint: AEMeteringPoint? = nil,
                chroma: MTLTexture? = nil, awbGrid encodeAwbGrid: Bool = false,
                cropRectUV: SIMD4<Float> = SIMD4<Float>(0, 0, 1, 1),
                counters: MTLCounterSampleBuffer? = nil, counterBase: Int = 0,
                diagnosticCounters: MTLCounterSampleBuffer? = nil) throws {
        precondition((0..<3).contains(mode) && (0..<3).contains(slot))
        precondition(luma.width > 0 && luma.height > 0
            && luma.width.isMultiple(of: 2) && luma.height.isMultiple(of: 2))
        if histogram {
            let descriptor = MTLBlitPassDescriptor()
            if let diagnosticCounters {
                let attachment = descriptor.sampleBufferAttachments[0]!
                attachment.sampleBuffer = diagnosticCounters
                attachment.startOfEncoderSampleIndex = 0
                attachment.endOfEncoderSampleIndex = 1
            }
            guard let clear = command.makeBlitCommandEncoder(descriptor: descriptor) else { throw Self.failure("直方图清零编码失败") }
            clear.fill(buffer: resources.histRingBuffers[slot], range: 0..<1024, value: 0)
            if meteringPoint != nil { clear.fill(buffer: resources.spotHistRingBuffers[slot], range: 0..<1024, value: 0) }
            clear.endEncoding()
        }
        let pso = [a[mode * 2 + (histogram ? 1 : 0)], b, c]
        for stage in 0..<3 {
            let descriptor = MTLComputePassDescriptor()
            if let counters, stage != 1 {
                let attachment = descriptor.sampleBufferAttachments[0]!
                attachment.sampleBuffer = counters
                attachment.startOfEncoderSampleIndex = stage == 0 ? counterBase : MTLCounterDontSample
                attachment.endOfEncoderSampleIndex = stage == 2 ? counterBase + 1 : MTLCounterDontSample
            }
            if let diagnosticCounters {
                let attachment = descriptor.sampleBufferAttachments[0]!
                attachment.sampleBuffer = diagnosticCounters
                attachment.startOfEncoderSampleIndex = 2 + stage * 2
                attachment.endOfEncoderSampleIndex = 3 + stage * 2
            }
            guard let encoder = command.makeComputeCommandEncoder(descriptor: descriptor) else { throw Self.failure("Pass0 编码失败") }
            encoder.label = ["Pass0A.coop_gather_1bank", "Pass0B", "Pass0C"][stage]
            encoder.setComputePipelineState(pso[stage])
            encoder.setTexture([luma, resources.texPyr0A, resources.texPyr0B][stage], index: 0)
            encoder.setTexture([resources.texPyr0A, resources.texPyr0B, resources.texPyr0C][stage], index: 1)
            if stage == 0 {
                encoder.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
                if histogram {
                    encoder.setBuffer(resources.histRingBuffers[slot], offset: 0, index: 1)
                    var crop = cropRectUV
                    encoder.setBytes(&crop, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
                }
            }
            let groupWidth = stage == 0 ? max(40, (luma.width + 95) / 96) : [40, 20, 10][stage]
            let groupHeight = stage == 0 ? max(23, (luma.height + 95) / 96) : [23, 12, 6][stage]
            encoder.dispatchThreadgroups(MTLSize(width: groupWidth, height: groupHeight, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            encoder.endEncoding()
        }
        if histogram, let meteringPoint {
            guard let encoder = command.makeComputeCommandEncoder() else { throw Self.failure("ROI encoder unavailable") }
            // One float4 (16 bytes/alignment 16) matches Metal buffer(0).
            var roi = SIMD4<Float>(Float(meteringPoint.x), Float(meteringPoint.y), 0.08, 0)
            encoder.label = "Pass0 ROI metering"
            encoder.setComputePipelineState(spot[mode])
            encoder.setTexture(luma, index: 0)
            encoder.setBytes(&roi, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setBuffer(resources.spotHistRingBuffers[slot], offset: 0, index: 1)
            encoder.dispatchThreadgroups(MTLSize(width: 4, height: 4, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            encoder.endEncoding()
        }
        if encodeAwbGrid, let chroma {
            guard let encoder = command.makeComputeCommandEncoder() else { throw Self.failure("AWB grid encoder unavailable") }
            encoder.label = "Pass0 AWB grid"
            encoder.setComputePipelineState(awbGrid[mode])
            encoder.setTexture(luma, index: 0)
            encoder.setTexture(chroma, index: 1)
            encoder.setBuffer(resources.awbGridRingBuffers[slot], offset: 0, index: 0)
            var crop = cropRectUV
            encoder.setBytes(&crop, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            encoder.dispatchThreadgroups(MTLSize(width: 2, height: 2, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            encoder.endEncoding()
        }
    }

    private static func failure(_ description: String) -> NSError {
        NSError(domain: "Halation65.Pass0", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
    }
}
