import CoreVideo
import Foundation
import Metal
import simd

struct BurstTextureSlot: @unchecked Sendable {
    let lumaTex: MTLTexture
    let chromaTex: MTLTexture
    var timestamp: TimeInterval = 0
    var attitudeQuat: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var intrinsics: matrix_float3x3 = matrix_identity_float3x3
}

final class PrivateBurstTextureRingBuffer: @unchecked Sendable {
    static let defaultCapacity: Int = 4
    static let flushIntervalFrames: UInt64 = 30

    var slotCount: Int { slots.count }

    private(set) var totalIngestedFrames: UInt64 = 0
    private(set) var flushCount: UInt64 = 0

    private var slots: [BurstTextureSlot] = []
    private var writeIndex: Int = 0
    private var validCount: Int = 0
    private var frameCounter: UInt64 = 0
    private var freezeUntil: TimeInterval = 0
    private var retainUntilProbeComplete = false
    private let lock = NSLock()

    var isFrozen: Bool {
        lock.lock()
        defer { lock.unlock() }
        if retainUntilProbeComplete {
            return true
        }
        guard freezeUntil > 0 else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        if now >= freezeUntil {
            freezeUntil = 0
            return false
        }
        return true
    }

    func beginSnapshotRetentionForStillCapture() {
        lock.lock()
        retainUntilProbeComplete = true
        lock.unlock()
    }

    func scheduleSnapshotReleaseWhenCommandBufferCompletes(_ commandBuffer: MTLCommandBuffer) {
        commandBuffer.addCompletedHandler { [weak self] _ in
            self?.releaseProbeRetention()
        }
    }

    func releaseProbeRetention() {
        lock.lock()
        defer { lock.unlock() }
        guard retainUntilProbeComplete else { return }
        retainUntilProbeComplete = false
        freezeUntil = 0
    }

    func freezeSlots(for duration: TimeInterval = 0.035) {
        lock.lock()
        freezeUntil = ProcessInfo.processInfo.systemUptime + duration
        lock.unlock()
    }

    func unfreezeSlots() {
        lock.lock()
        freezeUntil = 0
        lock.unlock()
    }
    private let lumaWidth: Int
    private let lumaHeight: Int

    init(device: MTLDevice, width: Int = 3840, height: Int = 2160) {
        lumaWidth = width
        lumaHeight = height

        let lumaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: width, height: height, mipmapped: false)
        lumaDesc.storageMode = .private
        lumaDesc.usage = [.shaderRead]

