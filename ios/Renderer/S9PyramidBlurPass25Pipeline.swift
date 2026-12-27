import Foundation
import Metal

struct S9Pass25PyramidOutputs: @unchecked Sendable {
    let fineLumaTex: MTLTexture
    let mediumAndHalationTex: MTLTexture
    let halationWideTex: MTLTexture
    let sourceWidth: Int
    let sourceHeight: Int
}

private struct S9SeparableBlurParams {
    var sigma: Float
    var radius: Int32
}

final class S9PyramidBlurPass25Pipeline: @unchecked Sendable {
    static let fineSigmaPixels: Float = 1.5
    static let fineRadiusPixels: Int32 = 4
    static let mediumSigmaQuarterPixels: Float = 2.5
    static let mediumRadiusQuarterPixels: Int32 = 6
    static let halationWideSigmaEighthPixels: Float = 3.0
    static let halationWideRadiusEighthPixels: Int32 = 7

    private let device: MTLDevice
    private let extractPSO: MTLComputePipelineState
    private let downsampleQuarterPSO: MTLComputePipelineState
    private let downsampleHalfPSO: MTLComputePipelineState
    private let blurHPSO: MTLComputePipelineState
    private let blurVPSO: MTLComputePipelineState
    private let lock = NSLock()

    private var cachedWidth: Int = 0
    private var cachedHeight: Int = 0
    private var fullLumaTex: MTLTexture?
    private var fineTempTex: MTLTexture?
    private var fineLumaTex: MTLTexture?
    private var quarterSeedTex: MTLTexture?
    private var quarterTempTex: MTLTexture?
    private var mediumAndHalationTex: MTLTexture?
    private var eighthSeedTex: MTLTexture?
    private var eighthTempTex: MTLTexture?
    private var halationWideTex: MTLTexture?

    init(device: MTLDevice, library: MTLLibrary) throws {
        self.device = device
        extractPSO = try Self.makePSO(device: device, library: library, name: "s9Pass25ExtractLumaAndHighlight")
        downsampleQuarterPSO = try Self.makePSO(device: device, library: library, name: "s9Pass25DownsampleQuarterSeed")
        downsampleHalfPSO = try Self.makePSO(device: device, library: library, name: "s9Pass25DownsampleHalf")
        blurHPSO = try Self.makePSO(device: device, library: library, name: "s9Pass25SeparableBlurH")
        blurVPSO = try Self.makePSO(device: device, library: library, name: "s9Pass25SeparableBlurV")
    }

    @discardableResult
    func encode(
        croppedLinearTex: MTLTexture,
        halationThreshold: Float = 0.85,
        commandBuffer: MTLCommandBuffer
    ) throws -> S9Pass25PyramidOutputs {
        let width = croppedLinearTex.width
        let height = croppedLinearTex.height
        let textures = try acquireTextures(width: width, height: height)

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw S9DualPathError.textureAllocationFailed
        }

        encoder.label = "halation65.s9Pass25ExtractLuma"
        encoder.setComputePipelineState(extractPSO)
        encoder.setTexture(croppedLinearTex, index: 0)
        encoder.setTexture(textures.fullLuma, index: 1)
        var threshold = halationThreshold
        encoder.setBytes(&threshold, length: MemoryLayout<Float>.stride, index: 0)
        dispatch(encoder: encoder, pso: extractPSO, width: width, height: height)

        try encodeSeparableBlur(
            encoder: encoder,
            src: textures.fullLuma,
            temp: textures.fineTemp,
            dst: textures.fineLuma,
            sigma: Self.fineSigmaPixels,
            radius: Self.fineRadiusPixels)

        encoder.setComputePipelineState(downsampleQuarterPSO)
        encoder.setTexture(croppedLinearTex, index: 0)
        encoder.setTexture(textures.quarterSeed, index: 1)
        encoder.setBytes(&threshold, length: MemoryLayout<Float>.stride, index: 0)
        let quarterW = textures.quarterSeed.width
        let quarterH = textures.quarterSeed.height
        dispatch(encoder: encoder, pso: downsampleQuarterPSO, width: quarterW, height: quarterH)

        try encodeSeparableBlur(
            encoder: encoder,
            src: textures.quarterSeed,
            temp: textures.quarterTemp,
            dst: textures.mediumAndHalation,
            sigma: Self.mediumSigmaQuarterPixels,
            radius: Self.mediumRadiusQuarterPixels)

        encoder.setComputePipelineState(downsampleHalfPSO)
        encoder.setTexture(textures.mediumAndHalation, index: 0)
        encoder.setTexture(textures.eighthSeed, index: 1)
        let eighthW = textures.eighthSeed.width
        let eighthH = textures.eighthSeed.height
        dispatch(encoder: encoder, pso: downsampleHalfPSO, width: eighthW, height: eighthH)

