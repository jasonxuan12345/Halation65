import Metal

// One encoding path shared by live capture and the Step 3 reference/benchmark.
final class PyramidPipeline {
    private let a: [MTLComputePipelineState]
    private let b: MTLComputePipelineState
    private let c: MTLComputePipelineState
    let resources: MicroPyramidResources
    let strategy: PyramidHistogramStrategy
    var plainThreadgroupBytes: [Int] { stride(from: 0, to: 6, by: 2).map { a[$0].staticThreadgroupMemoryLength } }
    var histogramThreadgroupBytes: [Int] { stride(from: 1, to: 6, by: 2).map { a[$0].staticThreadgroupMemoryLength } }
    var plainThreadExecutionWidth: [Int] { stride(from: 0, to: 6, by: 2).map { a[$0].threadExecutionWidth } }
    var plainMaxTotalThreads: [Int] { stride(from: 0, to: 6, by: 2).map { a[$0].maxTotalThreadsPerThreadgroup } }
    var histogramThreadExecutionWidth: [Int] { stride(from: 1, to: 6, by: 2).map { a[$0].threadExecutionWidth } }
    var histogramMaxTotalThreads: [Int] { stride(from: 1, to: 6, by: 2).map { a[$0].maxTotalThreadsPerThreadgroup } }

    init(device: MTLDevice, library: MTLLibrary, resources: MicroPyramidResources,
         strategy: PyramidHistogramStrategy = .baseline) throws {
        self.resources = resources
        self.strategy = strategy
        var pipelines: [MTLComputePipelineState] = []
        for mode in UInt32(0)...2 {
            for histogram in [false, true] {
                let values = MTLFunctionConstantValues()
                var modeValue = mode, flag = histogram
                values.setConstantValue(&modeValue, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
                values.setConstantValue(&flag, type: .bool, index: Int(kFC_EnableHistogram.rawValue))
                if histogram {
                    var strategyValue: UInt32 = strategy == .cooperative ? 3 : 0
                    values.setConstantValue(&strategyValue, type: .uint, index: Int(kFC_HistogramStrategy.rawValue))
                }
                let name: String
                if !histogram { name = "pass0APyramid" }
                else {
                    switch strategy {
                    case .baseline, .cooperative: name = "pass0APyramidAndHist"
                    case .orig873: name = "pass0APyramidAndHistOrig873"
                    case .coopGather1Bank: name = "pass0APyramidAndHistCoopGather1Bank"
                    case .coopGather4Bank: name = "pass0APyramidAndHistCoopGather4Bank"
                    case .splitConcurrentHist: name = "pass0HistOnlyCoopGather1Bank"
                    }
                }
                let function = try library.makeFunction(name: name, constantValues: values)
                let pso = try device.makeComputePipelineState(function: function)
                guard pso.maxTotalThreadsPerThreadgroup >= 256,
                      histogram || pso.staticThreadgroupMemoryLength == 0 else { throw Self.failure("Pass0A PSO 契约不符") }
                pipelines.append(pso)
            }
        }
        a = pipelines
        guard let bf = library.makeFunction(name: "pass0BDownsample"),
              let cf = library.makeFunction(name: "pass0CHalationBlur") else { throw Self.failure("缺少 Pass0B/C") }
        b = try device.makeComputePipelineState(function: bf)
        c = try device.makeComputePipelineState(function: cf)
    }

    func encode(command: MTLCommandBuffer, luma: MTLTexture, uniforms: inout FrameUniforms,
                mode: Int, histogram: Bool, slot: Int,
                counters: MTLCounterSampleBuffer? = nil, counterBase: Int = 0,
                diagnosticCounters: MTLCounterSampleBuffer? = nil,
                histOnlyStandalone: Bool = false, serialSplit: Bool = false) throws {
        precondition((0..<3).contains(mode) && (0..<3).contains(slot))
        precondition(luma.width == 3840 && luma.height == 2160)
        precondition(!histOnlyStandalone || (strategy == .splitConcurrentHist && histogram))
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
            clear.endEncoding()
        }
        let pso = [a[mode * 2 + (histogram ? 1 : 0)], b, c]
        for stage in 0..<(histOnlyStandalone ? 1 : 3) {
            let descriptor = MTLComputePassDescriptor()
            let split = stage == 0 && histogram && strategy == .splitConcurrentHist
            if split && !histOnlyStandalone && !serialSplit { descriptor.dispatchType = .concurrent }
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
            encoder.label = split ? (histOnlyStandalone ? "Pass0HistOnly" : "Pass0A_plain_and_HistOnly") : ["Pass0A", "Pass0B", "Pass0C"][stage]
            if split && !histOnlyStandalone {
                encoder.setComputePipelineState(a[mode * 2])
                encoder.setTexture(luma, index: 0)
                encoder.setTexture(resources.texPyr0A, index: 1)
                encoder.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
                encoder.dispatchThreadgroups(MTLSize(width: 40, height: 23, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            }
            encoder.setComputePipelineState(pso[stage])
            encoder.setTexture([luma, resources.texPyr0A, resources.texPyr0B][stage], index: 0)
            if split {
                encoder.setBuffer(resources.histRingBuffers[slot], offset: 0, index: 0)
            } else {
                encoder.setTexture([resources.texPyr0A, resources.texPyr0B, resources.texPyr0C][stage], index: 1)
            }
            if stage == 0 && !split {
                encoder.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
                if histogram { encoder.setBuffer(resources.histRingBuffers[slot], offset: 0, index: 1) }
            }
            encoder.dispatchThreadgroups(MTLSize(width: [40, 20, 10][stage], height: [23, 12, 6][stage], depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            encoder.endEncoding()
        }
    }

    private static func failure(_ description: String) -> NSError {
        NSError(domain: "Halation65.Pass0", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
    }
}
