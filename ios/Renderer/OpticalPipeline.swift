import Metal

enum M2Pass1Variant: UInt32, Codable, Sendable {
    case foundation = 0, wide32 = 2, wide64 = 3, trilinear = 4, reducedTransfer = 5, centerRead = 6, scalarLTM = 7

    var groupWidth: Int {
        switch self {
        case .wide32: 32
        case .wide64: 64
        default: 16
        }
    }
}

// Shared PSO selection and bindings for live capture and on-device regression.
final class OpticalPipeline {
    private let device: MTLDevice
    private let library: MTLLibrary
    private var states: [Int: MTLComputePipelineState] = [:]
    private static func key(_ tier: CaptureTier, _ mode: PipelineWorkMode, _ topLeft: Bool,
                            _ serious: Bool, _ transfer: Bool) -> Int {
        (((tier.idtMode * 3 + mode.rawValue) * 2 + (topLeft ? 1 : 0)) * 2 + (serious ? 1 : 0)) * 2 + (transfer ? 1 : 0)
    }
    init(device: MTLDevice, library: MTLLibrary) throws {
        self.device = device
        self.library = library
        for tier in CaptureTier.allCases {
            for mode in PipelineWorkMode.allCases {
                for topLeft in [false, true] {
                    for serious in [false, true] {
                        for transfer in [false, true] where !transfer || (tier != .b && mode != .idle1080p) {
                            _ = try state(tier, mode, topLeft, serious, transfer, .foundation)
                        }
                    }
                }
            }
        }
    }

    private func state(_ tier: CaptureTier, _ mode: PipelineWorkMode, _ topLeft: Bool,
                       _ serious: Bool, _ transfer: Bool, _ variant: M2Pass1Variant) throws -> MTLComputePipelineState {
        let key = Int(variant.rawValue) * 100 + Self.key(tier, mode, topLeft, serious, transfer)
        if let state = states[key] { return state }
        let constants = MTLFunctionConstantValues()
        var base = UInt32(tier.idtMode), work = UInt32(mode.rawValue)
        var phase = topLeft, thermal = serious, recording = transfer, profile = variant.rawValue
        constants.setConstantValue(&base, type: .uint, index: 0)
        constants.setConstantValue(&work, type: .uint, index: 1)
        constants.setConstantValue(&phase, type: .bool, index: 3)
        constants.setConstantValue(&thermal, type: .bool, index: 5)
        constants.setConstantValue(&recording, type: .bool, index: 7)
        constants.setConstantValue(&profile, type: .uint, index: 9)
        let fn = try library.makeFunction(name: "pass1MainOptical", constantValues: constants)
        let state = try device.makeComputePipelineState(function: fn)
        guard state.maxTotalThreadsPerThreadgroup >= 256, state.staticThreadgroupMemoryLength == 0 else {
            throw NSError(domain: "M2.Pass1", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Pass1 requires 256 threads and zero threadgroup memory"])
        }
        states[key] = state
        return state
    }

    func encode(command: MTLCommandBuffer, tier: CaptureTier, mode: PipelineWorkMode,
                topLeft: Bool, serious: Bool, recordingTransfer: Bool, uniforms: inout FrameUniforms,
                textures: [MTLTexture?], counters: MTLCounterSampleBuffer? = nil, counterBase: Int = 0,
                variant: M2Pass1Variant = .foundation) throws {
        let descriptor = MTLComputePassDescriptor()
        if let counters {
            descriptor.sampleBufferAttachments[0].sampleBuffer = counters
            descriptor.sampleBufferAttachments[0].startOfEncoderSampleIndex = counterBase
            descriptor.sampleBufferAttachments[0].endOfEncoderSampleIndex = counterBase + 1
        }
        let selected = mode == .idle1080p ? .foundation : variant
        let pso = try state(tier, mode, topLeft, serious, recordingTransfer, selected)
        guard let encoder = command.makeComputeCommandEncoder(descriptor: descriptor) else {
            throw NSError(domain: "M2.Pass1", code: 2, userInfo: [NSLocalizedDescriptionKey: "Pass1 encoding failed"])
        }
        encoder.label = "Pass1.\(mode.label)"
        encoder.setComputePipelineState(pso)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        if selected == .trilinear { encoder.setTexture(textures[2], index: 9) }
        encoder.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        let width = selected.groupWidth, height = 256 / width
        encoder.dispatchThreadgroups(MTLSize(width: mode == .idle1080p ? 120 : (3840 + width - 1) / width,
                                            height: mode == .idle1080p ? 68 : (2160 + height - 1) / height, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
    }
}