        try encodeSeparableBlur(
            encoder: encoder,
            src: textures.eighthSeed,
            temp: textures.eighthTemp,
            dst: textures.halationWide,
            sigma: Self.halationWideSigmaEighthPixels,
            radius: Self.halationWideRadiusEighthPixels)

        encoder.endEncoding()

        return S9Pass25PyramidOutputs(
            fineLumaTex: textures.fineLuma,
            mediumAndHalationTex: textures.mediumAndHalation,
            halationWideTex: textures.halationWide,
            sourceWidth: width,
            sourceHeight: height)
    }

    private struct Pass25Textures {
        let fullLuma: MTLTexture
        let fineTemp: MTLTexture
        let fineLuma: MTLTexture
        let quarterSeed: MTLTexture
        let quarterTemp: MTLTexture
        let mediumAndHalation: MTLTexture
        let eighthSeed: MTLTexture
        let eighthTemp: MTLTexture
        let halationWide: MTLTexture
    }

    private func acquireTextures(width: Int, height: Int) throws -> Pass25Textures {
        lock.lock()
        defer { lock.unlock() }
        if cachedWidth != width || cachedHeight != height {
            let quarterW = (width + 3) / 4
            let quarterH = (height + 3) / 4
            let eighthW = (quarterW + 1) / 2
            let eighthH = (quarterH + 1) / 2
            fullLumaTex = try makeTexture(format: .r16Float, width: width, height: height)
            fineTempTex = try makeTexture(format: .r16Float, width: width, height: height)
            fineLumaTex = try makeTexture(format: .r16Float, width: width, height: height)
            quarterSeedTex = try makeTexture(format: .rg16Float, width: quarterW, height: quarterH)
            quarterTempTex = try makeTexture(format: .rg16Float, width: quarterW, height: quarterH)
            mediumAndHalationTex = try makeTexture(format: .rg16Float, width: quarterW, height: quarterH)
            eighthSeedTex = try makeTexture(format: .rg16Float, width: eighthW, height: eighthH)
            eighthTempTex = try makeTexture(format: .rg16Float, width: eighthW, height: eighthH)
            halationWideTex = try makeTexture(format: .rg16Float, width: eighthW, height: eighthH)
            cachedWidth = width
            cachedHeight = height
        }
        return Pass25Textures(
            fullLuma: fullLumaTex!,
            fineTemp: fineTempTex!,
            fineLuma: fineLumaTex!,
            quarterSeed: quarterSeedTex!,
            quarterTemp: quarterTempTex!,
            mediumAndHalation: mediumAndHalationTex!,
            eighthSeed: eighthSeedTex!,
            eighthTemp: eighthTempTex!,
            halationWide: halationWideTex!)
    }

    private func encodeSeparableBlur(
        encoder: MTLComputeCommandEncoder,
        src: MTLTexture,
        temp: MTLTexture,
        dst: MTLTexture,
        sigma: Float,
        radius: Int32
    ) throws {
        var params = S9SeparableBlurParams(sigma: sigma, radius: radius)
        let width = dst.width
        let height = dst.height

        encoder.setComputePipelineState(blurHPSO)
        encoder.setTexture(src, index: 0)
        encoder.setTexture(temp, index: 1)
        encoder.setBytes(&params, length: MemoryLayout<S9SeparableBlurParams>.stride, index: 0)
        dispatch(encoder: encoder, pso: blurHPSO, width: width, height: height)

        encoder.setComputePipelineState(blurVPSO)
        encoder.setTexture(temp, index: 0)
        encoder.setTexture(dst, index: 1)
        encoder.setBytes(&params, length: MemoryLayout<S9SeparableBlurParams>.stride, index: 0)
        dispatch(encoder: encoder, pso: blurVPSO, width: width, height: height)
    }

    private func dispatch(
        encoder: MTLComputeCommandEncoder,
        pso: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let threads = MTLSize(width: width, height: height, depth: 1)
        let tgWidth = min(pso.threadExecutionWidth, width)
        let tgHeight = max(1, pso.maxTotalThreadsPerThreadgroup / tgWidth)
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
    }

    private func makeTexture(format: MTLPixelFormat, width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw S9DualPathError.textureAllocationFailed
        }
        return texture
    }

    private static func makePSO(device: MTLDevice, library: MTLLibrary, name: String) throws -> MTLComputePipelineState {
        guard let function = library.makeFunction(name: name) else {
            throw S9DualPathError.textureAllocationFailed
        }
        return try device.makeComputePipelineState(function: function)
    }
}