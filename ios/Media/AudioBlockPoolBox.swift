import CoreMedia

// One allocation at construction; every occupied CMBlockBuffer retains this
// owner independently, including buffers which outlive capture/recording.
final class AudioBlockPoolBox {
    let limiter: OpaquePointer
    private let simulateCreationFailure: Bool
    init(simulateCreationFailure: Bool = false) throws {
        guard let p = H65AudioLimiterCreate(48_000, false) else { throw AudioPoolError.allocation }
        limiter = p; self.simulateCreationFailure = simulateCreationFailure
    }
    deinit { H65AudioLimiterRelease(limiter) }
    enum AudioPoolError: Error { case allocation }
    var fallbackCount: UInt64 { H65AudioLimiterFallbackCount(limiter) }
    var freeMask: UInt32 { H65AudioBlockFreeMask(limiter) }

    func makeBlock(bytes: Int, block: UnsafeMutablePointer<CMBlockBuffer?>,
                   data: UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> OSStatus {
        guard bytes > 0 else { return kCMBlockBufferBadLengthParameterErr }
        let slot = bytes <= Int(H65AudioBlockBytes) ? H65AudioBlockAcquire(limiter) : -1
        if slot >= 0, let memory = H65AudioBlockData(limiter, slot) {
            let retained = Unmanaged.passRetained(self).toOpaque()
            var source = CMBlockBufferCustomBlockSource(version: 0, AllocateBlock: nil,
                FreeBlock: audioPoolFreeBlock, refCon: retained)
            let status: OSStatus
            if simulateCreationFailure { status = kCMBlockBufferBadLengthParameterErr }
            else {
                status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
                    memoryBlock: memory, blockLength: bytes, blockAllocator: kCFAllocatorNull,
                    customBlockSource: &source, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: block)
            }
            if status != noErr {
                H65AudioBlockReturn(limiter, slot)
                Unmanaged<AudioBlockPoolBox>.fromOpaque(retained).release()
            } else { data.pointee = memory }
            return status
        }
        // Exceptional payload allocation only. CoreMedia metadata wrappers are
        // separate from the steady-state zero-payload-allocation contract.
        H65AudioLimiterCountFallback(limiter)
        let status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
            memoryBlock: nil, blockLength: bytes, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: bytes,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: block)
        guard status == noErr, let buffer = block.pointee else { return status }
        var pointer: UnsafeMutablePointer<Int8>?
        let mapped = CMBlockBufferGetDataPointer(buffer, atOffset: 0, lengthAtOffsetOut: nil,
            totalLengthOut: nil, dataPointerOut: &pointer)
        data.pointee = pointer.map(UnsafeMutableRawPointer.init)
        return mapped
    }
}

private let audioPoolFreeBlock: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer, Int) -> Void = { refcon, memory, _ in
    guard let refcon else { return }
    let owner = Unmanaged<AudioBlockPoolBox>.fromOpaque(refcon)
    let box = owner.takeUnretainedValue()
    H65AudioBlockReturn(box.limiter, H65AudioBlockSlotForPointer(box.limiter, memory))
    owner.release() // Return the slot BEFORE releasing its Swift owner.
}

let audioPoolFactory: H65AudioBlockFactory = { owner, bytes, block, data in
    guard let owner else { return kCMBlockBufferBadPointerParameterErr }
    var buffer: CMBlockBuffer?
    let status = Unmanaged<AudioBlockPoolBox>.fromOpaque(owner).takeUnretainedValue()
        .makeBlock(bytes: bytes, block: &buffer, data: data)
    block.pointee = buffer.map { Unmanaged.passRetained($0) }
    return status
}
let audioPoolReleaseOwner: H65AudioPoolOwnerRelease = { owner in
    if let owner { Unmanaged<AudioBlockPoolBox>.fromOpaque(owner).release() }
}
