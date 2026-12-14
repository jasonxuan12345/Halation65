import Foundation
import Metal

final class S9BurstMergePass12Pipeline: @unchecked Sendable {
    private let device: MTLDevice
    private let pipelineState: MTLComputePipelineState
    private let lock = NSLock()
    private var croppedTexture: MTLTexture?
    private var cachedWidth: Int = 0
    private var cachedHeight: Int = 0

    init(device: MTLDevice, library: MTLLibrary) throws {
        self.device = device
        guard let function = library.makeFunction(name: "s9MergedPass12BurstFusion") else {
            throw S9DualPathError.textureAllocationFailed
        }
        pipelineState = try device.makeComputePipelineState(function: function)
    }

    func acquireCroppedLinearTexture(for aspect: S9CameraAspect) throws -> MTLTexture {
        lock.lock()
        defer { lock.unlock() }
        let width = aspect.sourceCropWidth
        let height = aspect.sourceCropHeight
        if let texture = croppedTexture, cachedWidth == width, cachedHeight == height {
            return texture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw S9DualPathError.textureAllocationFailed
        }
        croppedTexture = texture
        cachedWidth = width
        cachedHeight = height
        return texture
    }

    @discardableResult
    func encode(
        snapshot: S9FrozenBurstFrameSet,
        uniforms: S9BurstPass12Uniforms,
        commandBuffer: MTLCommandBuffer
    ) throws -> MTLTexture {
        let dstTex = try acquireCroppedLinearTexture(for: snapshot.aspect)
        let slots = snapshot.allSlots
        guard slots.count >= PrivateBurstTextureRingBuffer.defaultCapacity else {
            throw S9DualPathError.noBurstFramesAvailable
        }

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw S9DualPathError.textureAllocationFailed
        }
        encoder.label = "halation65.s9MergedPass12BurstFusion"
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(slots[0].lumaTex, index: 0)
        encoder.setTexture(slots[1].lumaTex, index: 1)
        encoder.setTexture(slots[2].lumaTex, index: 2)
        encoder.setTexture(slots[3].lumaTex, index: 3)
        encoder.setTexture(slots[0].chromaTex, index: 4)
        encoder.setTexture(slots[1].chromaTex, index: 5)
        encoder.setTexture(slots[2].chromaTex, index: 6)
        encoder.setTexture(slots[3].chromaTex, index: 7)
        encoder.setTexture(dstTex, index: 8)

        var uniformsCopy = uniforms
        encoder.setBytes(&uniformsCopy, length: MemoryLayout<S9BurstPass12Uniforms>.stride, index: 0)

        let width = dstTex.width
        let height = dstTex.height
        let threads = MTLSize(width: width, height: height, depth: 1)
        let tgWidth = min(pipelineState.threadExecutionWidth, width)
        let tgHeight = max(1, pipelineState.maxTotalThreadsPerThreadgroup / tgWidth)
        let threadgroup = MTLSize(width: tgWidth, height: tgHeight, depth: 1)
        if h65SupportsNonUniformThreadgroups(device) {
            encoder.dispatchThreads(threads, threadsPerThreadgroup: threadgroup)
        } else {
            encoder.dispatchThreadgroups(
                MTLSize(
                    width: (width + tgWidth - 1) / tgWidth,
                    height: (height + tgHeight - 1) / tgHeight,
                    depth: 1),
                threadsPerThreadgroup: threadgroup)
        }
        encoder.endEncoding()
        return dstTex
    }
}