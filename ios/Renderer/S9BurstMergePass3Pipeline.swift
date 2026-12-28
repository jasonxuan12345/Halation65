import Foundation
import Metal

private struct S9MergedPass3Params {
    var microContrastAmount: Float
    var halationStrength: Float
    var mistStrength: Float
    var halationDampRate: Float
    var shadowLiftParam: Float
    var vignetteStrength: Float
    var vignetteAspect: Float
    var retainedWarmMired: Float
    var isoGate: Float
}

final class S9BurstMergePass3Pipeline: @unchecked Sendable {
    static let defaultMicroContrastAmount: Float = 0.22
    static let defaultHalationDampRate: Float = 6.0

    private let device: MTLDevice
    private let pipelineState: MTLComputePipelineState
    private let diffusionPyramid: OpticalDiffusionPyramidPipeline
    private let lock = NSLock()
    private var gradedCroppedTexture: MTLTexture?
    private var cachedWidth: Int = 0
    private var cachedHeight: Int = 0

    init(device: MTLDevice, library: MTLLibrary) throws {
        self.device = device
        guard let function = library.makeFunction(name: "s9MergedPass3ColorFinish") else {
            throw S9DualPathError.textureAllocationFailed
        }
        pipelineState = try device.makeComputePipelineState(function: function)
        diffusionPyramid = try OpticalDiffusionPyramidPipeline(device: device, library: library)
    }

    func acquireGradedCroppedTexture(width: Int, height: Int) throws -> MTLTexture {
        lock.lock()
        defer { lock.unlock() }
        if let texture = gradedCroppedTexture, cachedWidth == width, cachedHeight == height {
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
        gradedCroppedTexture = texture
        cachedWidth = width
        cachedHeight = height
        return texture
    }

    @discardableResult
    func encode(
        croppedLinearTex: MTLTexture,
        pyramidOutputs: S9Pass25PyramidOutputs,
        nativeLumixCubeLUT: MTLTexture,
        microContrastAmount: Float = S9BurstMergePass3Pipeline.defaultMicroContrastAmount,
        halationStrength: Float = 0.0,
        mistStrength: Float = 0.0,
        halationDampRate: Float = S9BurstMergePass3Pipeline.defaultHalationDampRate,
        shadowLiftParam: Float = 0.0,
        vignetteStrength: Float = 0.0,
        vignetteAspect: Float = 1.0,
        retainedWarmMired: Float = 0.0,
        isoGate: Float = 0.0,
        opticalFilters: OpticalFilterUniforms = OpticalFilterUniforms(),
        lensOptics: LensOpticsUniforms = LensOpticsUniforms(),
        commandBuffer: MTLCommandBuffer
    ) throws -> MTLTexture {
        let dstTex = try acquireGradedCroppedTexture(
            width: croppedLinearTex.width,
            height: croppedLinearTex.height)

        let diffusionOut = try diffusionPyramid.encodeS9Linear(
            croppedLinearTex: croppedLinearTex,
            opticalFilters: opticalFilters,
            lensOptics: lensOptics,
            vignetteStrength: vignetteStrength,
            vignetteAspect: vignetteAspect,
            commandBuffer: commandBuffer)

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw S9DualPathError.textureAllocationFailed
        }
        encoder.label = "halation65.s9MergedPass3ColorFinish"
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(croppedLinearTex, index: 0)
        encoder.setTexture(pyramidOutputs.fineLumaTex, index: 1)
        encoder.setTexture(pyramidOutputs.mediumAndHalationTex, index: 2)
        encoder.setTexture(pyramidOutputs.halationWideTex, index: 3)
        encoder.setTexture(nativeLumixCubeLUT, index: 4)
        encoder.setTexture(dstTex, index: 5)
        encoder.setTexture(diffusionOut.halo, index: 6)
        encoder.setTexture(diffusionOut.veil, index: 7)
        encoder.setTexture(diffusionOut.streak, index: 8)

        var params = S9MergedPass3Params(
            microContrastAmount: microContrastAmount,
            halationStrength: halationStrength,
            mistStrength: mistStrength,
            halationDampRate: halationDampRate,
            shadowLiftParam: shadowLiftParam,
            vignetteStrength: vignetteStrength,
            vignetteAspect: vignetteAspect,
            retainedWarmMired: retainedWarmMired,
            isoGate: isoGate)
        encoder.setBytes(&params, length: MemoryLayout<S9MergedPass3Params>.stride, index: 0)
        var filters = opticalFilters
        encoder.setBytes(&filters, length: MemoryLayout<OpticalFilterUniforms>.stride, index: 1)
        var lens = lensOptics
        encoder.setBytes(&lens, length: MemoryLayout<LensOpticsUniforms>.stride, index: 2)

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