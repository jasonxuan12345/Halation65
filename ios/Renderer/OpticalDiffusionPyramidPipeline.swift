import Foundation
import Metal

private struct DiffusionPyramidUniforms {
    var level0Size: SIMD2<UInt32> = .zero
    var invLevelSize: SIMD2<Float> = .zero
    var cropOriginUV: SIMD2<Float> = .zero
    var cropSpanUV: SIMD2<Float> = .init(1, 1)
    var diffusionType: UInt32 = 0
    var useKarisH0ToH1: UInt32 = 0
    var baseplateMode: UInt32 = 0
    var vignetteStrength: Float = 0
    var vignetteAspect: Float = 1
    var gateMinUV: SIMD2<Float> = .zero
    var gateMaxUV: SIMD2<Float> = .init(1, 1)
}

private struct AnamorphicStreakUniforms {
    var invLevelSize: SIMD2<Float> = .zero
    var threshold: Float = 0
    var attenuation: Float = 0.94
    var stride: UInt32 = 1
    var applyThreshold: UInt32 = 0
    var vertical: UInt32 = 0
    var pad0: UInt32 = 0
}

final class OpticalDiffusionPyramidPipeline: @unchecked Sendable {
    private let device: MTLDevice
    private let seedVideoPSO: MTLComputePipelineState
    private let seedStillPSO: MTLComputePipelineState
    private let seedS9PSO: MTLComputePipelineState
    private let extractHaloPSO: MTLComputePipelineState
    private let downsamplePSO: MTLComputePipelineState
    private let upsamplePSO: MTLComputePipelineState
    private let composeHaloPSO: MTLComputePipelineState
    private let streakPSO: MTLComputePipelineState
    private let lock = NSLock()

    private var cacheKey: UInt64 = 0
    private var l0: MTLTexture?
    private var l1: MTLTexture?
    private var l2: MTLTexture?
    private var l3: MTLTexture?
    private var l4: MTLTexture?
    private var h0: MTLTexture?
    private var h1: MTLTexture?
    private var h2: MTLTexture?
    private var h3: MTLTexture?
    private var h4: MTLTexture?
    private var outHalo: MTLTexture?
    private var outVeil: MTLTexture?
    private var streakA: MTLTexture?
    private var streakB: MTLTexture?
    let dummyBlackTexture: MTLTexture

