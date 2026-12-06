import Metal

enum M2Pass1Variant: UInt32, Codable, Sendable {
    case foundation = 0, wide32 = 2, wide64 = 3, trilinear = 4, reducedTransfer = 5, centerRead = 6, scalarLTM = 7
    case tetraTwoSample = 8, packedLUT = 9, packedTwoSample = 10, lut65 = 11
    case sharedDesharp = 12, decodeAfterMean = 13, symmetricTwoTap = 14
    case step4Disabled = 15, step4Branched = 16, step4Curves = 17, packedPyramid = 18, conservative = 19, combined = 20
    case inverseLTMDisabled = 21, halfLuma = 22, halationOnly = 23, vignetteOnly = 24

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
    private var profileTextures: [MTLTexture] = []
    private var profileSource: MTLTexture?
    private var profilePreparation: [String: MTLComputePipelineState] = [:]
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
        guard state.maxTotalThreadsPerThreadgroup >= 256, (variant == .sharedDesharp ? state.staticThreadgroupMemoryLength <= 1024 : state.staticThreadgroupMemoryLength == 0) else {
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
        let extra = try prepareProfile(command, textures: textures, variant: selected)
        guard let encoder = command.makeComputeCommandEncoder(descriptor: descriptor) else {
            throw NSError(domain: "M2.Pass1", code: 2, userInfo: [NSLocalizedDescriptionKey: "Pass1 encoding failed"])
        }
        encoder.label = "Pass1.\(mode.label)"
        encoder.setComputePipelineState(pso)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        if selected == .halfLuma { encoder.setTexture(textures[0], index: 13) }
        if selected == .trilinear || selected == .tetraTwoSample || selected == .combined { encoder.setTexture(textures[2], index: 9) }
        if selected == .packedLUT { encoder.setTexture(extra[0], index: 2) }
        if selected == .packedTwoSample { encoder.setTexture(extra[0], index: 9) }
        if selected == .lut65 { encoder.setTexture(extra[1], index: 9) }
        if selected == .packedPyramid { encoder.setTexture(extra[2], index: 10) }
        if selected == .step4Curves {
            encoder.setTexture(extra[3], index: 11)
            encoder.setTexture(extra[4], index: 12)
        }
        if selected == .sharedDesharp { encoder.setThreadgroupMemoryLength(656, index: 0) }
        encoder.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        let width = selected.groupWidth, height = 256 / width
        encoder.dispatchThreadgroups(MTLSize(width: mode == .idle1080p ? 120 : (3840 + width - 1) / width,
                                            height: mode == .idle1080p ? 68 : (2160 + height - 1) / height, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
    }
    // Diagnostic textures are derived from the currently leased LUT before first use.
    // The diagnostic run freezes LUT publication. Reset after that run.
    func clearProfileTextures() {
        profileTextures.removeAll()
        profileSource = nil
    }

    private func prepareProfile(_ command: MTLCommandBuffer, textures: [MTLTexture?],
                                variant: M2Pass1Variant) throws -> [MTLTexture] {
        guard [.packedLUT, .packedTwoSample, .lut65, .packedPyramid, .step4Curves].contains(variant),
              let source = textures[2] else { return [] }
        func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int, depth: Int = 1) throws -> MTLTexture {
            let d = MTLTextureDescriptor()
            d.textureType = depth == 1 ? .type2D : .type3D
            d.pixelFormat = format; d.width = width; d.height = height; d.depth = depth
            d.storageMode = .private; d.usage = [.shaderRead, .shaderWrite]
            guard let t = device.makeTexture(descriptor: d) else { throw M2Pass1Replay.failure("诊断纹理分配失败") }
            return t
        }
        func encode(_ name: String, _ bindings: [MTLTexture?], _ size: MTLSize) throws {
            if profilePreparation[name] == nil {
                guard let f = library.makeFunction(name: name) else { throw M2Pass1Replay.failure("缺少诊断 kernel") }
                profilePreparation[name] = try device.makeComputePipelineState(function: f)
            }
            guard let pso = profilePreparation[name], let e = command.makeComputeCommandEncoder() else {
                throw M2Pass1Replay.failure("诊断预处理编码失败")
            }
            e.setComputePipelineState(pso)
            for (i, t) in bindings.enumerated() { e.setTexture(t, index: i) }
            e.dispatchThreads(size, threadsPerThreadgroup: MTLSize(width: 8, height: 4, depth: 1))
            e.endEncoding()
        }
        if profileSource !== source || profileTextures.isEmpty {
            profileTextures = [try texture(.rgb10a2Unorm, 33, 33, depth: 33),
                try texture(.rgb10a2Unorm, 65, 65, depth: 65), try texture(.rgba16Float, 320, 180),
                try texture(.r16Float, 512, 1), try texture(.r16Float, 512, 1)]
            try encode("m2ConvertProfileLUT", [source, profileTextures[0]], MTLSize(width: 33, height: 33, depth: 33))
            try encode("m2ConvertProfileLUT", [source, profileTextures[1]], MTLSize(width: 65, height: 65, depth: 65))
            try encode("m2ProfileCurves", [profileTextures[3], profileTextures[4]], MTLSize(width: 512, height: 1, depth: 1))
            profileSource = source
        }
        if variant == .packedPyramid {
            try encode("m2PackPyramid", [textures[3], textures[4], profileTextures[2]], MTLSize(width: 320, height: 180, depth: 1))
        }
        return profileTextures
    }

}
