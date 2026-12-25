import Foundation
import Metal
import simd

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
        lutGrainTexture: MTLTexture,
        grainStrength: Float = 0.0,
        grainPhaseOffset: SIMD2<Float> = .zero,
        frameSeed: UInt32 = 0,
        useLutBrightnessGrain: Bool = true,
        commandBuffer: MTLCommandBuffer
    ) throws -> MTLTexture {
        try encode(
            gradedCroppedTex: gradedCroppedTex,
            outputWidth: aspect.stillOutputWidth,
            outputHeight: aspect.stillOutputHeight,
            lutGrainTexture: lutGrainTexture,
            grainStrength: grainStrength,
            grainPhaseOffset: grainPhaseOffset,
            frameSeed: frameSeed,
            useLutBrightnessGrain: useLutBrightnessGrain,
            commandBuffer: commandBuffer)
    }

    @discardableResult
    func encode(
        gradedCroppedTex: MTLTexture,
        outputWidth: Int,
        outputHeight: Int,
        lutGrainTexture: MTLTexture,
        grainStrength: Float = 0.0,
        grainPhaseOffset: SIMD2<Float> = .zero,
        frameSeed: UInt32 = 0,
        useLutBrightnessGrain: Bool = true,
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
        encoder.setTexture(lutGrainTexture, index: 2)

        var grain = grainStrength
        var seed = frameSeed
        var phase = grainPhaseOffset
        encoder.setBytes(&grain, length: MemoryLayout<Float>.stride, index: 0)
        encoder.setBytes(&seed, length: MemoryLayout<UInt32>.stride, index: 1)
        encoder.setBytes(&phase, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
        var lutGrainFlag: UInt32 = useLutBrightnessGrain ? 1 : 0
        encoder.setBytes(&lutGrainFlag, length: MemoryLayout<UInt32>.stride, index: 3)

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

    func detachFinalTextureHandoff(_ texture: MTLTexture) {
        lock.lock()
        defer { lock.unlock() }
        guard let cached = finalTexture, cached === texture else { return }
        finalTexture = nil
        cachedWidth = 0
        cachedHeight = 0
    }
}