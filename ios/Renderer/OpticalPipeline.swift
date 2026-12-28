import Metal

// Shared PSO selection and bindings for live capture and on-device regression.
final class OpticalPipeline {
    private let diffusionPyramid: OpticalDiffusionPyramidPipeline
    private var states: [Int: MTLComputePipelineState] = [:]
    private static func key(_ tier: CaptureTier, _ mode: PipelineWorkMode, _ topLeft: Bool,
                            _ serious: Bool, _ transfer: Bool, _ left: Bool, _ eightBit: Bool,
                            _ photoPreviewP3: Bool = false, _ s9VLog: Bool = false) -> Int {
        ((((((((tier.idtMode * 3 + mode.rawValue) * 2 + (topLeft ? 1 : 0)) * 2 + (serious ? 1 : 0)) * 2 + (transfer ? 1 : 0)) * 2 + (left ? 1 : 0)) * 2 + (eightBit ? 1 : 0)) * 2 + (photoPreviewP3 ? 1 : 0)) * 2 + (s9VLog ? 1 : 0))
    }
    init(device: MTLDevice, library: MTLLibrary) throws {
        diffusionPyramid = try OpticalDiffusionPyramidPipeline(device: device, library: library)
        for tier in CaptureTier.allCases {
            for mode in PipelineWorkMode.allCases {
                for topLeft in [false, true] {
                    for serious in [false, true] {
                        for transfer in [false, true] where !transfer || mode != .idle1080p {
                          for left in [false, true] where !left || mode != .idle1080p {
                           for eightBit in mode == .idle1080p ? [tier == .b] : [false, true] {
                            for s9VLog in (tier == .b ? [false] : [false, true]) {
                            let constants = MTLFunctionConstantValues()
                            var base = UInt32(tier.idtMode), work = UInt32(mode.rawValue)
                            var phase = topLeft, thermal = serious, recording = transfer
                            constants.setConstantValue(&base, type: .uint, index: 0)
                            constants.setConstantValue(&work, type: .uint, index: 1)
                            constants.setConstantValue(&phase, type: .bool, index: 3)
                            constants.setConstantValue(&thermal, type: .bool, index: 5)
                            constants.setConstantValue(&recording, type: .bool, index: 7)
                            var outputLeft = left
                            constants.setConstantValue(&outputLeft, type: .bool, index: 9)
                            var output8 = eightBit
                            constants.setConstantValue(&output8, type: .bool, index: 10)
                            var s9 = s9VLog
                            constants.setConstantValue(&s9, type: .bool, index: Int(kFC_S9VLogRealtimeLut.rawValue))
                            let fn = try library.makeFunction(name: "pass1MainOptical", constantValues: constants)
                            let pso = try device.makeComputePipelineState(function: fn)
                            guard pso.maxTotalThreadsPerThreadgroup >= 256,
                                  pso.staticThreadgroupMemoryLength == (left ? 1024 : 0) else {
                                throw NSError(domain: "M3.Pass1", code: 1, userInfo: [NSLocalizedDescriptionKey: "Pass1 requires 256 threads, Center 0 bytes / Left 1024 bytes shared memory"])
                            }
                            states[Self.key(tier, mode, topLeft, serious, transfer, left, eightBit, false, s9VLog)] = pso
                            if mode == .idle1080p && tier == .b && eightBit && !transfer && !left {
                                let photoConstants = MTLFunctionConstantValues()
                                photoConstants.setConstantValue(&base, type: .uint, index: 0)
                                photoConstants.setConstantValue(&work, type: .uint, index: 1)
                                photoConstants.setConstantValue(&phase, type: .bool, index: 3)
                                photoConstants.setConstantValue(&thermal, type: .bool, index: 5)
                                photoConstants.setConstantValue(&recording, type: .bool, index: 7)
                                photoConstants.setConstantValue(&outputLeft, type: .bool, index: 9)
                                photoConstants.setConstantValue(&output8, type: .bool, index: 10)
                                var photoPreview = true
                                photoConstants.setConstantValue(&photoPreview, type: .bool, index: Int(kFC_IsPhotoPreviewP3.rawValue))
                                let photoFn = try library.makeFunction(name: "pass1MainOptical", constantValues: photoConstants)
                                let photoPSO = try device.makeComputePipelineState(function: photoFn)
                                guard photoPSO.maxTotalThreadsPerThreadgroup >= 256,
                                      photoPSO.staticThreadgroupMemoryLength == 0 else {
                                    throw NSError(domain: "M3.Pass1", code: 1, userInfo: [NSLocalizedDescriptionKey: "Pass1 requires 256 threads, Center 0 bytes / Left 1024 bytes shared memory"])
                                }
                                states[Self.key(tier, mode, topLeft, serious, transfer, left, eightBit, true)] = photoPSO
                            }
                            }
                           }
                          }
                        }
                    }
                }
            }
        }
    }
    func encode(command: MTLCommandBuffer, tier: CaptureTier, mode: PipelineWorkMode,
                topLeft: Bool, serious: Bool, recordingTransfer: Bool, uniforms: inout FrameUniforms,
                textures: [MTLTexture?], counters: MTLCounterSampleBuffer? = nil, counterBase: Int = 0,
                outputChromaLeft: Bool = false, isPhotoPreviewP3: Bool = false,
                useS9VLogLut: Bool = false, vLogLut: MTLTexture? = nil,
                filmGrainTexture: MTLTexture? = nil,
                lutGrainTexture: MTLTexture? = nil,
                chromaTnrTexture: MTLTexture? = nil,
                opticalFilters: OpticalFilterUniforms = OpticalFilterUniforms(),
                lensOptics: LensOpticsUniforms = LensOpticsUniforms()) throws {
        var outW = 1920, outH = 1080
        if mode != .idle1080p {
            guard textures.count >= 9, let luma = textures[7], let chroma = textures[8],
                  (luma.pixelFormat == .r8Unorm && chroma.pixelFormat == .rg8Unorm) ||
                  (luma.pixelFormat == .r16Unorm && chroma.pixelFormat == .rg16Unorm) else {
                throw NSError(domain: "M3.Pass1.DestinationFormat", code: 3)
            }
            outW = luma.width
            outH = luma.height
        }
        let descriptor = MTLComputePassDescriptor()
        if let counters {
            descriptor.sampleBufferAttachments[0].sampleBuffer = counters
            descriptor.sampleBufferAttachments[0].startOfEncoderSampleIndex = counterBase
            descriptor.sampleBufferAttachments[0].endOfEncoderSampleIndex = counterBase + 1
        }
        let eightBit = mode == .idle1080p ? tier == .b : textures[7]?.pixelFormat == .r8Unorm
        let s9VLog = useS9VLogLut && tier != .b && !isPhotoPreviewP3
        guard let pso = states[Self.key(tier, mode, topLeft, serious, recordingTransfer, outputChromaLeft, eightBit, isPhotoPreviewP3, s9VLog)] else {
            throw NSError(domain: "M2.Pass1", code: 2, userInfo: [NSLocalizedDescriptionKey: "Pass1 encoding failed"])
        }
        let diffusionOut = try diffusionPyramid.encodeVideo(
            texCamY: textures[0] ?? diffusionPyramid.dummyBlackTexture,
            texCamUV: textures[1] ?? diffusionPyramid.dummyBlackTexture,
            uniforms: uniforms,
            opticalFilters: opticalFilters,
            lensOptics: lensOptics,
            baseplateMode: UInt32(tier.idtMode),
            seriousThermal: serious,
            commandBuffer: command)
        guard let encoder = command.makeComputeCommandEncoder(descriptor: descriptor) else {
            throw NSError(domain: "M2.Pass1", code: 2, userInfo: [NSLocalizedDescriptionKey: "Pass1 encoding failed"])
        }

        encoder.label = "Pass1.\(mode.label)"
        encoder.setComputePipelineState(pso)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        encoder.setTexture(diffusionOut.halo, index: 13)
        encoder.setTexture(diffusionOut.veil, index: 14)
        encoder.setTexture(diffusionOut.streak, index: 15)
        encoder.setTexture(s9VLog ? (vLogLut ?? textures[2]) : textures[2], index: 9)
        encoder.setTexture(filmGrainTexture ?? textures[5], index: 10)
        encoder.setTexture(chromaTnrTexture ?? textures[1], index: 11)
        encoder.setTexture(lutGrainTexture ?? filmGrainTexture ?? textures[5], index: 12)
        encoder.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        var filters = opticalFilters
        encoder.setBytes(&filters, length: MemoryLayout<OpticalFilterUniforms>.stride, index: 1)
        var lens = lensOptics
        encoder.setBytes(&lens, length: MemoryLayout<LensOpticsUniforms>.stride, index: 2)
        let dstW = textures.count > 6 ? (textures[6]?.width ?? 1920) : 1920
        let dstH = textures.count > 6 ? (textures[6]?.height ?? 1080) : 1080
        let groups: MTLSize = mode == .idle1080p
            ? MTLSize(width: (dstW + 15) / 16, height: (dstH + 15) / 16, depth: 1)
            : (outputChromaLeft
                ? MTLSize(width: (outW + 29) / 30, height: (outH + 7) / 8, depth: 1)
                : MTLSize(width: (outW + 15) / 16, height: (outH + 15) / 16, depth: 1))
        encoder.dispatchThreadgroups(groups,
                                     threadsPerThreadgroup: MTLSize(width: outputChromaLeft ? 32 : 16, height: outputChromaLeft ? 8 : 16, depth: 1))
        encoder.endEncoding()
    }
}
