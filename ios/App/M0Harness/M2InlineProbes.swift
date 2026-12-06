import Metal

// A diagnostic load, with three independent in-flight slots owned by the renderer.
// Bandwidth windows cycle through four 16 MiB regions of each 64 MiB buffer.
// Cache residency and GPU frequency are inferred hypotheses, never reported as counters.
final class M2InlineProbes {
    private let alu: MTLComputePipelineState
    private let bandwidth: MTLComputePipelineState
    private let arithmetic: [MTLBuffer]
    private let source: MTLBuffer
    private let destination: MTLBuffer
    static let bytesPerWindow = 16 * 1024 * 1024

    init(device: MTLDevice, queue: MTLCommandQueue) throws {
        guard let library = device.makeDefaultLibrary(),
              let af = library.makeFunction(name: "m2ProfileALULong"),
              let bf = library.makeFunction(name: "m2ProfileBandwidth"),
              let src = device.makeBuffer(length: 4 * Self.bytesPerWindow, options: .storageModePrivate),
              let dst = device.makeBuffer(length: 4 * Self.bytesPerWindow, options: .storageModePrivate),
              let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else {
            throw M2Pass1Replay.failure("同命令探针分配失败")
        }
        alu = try device.makeComputePipelineState(function: af)
        bandwidth = try device.makeComputePipelineState(function: bf)
        arithmetic = try (0..<3).map { _ in
            guard let b = device.makeBuffer(length: 16_384 * 4, options: .storageModeShared) else {
                throw M2Pass1Replay.failure("探针结果分配失败")
            }
            return b
        }
        source = src; destination = dst
        blit.fill(buffer: src, range: 0..<src.length, value: 0x5a)
        blit.fill(buffer: dst, range: 0..<dst.length, value: 0)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { throw M2Pass1Replay.failure("探针初始化失败") }
    }

    func encode(_ command: MTLCommandBuffer, bandwidthOnly: Bool, slot: Int, sequence: UInt32,
                counters: MTLCounterSampleBuffer?, base: Int) throws {
        let descriptor = MTLComputePassDescriptor()
        if let counters {
            let a = descriptor.sampleBufferAttachments[0]!
            a.sampleBuffer = counters
            a.startOfEncoderSampleIndex = base
            a.endOfEncoderSampleIndex = base + 1
        }
        guard let encoder = command.makeComputeCommandEncoder(descriptor: descriptor) else {
            throw M2Pass1Replay.failure("同命令探针编码失败")
        }
        encoder.label = bandwidthOnly ? "M2.Bandwidth16MiB" : "M2.ALU576"
        encoder.setComputePipelineState(bandwidthOnly ? bandwidth : alu)
        var seed = sequence
        var offset = UInt32(Int(sequence % 4) * Self.bytesPerWindow / 16)
        if bandwidthOnly {
            encoder.setBuffer(source, offset: 0, index: 0)
            encoder.setBuffer(destination, offset: 0, index: 1)
            encoder.setBytes(&offset, length: 4, index: 2)
        } else {
            encoder.setBuffer(arithmetic[slot], offset: 0, index: 0)
            encoder.setBytes(&seed, length: 4, index: 1)
        }
        encoder.dispatchThreads(MTLSize(width: bandwidthOnly ? Self.bytesPerWindow / 16 : 16_384, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
        encoder.endEncoding()
    }

    func result(slot: Int) -> Float { arithmetic[slot].contents().load(as: Float.self) }

    static func ticks(_ counters: MTLCounterSampleBuffer?, range: Range<Int>) -> [String]? {
        guard let counters, let data = try? counters.resolveCounterRange(range) else { return nil }
        return data.withUnsafeBytes { raw in
            raw.bindMemory(to: MTLCounterResultTimestamp.self).map { String($0.timestamp) }
        }
    }
}
