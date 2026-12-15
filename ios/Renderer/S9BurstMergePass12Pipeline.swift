import Foundation
import Metal

struct S9BurstLumaSharpnessProbeBatch: @unchecked Sendable {
    let commandBuffer: MTLCommandBuffer
    private let scoreBuffer: MTLBuffer
    let validCount: Int

    init(commandBuffer: MTLCommandBuffer, scoreBuffer: MTLBuffer, validCount: Int) {
        self.commandBuffer = commandBuffer
        self.scoreBuffer = scoreBuffer
        self.validCount = validCount
    }

    func readScoresAfterGPUCompletion() -> [Float] {
        var scores = [Float](repeating: 0, count: validCount)
        let base = scoreBuffer.contents().assumingMemoryBound(to: Float.self)
        for i in 0..<validCount {
            scores[i] = base[i]
        }
        return scores
    }

    func waitForScores() -> [Float] {
        commandBuffer.waitUntilCompleted()
        return readScoresAfterGPUCompletion()
    }
}

final class S9BurstMergePass12Pipeline: @unchecked Sendable {
    private let device: MTLDevice
    private let pipelineState: MTLComputePipelineState
    private let sharpnessPipelineState: MTLComputePipelineState?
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
        if let sharpFn = library.makeFunction(name: "s9BurstLumaSharpnessProbe") {
            sharpnessPipelineState = try device.makeComputePipelineState(function: sharpFn)
        } else {
            sharpnessPipelineState = nil
        }
    }

    func enqueueLumaSharpnessProbeBatch(
        slots: [BurstTextureSlot],
        validCount: Int,
        commandQueue: MTLCommandQueue,
        onCompleted: ((S9BurstLumaSharpnessProbeBatch) -> Void)? = nil
    ) -> S9BurstLumaSharpnessProbeBatch? {
        guard let sharpnessPipelineState, validCount > 0,
              let scoreBuffer = device.makeBuffer(
                length: MemoryLayout<Float>.stride * validCount,
                options: .storageModeShared),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        encoder.label = "halation65.s9BurstLumaSharpnessProbe.batch"
        encoder.setComputePipelineState(sharpnessPipelineState)
        for i in 0..<validCount {
            encoder.setTexture(slots[i].lumaTex, index: 0)
            var grid: UInt32 = 12
            encoder.setBytes(&grid, length: MemoryLayout<UInt32>.stride, index: 1)
            let offset = i * MemoryLayout<Float>.stride
            encoder.setBuffer(scoreBuffer, offset: offset, index: 0)
            encoder.dispatchThreads(
                MTLSize(width: 1, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        }
        encoder.endEncoding()
        let batch = S9BurstLumaSharpnessProbeBatch(
            commandBuffer: commandBuffer,
            scoreBuffer: scoreBuffer,
            validCount: validCount)
        if let onCompleted {
            commandBuffer.addCompletedHandler { _ in onCompleted(batch) }
        }
        commandBuffer.commit()
        return batch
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
        let block = 16
        let threadgroup = MTLSize(width: block, height: block, depth: 1)
        encoder.dispatchThreadgroups(
            MTLSize(
                width: (width + block - 1) / block,
                height: (height + block - 1) / block,
                depth: 1),
            threadsPerThreadgroup: threadgroup)
        encoder.endEncoding()
        return dstTex
    }
}