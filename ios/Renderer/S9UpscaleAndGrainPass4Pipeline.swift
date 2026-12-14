import Foundation
import Metal

final class S9UpscaleAndGrainPass4Pipeline: @unchecked Sendable {
    static let defaultGrainStrength: Float = 0.03

    private let device: MTLDevice
    private let pipelineState: MTLComputePipelineState
    private let lock = NSLock()
    private var finalTexture: MTLTexture?
    private var cachedWidth: Int = 0
    private var cachedHeight: Int = 0

    init(device: MTLDevice, library: MTLLibrary) throws {
        self.device = device
        guard let function = library.makeFunction(name: "pass_final_isotropic_upscale_and_grain") else {
            throw S9DualPathError.textureAllocationFailed
        }
        pipelineState = try device.makeComputePipelineState(function: function)
    }

    func acquireFinalTexture(width: Int, height: Int) throws -> MTLTexture {
        lock.lock()
        defer { lock.unlock() }
        if let texture = finalTexture, cachedWidth == width, cachedHeight == height {
            return texture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw S9DualPathError.textureAllocationFailed
        }
        finalTexture = texture
        cachedWidth = width
        cachedHeight = height
        return texture
    }

    @discardableResult
    func encode(
        gradedCroppedTex: MTLTexture,
        aspect: S9CameraAspect,
        grainStrength: Float = 0.0,
        randomSeed: UInt32 = 0,
        commandBuffer: MTLCommandBuffer
    ) throws -> MTLTexture {
        try encode(
            gradedCroppedTex: gradedCroppedTex,
            outputWidth: aspect.stillOutputWidth,
            outputHeight: aspect.stillOutputHeight,
            grainStrength: grainStrength,
            randomSeed: randomSeed,
            commandBuffer: commandBuffer)
    }

    @discardableResult
    func encode(
        gradedCroppedTex: MTLTexture,
        outputWidth: Int,
        outputHeight: Int,
        grainStrength: Float = 0.0,
        randomSeed: UInt32 = 0,
        commandBuffer: MTLCommandBuffer
    ) throws -> MTLTexture {
        let dstTex = try acquireFinalTexture(width: outputWidth, height: outputHeight)

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw S9DualPathError.textureAllocationFailed
        }
        encoder.label = "halation65.pass_final_isotropic_upscale_and_grain"
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(gradedCroppedTex, index: 0)
        encoder.setTexture(dstTex, index: 1)

        var grain = grainStrength
        var seed = randomSeed
        encoder.setBytes(&grain, length: MemoryLayout<Float>.stride, index: 0)
        encoder.setBytes(&seed, length: MemoryLayout<UInt32>.stride, index: 1)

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