    init(device: MTLDevice, library: MTLLibrary) throws {
        self.device = device
        seedVideoPSO = try Self.pso(device, library, "diffusionSeedVideo")
        seedStillPSO = try Self.pso(device, library, "diffusionSeedStill24MP")
        seedS9PSO = try Self.pso(device, library, "diffusionSeedS9Linear")
        extractHaloPSO = try Self.pso(device, library, "diffusionExtractHalo")
        downsamplePSO = try Self.pso(device, library, "diffusionDownsample13Tap")
        upsamplePSO = try Self.pso(device, library, "diffusionUpsampleTent9Tap")
        composeHaloPSO = try Self.pso(device, library, "diffusionComposeHalo")
        streakPSO = try Self.pso(device, library, "lensAnamorphicStreak1D")
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.shaderRead, .shaderWrite]
        guard let dummy = device.makeTexture(descriptor: desc) else {
            throw S9DualPathError.textureAllocationFailed
        }
        dummyBlackTexture = dummy
    }

    private static func pso(_ device: MTLDevice, _ library: MTLLibrary, _ name: String) throws -> MTLComputePipelineState {
        guard let fn = library.makeFunction(name: name) else {
            throw S9DualPathError.textureAllocationFailed
        }
        return try device.makeComputePipelineState(function: fn)
    }

    private static func normalizedSize(
        srcWidth: Int, srcHeight: Int, seriousThermal: Bool
    ) -> (width: Int, height: Int) {
        let shortTarget = seriousThermal ? 135 : 270
        let short = max(32, shortTarget - (shortTarget % 2))
        let aspect = Float(srcWidth) / Float(max(srcHeight, 1))
        let w: Int
        let h: Int
        if aspect >= 1 {
            h = short
            w = max(32, Int(round(Float(short) * aspect)))
        } else {
            w = short
            h = max(32, Int(round(Float(short) / aspect)))
        }
        return (w - w % 2, h - h % 2)
    }

    private func acquireChain(width: Int, height: Int) throws -> (
        l0: MTLTexture, l1: MTLTexture, l2: MTLTexture, l3: MTLTexture, l4: MTLTexture,
        h0: MTLTexture, h1: MTLTexture, h2: MTLTexture, h3: MTLTexture, h4: MTLTexture,
        halo: MTLTexture, veil: MTLTexture, streakA: MTLTexture, streakB: MTLTexture) {
        lock.lock()
        defer { lock.unlock() }
        let key = UInt64(bitPattern: Int64(width)) << 32 | UInt64(bitPattern: Int64(height))
        if cacheKey != key {
            func level(_ w: Int, _ h: Int) throws -> MTLTexture {
                let d = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
                d.storageMode = .private
                d.usage = [.shaderRead, .shaderWrite]
                guard let t = device.makeTexture(descriptor: d) else {
                    throw S9DualPathError.textureAllocationFailed
                }
                return t
            }
            let w1 = max(1, width / 2), height1 = max(1, height / 2)
            let w2 = max(1, w1 / 2), height2 = max(1, height1 / 2)
            let w3 = max(1, w2 / 2), height3 = max(1, height2 / 2)
            let w4 = max(1, w3 / 2), height4 = max(1, height3 / 2)
            l0 = try level(width, height)
            l1 = try level(w1, height1)
            l2 = try level(w2, height2)
            l3 = try level(w3, height3)
            l4 = try level(w4, height4)
            h0 = try level(width, height)
            h1 = try level(w1, height1)
            h2 = try level(w2, height2)
            h3 = try level(w3, height3)
            h4 = try level(w4, height4)
            outHalo = try level(width, height)
            outVeil = try level(w4, height4)
            streakA = try level(w2, height2)
            streakB = try level(w2, height2)
            cacheKey = key
        }
        return (l0!, l1!, l2!, l3!, l4!, h0!, h1!, h2!, h3!, h4!, outHalo!, outVeil!, streakA!, streakB!)
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, pso: MTLComputePipelineState, w: Int, h: Int) {
        let threads = MTLSize(width: w, height: h, depth: 1)
        let tgW = min(pso.threadExecutionWidth, w)
        let tgH = max(1, pso.maxTotalThreadsPerThreadgroup / tgW)
        let tg = MTLSize(width: tgW, height: tgH, depth: 1)
        if h65SupportsNonUniformThreadgroups(device) {
            encoder.dispatchThreads(threads, threadsPerThreadgroup: tg)
        } else {
            encoder.dispatchThreadgroups(
                MTLSize(width: (w + tgW - 1) / tgW, height: (h + tgH - 1) / tgH, depth: 1),
                threadsPerThreadgroup: tg)
        }
    }

    private func downsampleChain(
        encoder: MTLComputeCommandEncoder,
        src: MTLTexture,
        chain: [MTLTexture],
        karisFirst: Bool,
        diffusionType: UInt32
    ) {
        var du = DiffusionPyramidUniforms()
        du.diffusionType = diffusionType
        var prev = src
        for (idx, dst) in chain.enumerated() {
            du.invLevelSize = SIMD2(1.0 / Float(prev.width), 1.0 / Float(prev.height))
            du.useKarisH0ToH1 = (karisFirst && idx == 0) ? 1 : 0
            encoder.setComputePipelineState(downsamplePSO)
            encoder.setTexture(prev, index: 0)
            encoder.setTexture(dst, index: 1)
            encoder.setBytes(&du, length: MemoryLayout<DiffusionPyramidUniforms>.stride, index: 0)
            dispatch(encoder, pso: downsamplePSO, w: dst.width, h: dst.height)
            prev = dst
        }
    }

    private func runPyramid(
        encoderRef: MTLComputeCommandEncoder,
        opticalFilters: OpticalFilterUniforms,
        seriousThermal: Bool,
        srcWidth: Int,
        srcHeight: Int,
        seed: () throws -> Void
    ) throws -> (halo: MTLTexture, veil: MTLTexture) {
        let size = Self.normalizedSize(srcWidth: srcWidth, srcHeight: srcHeight, seriousThermal: seriousThermal)
        let tex = try acquireChain(width: size.width, height: size.height)
        try seed()
        encoderRef.setComputePipelineState(extractHaloPSO)
        encoderRef.setTexture(tex.l0, index: 0)
        encoderRef.setTexture(tex.h0, index: 1)
        dispatch(encoderRef, pso: extractHaloPSO, w: tex.h0.width, h: tex.h0.height)
        downsampleChain(
            encoder: encoderRef, src: tex.h0, chain: [tex.h1, tex.h2, tex.h3, tex.h4],
            karisFirst: true, diffusionType: opticalFilters.diffusionType)
        downsampleChain(
            encoder: encoderRef, src: tex.l0, chain: [tex.l1, tex.l2, tex.l3, tex.l4],
            karisFirst: false, diffusionType: opticalFilters.diffusionType)
        var du = DiffusionPyramidUniforms()
        du.diffusionType = opticalFilters.diffusionType
        encoderRef.setComputePipelineState(composeHaloPSO)
        encoderRef.setTexture(tex.h0, index: 0)
        encoderRef.setTexture(tex.h1, index: 1)
        encoderRef.setTexture(tex.h2, index: 2)
        encoderRef.setTexture(tex.h3, index: 3)
        encoderRef.setTexture(tex.h4, index: 4)
        encoderRef.setTexture(tex.halo, index: 5)
        encoderRef.setBytes(&du, length: MemoryLayout<DiffusionPyramidUniforms>.stride, index: 0)
        dispatch(encoderRef, pso: composeHaloPSO, w: tex.halo.width, h: tex.halo.height)
        return (tex.halo, tex.l4)
    }

    private static func diffusionActive(_ opticalFilters: OpticalFilterUniforms) -> Bool {
        opticalFilters.diffusionType != 0 && opticalFilters.diffusionStrength > 1e-5
    }

    private static func lensNeedsPyramid(_ lensOptics: LensOpticsUniforms) -> Bool {
        lensOptics.lensType != 0 && lensOptics.strength > 1e-5
    }

    private func encodeAnamorphicStreak(
        encoder: MTLComputeCommandEncoder,
        lensOptics: LensOpticsUniforms,
        srcWidth: Int,
        srcHeight: Int,
        seriousThermal: Bool
    ) throws -> MTLTexture {
        guard lensOptics.lensType == 3, lensOptics.strength > 1e-5 else {
            return dummyBlackTexture
        }
        let size = Self.normalizedSize(srcWidth: srcWidth, srcHeight: srcHeight, seriousThermal: seriousThermal)
        let tex = try acquireChain(width: size.width, height: size.height)
        var src = tex.h2
        var dst = tex.streakA
        let strides: [UInt32] = [1, 4, 16]
        for (idx, stride) in strides.enumerated() {
            var su = AnamorphicStreakUniforms()
            su.invLevelSize = SIMD2(1.0 / Float(max(dst.width, 1)), 1.0 / Float(max(dst.height, 1)))
            su.threshold = lensOptics.streakThreshold
            su.attenuation = lensOptics.streakAttenuation
            su.stride = stride
            su.applyThreshold = idx == 0 ? 1 : 0
            su.vertical = (lensOptics.flags & 1) != 0 ? 1 : 0
            encoder.setComputePipelineState(streakPSO)
            encoder.setTexture(src, index: 0)
            encoder.setTexture(dst, index: 1)
            encoder.setBytes(&su, length: MemoryLayout<AnamorphicStreakUniforms>.stride, index: 0)
            dispatch(encoder, pso: streakPSO, w: dst.width, h: dst.height)
            src = dst
            dst = (dst === tex.streakA) ? tex.streakB : tex.streakA
        }
        return src
    }

    func encodeVideo(
        texCamY: MTLTexture,
        texCamUV: MTLTexture,
        uniforms: FrameUniforms,
        opticalFilters: OpticalFilterUniforms,
        lensOptics: LensOpticsUniforms = LensOpticsUniforms(),
        baseplateMode: UInt32,
        seriousThermal: Bool,
        commandBuffer: MTLCommandBuffer
    ) throws -> (halo: MTLTexture, veil: MTLTexture, streak: MTLTexture) {
        guard Self.diffusionActive(opticalFilters) || Self.lensNeedsPyramid(lensOptics) else {
            return (dummyBlackTexture, dummyBlackTexture, dummyBlackTexture)
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw S9DualPathError.textureAllocationFailed
        }
        encoder.label = "halation65.diffusionPyramid.video"
        let srcW = texCamY.width
        let srcH = texCamY.height
        defer { encoder.endEncoding() }
        let outputs = try runPyramid(
            encoderRef: encoder,
            opticalFilters: opticalFilters,
            seriousThermal: seriousThermal,
            srcWidth: srcW,
            srcHeight: srcH
        ) {
            let size = Self.normalizedSize(srcWidth: srcW, srcHeight: srcH, seriousThermal: seriousThermal)
            let tex = try acquireChain(width: size.width, height: size.height)
            var frame = uniforms
            var filters = opticalFilters
            var du = DiffusionPyramidUniforms()
            du.baseplateMode = baseplateMode
            du.vignetteStrength = uniforms.vignetteStrength
            du.vignetteAspect = uniforms.vignetteAspect
            encoder.setComputePipelineState(seedVideoPSO)
            encoder.setTexture(texCamY, index: 0)
            encoder.setTexture(texCamUV, index: 1)
            encoder.setTexture(tex.l0, index: 2)
            encoder.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
            encoder.setBytes(&filters, length: MemoryLayout<OpticalFilterUniforms>.stride, index: 1)
            encoder.setBytes(&du, length: MemoryLayout<DiffusionPyramidUniforms>.stride, index: 2)
            dispatch(encoder, pso: seedVideoPSO, w: tex.l0.width, h: tex.l0.height)
        }
        let streak = try encodeAnamorphicStreak(
            encoder: encoder, lensOptics: lensOptics,
            srcWidth: srcW, srcHeight: srcH, seriousThermal: seriousThermal)
        return (outputs.halo, outputs.veil, streak)
    }

    func encodeStillPhoto24MP(
        texPhotoIn: MTLTexture,
        texGainIn: MTLTexture,
        stillUniforms: StillPhotoUniforms,
        opticalFilters: OpticalFilterUniforms,
        lensOptics: LensOpticsUniforms = LensOpticsUniforms(),
        commandBuffer: MTLCommandBuffer
    ) throws -> (halo: MTLTexture, veil: MTLTexture, streak: MTLTexture) {
        guard Self.diffusionActive(opticalFilters) || Self.lensNeedsPyramid(lensOptics) else {
            return (dummyBlackTexture, dummyBlackTexture, dummyBlackTexture)
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw S9DualPathError.textureAllocationFailed
        }
        encoder.label = "halation65.diffusionPyramid.still24"
        let srcW = Int(stillUniforms.outWidth)
        let srcH = Int(stillUniforms.outHeight)
        defer { encoder.endEncoding() }
        let outputs = try runPyramid(
            encoderRef: encoder,
            opticalFilters: opticalFilters,
            seriousThermal: false,
            srcWidth: srcW,
            srcHeight: srcH
        ) {
            let size = Self.normalizedSize(srcWidth: srcW, srcHeight: srcH, seriousThermal: false)
            let tex = try acquireChain(width: size.width, height: size.height)
            var u = stillUniforms
            var filters = opticalFilters
            var du = DiffusionPyramidUniforms()
            encoder.setComputePipelineState(seedStillPSO)
            encoder.setTexture(texPhotoIn, index: 0)
            encoder.setTexture(texGainIn, index: 1)
            encoder.setTexture(tex.l0, index: 2)
            encoder.setBytes(&u, length: MemoryLayout<StillPhotoUniforms>.stride, index: 0)
            encoder.setBytes(&filters, length: MemoryLayout<OpticalFilterUniforms>.stride, index: 1)
            encoder.setBytes(&du, length: MemoryLayout<DiffusionPyramidUniforms>.stride, index: 2)
            dispatch(encoder, pso: seedStillPSO, w: tex.l0.width, h: tex.l0.height)
        }
        let streak = try encodeAnamorphicStreak(
            encoder: encoder, lensOptics: lensOptics,
            srcWidth: srcW, srcHeight: srcH, seriousThermal: false)
        return (outputs.halo, outputs.veil, streak)
    }

    func encodeS9Linear(
        croppedLinearTex: MTLTexture,
        opticalFilters: OpticalFilterUniforms,
        lensOptics: LensOpticsUniforms = LensOpticsUniforms(),
        vignetteStrength: Float,
        vignetteAspect: Float,
        commandBuffer: MTLCommandBuffer
    ) throws -> (halo: MTLTexture, veil: MTLTexture, streak: MTLTexture) {
        guard Self.diffusionActive(opticalFilters) || Self.lensNeedsPyramid(lensOptics) else {
            return (dummyBlackTexture, dummyBlackTexture, dummyBlackTexture)
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw S9DualPathError.textureAllocationFailed
        }
        encoder.label = "halation65.diffusionPyramid.s9"
        let srcW = croppedLinearTex.width
        let srcH = croppedLinearTex.height
        defer { encoder.endEncoding() }
        let outputs = try runPyramid(
            encoderRef: encoder,
            opticalFilters: opticalFilters,
            seriousThermal: false,
            srcWidth: srcW,
            srcHeight: srcH
        ) {
            let size = Self.normalizedSize(srcWidth: srcW, srcHeight: srcH, seriousThermal: false)
            let tex = try acquireChain(width: size.width, height: size.height)
            var filters = opticalFilters
            var du = DiffusionPyramidUniforms()
            du.vignetteStrength = vignetteStrength
            du.vignetteAspect = vignetteAspect
            encoder.setComputePipelineState(seedS9PSO)
            encoder.setTexture(croppedLinearTex, index: 0)
            encoder.setTexture(tex.l0, index: 1)
            encoder.setBytes(&filters, length: MemoryLayout<OpticalFilterUniforms>.stride, index: 0)
            encoder.setBytes(&du, length: MemoryLayout<DiffusionPyramidUniforms>.stride, index: 1)
            dispatch(encoder, pso: seedS9PSO, w: tex.l0.width, h: tex.l0.height)
        }
        let streak = try encodeAnamorphicStreak(
            encoder: encoder, lensOptics: lensOptics,
            srcWidth: srcW, srcHeight: srcH, seriousThermal: false)
        return (outputs.halo, outputs.veil, streak)
    }
}