        let chromaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm, width: width / 2, height: height / 2, mipmapped: false)
        chromaDesc.storageMode = .private
        chromaDesc.usage = [.shaderRead]

        var allocated: [BurstTextureSlot] = []
        allocated.reserveCapacity(Self.defaultCapacity)
        for index in 0..<Self.defaultCapacity {
            guard let luma = device.makeTexture(descriptor: lumaDesc),
                  let chroma = device.makeTexture(descriptor: chromaDesc) else {
                preconditionFailure("PrivateBurstTextureRingBuffer slot \(index) allocation failed")
            }
            luma.label = "burst.luma.\(index)"
            chroma.label = "burst.chroma.\(index)"
            allocated.append(BurstTextureSlot(lumaTex: luma, chromaTex: chroma))
        }
        slots = allocated
    }

    @discardableResult
    func ingestFrame(
        pixelBuffer: CVPixelBuffer,
        textureCache: CVMetalTextureCache,
        commandBuffer: MTLCommandBuffer,
        timestamp: TimeInterval,
        attitudeQuat: simd_quatf,
        intrinsics: matrix_float3x3
    ) -> Bool {
        lock.lock()
        if retainUntilProbeComplete {
            lock.unlock()
            return false
        }
        if freezeUntil > 0 {
            let now = ProcessInfo.processInfo.systemUptime
            if now < freezeUntil {
                lock.unlock()
                return false
            }
            freezeUntil = 0
        }
        lock.unlock()

        var cvLuma: CVMetalTexture?
        var cvChroma: CVMetalTexture?
        let planeW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let planeH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)

        let lumaStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pixelBuffer, nil, .r16Unorm, planeW, planeH, 0, &cvLuma)
        let chromaStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pixelBuffer, nil, .rg16Unorm, planeW / 2, planeH / 2, 1, &cvChroma)

        guard lumaStatus == kCVReturnSuccess, chromaStatus == kCVReturnSuccess,
              let cvLuma, let cvChroma,
              let srcLuma = CVMetalTextureGetTexture(cvLuma),
              let srcChroma = CVMetalTextureGetTexture(cvChroma),
              let blit = commandBuffer.makeBlitCommandEncoder() else {
            return false
        }

        lock.lock()
        let slotIndex = writeIndex
        lock.unlock()

        let dstLuma = slots[slotIndex].lumaTex
        let dstChroma = slots[slotIndex].chromaTex
        guard srcLuma.width == dstLuma.width, srcLuma.height == dstLuma.height,
              srcChroma.width == dstChroma.width, srcChroma.height == dstChroma.height,
              planeW == lumaWidth, planeH == lumaHeight else {
            blit.endEncoding()
            return false
        }

        blit.copy(from: srcLuma, to: dstLuma)
        blit.copy(from: srcChroma, to: dstChroma)
        blit.endEncoding()

        lock.lock()
        slots[slotIndex].timestamp = timestamp
        slots[slotIndex].attitudeQuat = attitudeQuat
        slots[slotIndex].intrinsics = intrinsics
        writeIndex = (writeIndex + 1) % Self.defaultCapacity
        validCount = min(Self.defaultCapacity, validCount + 1)
        frameCounter += 1
        totalIngestedFrames += 1
        let shouldFlush = frameCounter % Self.flushIntervalFrames == 0
        lock.unlock()

        commandBuffer.addCompletedHandler { _ in
            withExtendedLifetime((cvLuma, cvChroma)) {}
            if shouldFlush {
                CVMetalTextureCacheFlush(textureCache, 0)
                self.lock.lock()
                self.flushCount += 1
                self.lock.unlock()
            }
        }
        return true
    }

    @discardableResult
    func ingestMappedFrame(
        luma: MTLTexture,
        chroma: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        timestamp: TimeInterval,
        attitudeQuat: simd_quatf,
        intrinsics: matrix_float3x3
    ) -> Bool {
        lock.lock()
        if retainUntilProbeComplete {
            lock.unlock()
            return false
        }
        if freezeUntil > 0 {
            let now = ProcessInfo.processInfo.systemUptime
            if now < freezeUntil {
                lock.unlock()
                return false
            }
            freezeUntil = 0
        }
        lock.unlock()

        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return false }

        lock.lock()
        let slotIndex = writeIndex
        lock.unlock()

        let dstLuma = slots[slotIndex].lumaTex
        let dstChroma = slots[slotIndex].chromaTex
        guard luma.width == dstLuma.width, luma.height == dstLuma.height,
              chroma.width == dstChroma.width, chroma.height == dstChroma.height,
              luma.width == lumaWidth, luma.height == lumaHeight else {
            blit.endEncoding()
            return false
        }

        blit.copy(from: luma, to: dstLuma)
        blit.copy(from: chroma, to: dstChroma)
        blit.endEncoding()

        lock.lock()
        slots[slotIndex].timestamp = timestamp
        slots[slotIndex].attitudeQuat = attitudeQuat
        slots[slotIndex].intrinsics = intrinsics
        writeIndex = (writeIndex + 1) % Self.defaultCapacity
        validCount = min(Self.defaultCapacity, validCount + 1)
        frameCounter += 1
        totalIngestedFrames += 1
        lock.unlock()
        return true
    }

    func snapshotSlots() -> [BurstTextureSlot] {
        lock.lock()
        defer { lock.unlock() }
        guard validCount > 0 else { return [] }
        var snapshot: [BurstTextureSlot] = []
        snapshot.reserveCapacity(validCount)
        for offset in 0..<validCount {
            let index = (writeIndex - 1 - offset + Self.defaultCapacity * 8) % Self.defaultCapacity
            snapshot.append(slots[index])
        }
        return snapshot
    }

    static func computeHomography(from srcSlot: BurstTextureSlot, to refSlot: BurstTextureSlot) -> matrix_float3x3 {
        let relQuat = refSlot.attitudeQuat * srcSlot.attitudeQuat.inverse
        let rotation = matrix_float3x3(relQuat)
        let k = refSlot.intrinsics
        return k * rotation * k.inverse
    }
}