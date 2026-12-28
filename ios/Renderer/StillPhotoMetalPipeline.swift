import CoreGraphics
import CoreVideo
import Foundation
import IOSurface
import Metal
import simd

struct PhotoCropGeometry24MP {
    let srcWidth: Int
    let srcHeight: Int
    let outWidth: Int
    let outHeight: Int
    let cropOriginUV: SIMD2<Float>
    let cropSpanUV: SIMD2<Float>
    let opticalScale: Float

    static func make(srcWidth: Int, srcHeight: Int, xpan: Bool) -> PhotoCropGeometry24MP {
        let rawOutW: Int
        let rawOutH: Int
        if xpan {
            if Double(srcWidth) / Double(srcHeight) >= 65.0 / 24.0 {
                rawOutH = srcHeight
                rawOutW = Int(Double(srcHeight) * 65.0 / 24.0)
            } else {
                rawOutW = srcWidth
                rawOutH = Int(Double(srcWidth) * 24.0 / 65.0)
            }
        } else {
            rawOutW = srcWidth
            rawOutH = srcHeight
        }
        let outWidth = rawOutW & ~3
        let outHeight = rawOutH & ~3
        let originX = (srcWidth - outWidth) / 2
        let originY = (srcHeight - outHeight) / 2
        return PhotoCropGeometry24MP(
            srcWidth: srcWidth,
            srcHeight: srcHeight,
            outWidth: outWidth,
            outHeight: outHeight,
            cropOriginUV: SIMD2(Float(originX) / Float(srcWidth), Float(originY) / Float(srcHeight)),
            cropSpanUV: SIMD2(Float(outWidth) / Float(srcWidth), Float(outHeight) / Float(srcHeight)),
            opticalScale: Float(max(srcWidth, srcHeight)) / Float(3840))
    }

    func uniforms(hasGainMap: Bool, inGainMinLog2: Float, inGainMaxLog2: Float, inGamma: Float,
                  hdrEnabled: Bool, optical: OpticalControlParams, grainPhase: SIMD2<Float>) -> StillPhotoUniforms {
        StillPhotoUniforms(
            srcWidth: UInt32(srcWidth),
            srcHeight: UInt32(srcHeight),
            outWidth: UInt32(outWidth),
            outHeight: UInt32(outHeight),
            cropOriginUV: cropOriginUV,
            cropSpanUV: cropSpanUV,
            opticalScale: opticalScale,
            ispInvSExponent: 0.82,
            inGainMapMinLog2: inGainMinLog2,
            inGainMapMaxLog2: hasGainMap ? inGainMaxLog2 : 0,
            inGainMapGamma: inGamma,
            inOffsetSDR: Float(1) / Float(64),
            inOffsetHDR: Float(1) / Float(64),
            hasInputGainMap: hasGainMap ? 1 : 0,
            deDeepFusionDering: 0.58,
            halationStrength: optical.halationStrength,
            vignetteStrength: optical.vignetteStrength,
            grainSigma: optical.grainSigma,
            filmMaxHeadroomLog2: hdrEnabled ? log2f(2.45) : 0,
            _pad0: 0,
            grainPhaseOffset: grainPhase)
    }
}

struct RenderedStillPhotoBuffers: @unchecked Sendable {
    let sdr: CVPixelBuffer
    let gainMap: CVPixelBuffer
    let outWidth: Int
    let outHeight: Int
}

final class StillPhotoMetalPipeline: @unchecked Sendable {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    private let pyr0A: MTLComputePipelineState
    private let pyr0B: MTLComputePipelineState
    private let pyr0C: MTLComputePipelineState
    private let dualOut: MTLComputePipelineState
    private let diffusionPyramid: OpticalDiffusionPyramidPipeline
    private let texBlueNoise: MTLTexture
    private let emptyGain: MTLTexture
    private let inFlight = DispatchSemaphore(value: 2)
    private let gate48 = DispatchSemaphore(value: 1)
    private let phaseLock = NSLock()
    private var grainPhase = GrainPhaseSequence()

    init(device: MTLDevice) throws {
        guard MemoryLayout<StillPhotoUniforms>.size == 96,
              MemoryLayout<StillPhotoUniforms>.alignment == 16,
              MemoryLayout<StillPhotoUniforms>.offset(of: \StillPhotoUniforms.cropOriginUV) == Optional(16),
              MemoryLayout<StillPhotoUniforms>.offset(of: \StillPhotoUniforms.grainPhaseOffset) == Optional(88) else {
            throw Self.failure("StillPhotoUniforms ABI 不是 96 字节")
        }
        guard MemoryLayout<OpticalFilterUniforms>.size == 64,
              MemoryLayout<OpticalFilterUniforms>.alignment == 16,
              MemoryLayout<OpticalFilterUniforms>.offset(of: \OpticalFilterUniforms.gndAx) == Optional(48),
              MemoryLayout<OpticalFilterUniforms>.offset(of: \OpticalFilterUniforms.gndStops) == Optional(60) else {
            throw Self.failure("OpticalFilterUniforms ABI 不是 64 字节")
        }
        guard MemoryLayout<LensOpticsUniforms>.size == 80,
              MemoryLayout<LensOpticsUniforms>.alignment == 16,
              MemoryLayout<LensOpticsUniforms>.stride == 80,
              MemoryLayout<LensOpticsUniforms>.offset(of: \LensOpticsUniforms.opticalTintR) == Optional(64),
              MemoryLayout<LensOpticsUniforms>.offset(of: \LensOpticsUniforms.flags) == Optional(76) else {
            throw Self.failure("LensOpticsUniforms ABI 不是 80 字节")
        }
        guard let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else {
            throw Self.failure("Metal 初始化失败")
        }
        self.device = device
        self.commandQueue = queue
        pyr0A = try Self.pipeline(device, library, "kernelStillPhotoPyr0A")
        pyr0B = try Self.pipeline(device, library, "kernelStillPhotoPyr0B")
        pyr0C = try Self.pipeline(device, library, "kernelStillPhotoPyr0C")
        dualOut = try Self.pipeline(device, library, "kernelStillPhoto24MPDualOut")
        diffusionPyramid = try OpticalDiffusionPyramidPipeline(device: device, library: library)
        texBlueNoise = try Self.makeBlueNoise(device)
        emptyGain = try Self.makeEmptyGain(device)
    }

    func render(primaryCGImage: CGImage, inputGainMap: CGImage?, inGainMinLog2: Float, inGainMaxLog2: Float,
                inGamma: Float, lutRing: LutTextureRing, xpan: Bool, hdrEnabled: Bool,
                opticalParams: OpticalControlParams,
                opticalFilters: OpticalFilterUniforms = OpticalFilterUniforms(),
                lensOptics: LensOpticsUniforms = LensOpticsUniforms()) throws -> RenderedStillPhotoBuffers {
        guard let lease = lutRing.acquire() else { throw Self.failure("LUT 槽不可用") }
        defer { lutRing.release(lease) }
        return try render(primaryCGImage: primaryCGImage, inputGainMap: inputGainMap,
                          inGainMinLog2: inGainMinLog2, inGainMaxLog2: inGainMaxLog2, inGamma: inGamma,
                          lutTexture: lease.texture, xpan: xpan, hdrEnabled: hdrEnabled,
                          opticalParams: opticalParams, opticalFilters: opticalFilters,
                          lensOptics: lensOptics)
    }

    func render(primaryCGImage: CGImage, inputGainMap: CGImage?, inGainMinLog2: Float, inGainMaxLog2: Float,
                inGamma: Float, lutTexture: MTLTexture, xpan: Bool, hdrEnabled: Bool,
                opticalParams: OpticalControlParams,
                opticalFilters: OpticalFilterUniforms = OpticalFilterUniforms(),
                lensOptics: LensOpticsUniforms = LensOpticsUniforms()) throws -> RenderedStillPhotoBuffers {
        guard primaryCGImage.width >= 4, primaryCGImage.height >= 4 else {
            throw Self.failure("照片尺寸不足 4 像素")
        }
        guard lutTexture.textureType == .type3D, lutTexture.width == 33,
              lutTexture.height == 33, lutTexture.depth == 33 else {
            throw Self.failure("LUT 不是 33³")
        }
        let geometry = PhotoCropGeometry24MP.make(srcWidth: primaryCGImage.width,
                                                  srcHeight: primaryCGImage.height, xpan: xpan)
        guard geometry.outWidth >= 4, geometry.outHeight >= 4 else {
            throw Self.failure("实裁尺寸不足 4 像素")
        }
        let is48MP = max(primaryCGImage.width, primaryCGImage.height) > 5712
        if is48MP { gate48.wait() }
        inFlight.wait()
        defer {
            inFlight.signal()
            if is48MP { gate48.signal() }
        }

        let photo = try uploadDisplayP3(primaryCGImage)
        let gain: MTLTexture
        if let inputGainMap {
            gain = try uploadGainR8(inputGainMap)
        } else {
            gain = emptyGain
        }
        let pyrA = try makePrivate(format: .rg11b10Float, width: 960, height: 720)
        let pyrB = try makePrivate(format: .rg11b10Float, width: 480, height: 360)
        let pyrC = try makePrivate(format: .rg16Float, width: 240, height: 180)
        let sdrBuffer = try makePixelBuffer(width: geometry.outWidth, height: geometry.outHeight,
                                            format: kCVPixelFormatType_32BGRA)
        let gainBuffer = try makePixelBuffer(width: geometry.outWidth / 2, height: geometry.outHeight / 2,
                                             format: kCVPixelFormatType_OneComponent8)
        let sdrTex = try metalTexture(from: sdrBuffer, format: .bgra8Unorm)
        let gainTex = try metalTexture(from: gainBuffer, format: .r8Unorm)
        var uniforms = geometry.uniforms(hasGainMap: inputGainMap != nil, inGainMinLog2: inGainMinLog2,
                                         inGainMaxLog2: inGainMaxLog2, inGamma: inGamma, hdrEnabled: hdrEnabled,
                                         optical: opticalParams, grainPhase: nextGrainPhase())
        let builtFilters = OpticalModulator.makeOpticalFilterUniforms(
            state: opticalParams.resolvedOpticalFilter,
            cropOriginUV: SIMD2<Float>(0, 0),
            cropSpanUV: SIMD2<Float>(1, 1),
            rotationQuadrants: 0,
            mirrored: false,
            displayAspect: Float(geometry.outWidth) / Float(max(geometry.outHeight, 1)))

        guard let command = commandQueue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else {
            throw Self.failure("无法创建照片命令缓冲")
        }
        encoder.setBytes(&uniforms, length: MemoryLayout<StillPhotoUniforms>.stride, index: 0)
        var filters = (opticalFilters.diffusionType != 0 || opticalFilters.gndStops > 1e-4)
            ? opticalFilters : builtFilters
        var lens = (lensOptics.lensType != 0 && lensOptics.strength > 1e-5)
            ? lensOptics
            : OpticalModulator.makeLensOpticsUniforms(
                state: opticalParams.lensOptics,
                aspect: Float(geometry.outWidth) / Float(max(geometry.outHeight, 1)),
                rotationQuadrants: 0)
        encoder.setBytes(&filters, length: MemoryLayout<OpticalFilterUniforms>.stride, index: 1)
        encoder.setTexture(photo, index: 0)
        encoder.setTexture(gain, index: 1)
        encoder.setTexture(pyrA, index: 2)
        dispatch(encoder, pyr0A, width: 960, height: 720)

        encoder.setTexture(pyrA, index: 0)
        encoder.setTexture(pyrB, index: 1)
        dispatch(encoder, pyr0B, width: 480, height: 360)

        encoder.setTexture(pyrB, index: 0)
        encoder.setTexture(pyrC, index: 1)
        dispatch(encoder, pyr0C, width: 240, height: 180)

        encoder.setTexture(photo, index: 0)
        encoder.setTexture(gain, index: 1)
        encoder.setTexture(pyrB, index: 2)
        encoder.setTexture(pyrC, index: 3)
        encoder.setTexture(lutTexture, index: 4)
        encoder.setTexture(texBlueNoise, index: 5)
        encoder.setTexture(sdrTex, index: 6)
        encoder.setTexture(gainTex, index: 7)
        encoder.endEncoding()
        let diffusionOut = try diffusionPyramid.encodeStillPhoto24MP(
            texPhotoIn: photo,
            texGainIn: gain,
            stillUniforms: uniforms,
            opticalFilters: filters,
            lensOptics: lens,
            commandBuffer: command)
        guard let dualEncoder = command.makeComputeCommandEncoder() else {
            throw Self.failure("无法创建照片 dualOut 编码器")
        }
        dualEncoder.setBytes(&uniforms, length: MemoryLayout<StillPhotoUniforms>.stride, index: 0)
        dualEncoder.setBytes(&filters, length: MemoryLayout<OpticalFilterUniforms>.stride, index: 1)
        dualEncoder.setBytes(&lens, length: MemoryLayout<LensOpticsUniforms>.stride, index: 2)
        dualEncoder.setTexture(photo, index: 0)
        dualEncoder.setTexture(gain, index: 1)
        dualEncoder.setTexture(pyrB, index: 2)
        dualEncoder.setTexture(pyrC, index: 3)
        dualEncoder.setTexture(lutTexture, index: 4)
        dualEncoder.setTexture(texBlueNoise, index: 5)
        dualEncoder.setTexture(sdrTex, index: 6)
        dualEncoder.setTexture(gainTex, index: 7)
        dualEncoder.setTexture(diffusionOut.halo, index: 8)
        dualEncoder.setTexture(diffusionOut.veil, index: 9)
        dualEncoder.setTexture(diffusionOut.streak, index: 10)
        dispatch(dualEncoder, dualOut, width: geometry.outWidth, height: geometry.outHeight)
        dualEncoder.endEncoding()
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        return RenderedStillPhotoBuffers(sdr: sdrBuffer, gainMap: gainBuffer,
                                        outWidth: geometry.outWidth, outHeight: geometry.outHeight)
    }

    private func nextGrainPhase() -> SIMD2<Float> {
        phaseLock.lock()
        defer { phaseLock.unlock() }
        return grainPhase.next()
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ pso: MTLComputePipelineState, width: Int, height: Int) {
        encoder.setComputePipelineState(pso)
        encoder.dispatchThreadgroups(
            MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    }

    private func makePrivate(format: MTLPixelFormat, width: Int, height: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.shaderRead, .shaderWrite]
        guard let tex = device.makeTexture(descriptor: desc) else { throw Self.failure("无法创建金字塔纹理") }
        return tex
    }

    private func makePixelBuffer(width: Int, height: Int, format: OSType) throws -> CVPixelBuffer {
        let attrs: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attrs as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw Self.failure("无法创建照片输出缓冲") }
        return buffer
    }

    private func metalTexture(from buffer: CVPixelBuffer, format: MTLPixelFormat) throws -> MTLTexture {
        guard let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else {
            throw Self.failure("照片缓冲没有 IOSurface")
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer), mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderWrite]
        guard let texture = device.makeTexture(descriptor: desc, iosurface: surface, plane: 0) else {
            throw Self.failure("无法绑定照片输出纹理")
        }
        return texture
    }

    private func uploadDisplayP3(_ image: CGImage) throws -> MTLTexture {
        let width = image.width
        let height = image.height
        let rowBytes = width * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * height)
        guard let space = CGColorSpace(name: CGColorSpace.displayP3) else { throw Self.failure("缺少 Display P3") }
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let drew = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: rowBytes, space: space, bitmapInfo: info) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        guard drew else { throw Self.failure("无法创建 Display P3 绘图缓冲") }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { throw Self.failure("无法创建照片输入纹理") }
        try bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { throw Self.failure("照片像素为空") }
            tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: rowBytes)
        }
        return tex
    }

    private func uploadGainR8(_ image: CGImage) throws -> MTLTexture {
        let width = image.width
        let height = image.height
        let channels = image.bitsPerPixel / 8
        guard width >= 1, height >= 1, image.bitsPerComponent == 8, channels >= 1,
              let data = image.dataProvider?.data, let src = CFDataGetBytePtr(data),
              image.bytesPerRow >= width * channels,
              CFDataGetLength(data) >= (height - 1) * image.bytesPerRow + width * channels else {
            throw Self.failure("GainMap 不是 8-bit")
        }
        var plane = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = src.advanced(by: y * image.bytesPerRow)
            for x in 0..<width {
                plane[y * width + x] = row[x * channels]
            }
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { throw Self.failure("无法创建 GainMap 纹理") }
        try plane.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { throw Self.failure("GainMap 像素为空") }
            tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width)
        }
        return tex
    }

    private static func pipeline(_ device: MTLDevice, _ library: MTLLibrary, _ name: String) throws -> MTLComputePipelineState {
        guard let fn = library.makeFunction(name: name) else { throw failure("缺少 \(name)") }
        let pso = try device.makeComputePipelineState(function: fn)
        guard pso.maxTotalThreadsPerThreadgroup >= 256 else { throw failure("\(name) 线程组不足 256") }
        return pso
    }

    private static func makeBlueNoise(_ device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 64, height: 64, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { throw failure("无法创建蓝噪声纹理") }
        let noise = MicroPyramidResources.generateTileableBlueNoise64x64()
        var rgba = [UInt8](repeating: 255, count: noise.count * 4)
        for i in 0..<noise.count {
            rgba[i * 4] = noise[i]
            rgba[i * 4 + 1] = noise[i]
            rgba[i * 4 + 2] = noise[i]
        }
        rgba.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0,
                        withBytes: raw.baseAddress!, bytesPerRow: 256)
        }
        return tex
    }

    private static func makeEmptyGain(_ device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { throw failure("无法创建空 GainMap") }
        var zero: UInt8 = 0
        tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 1)
        return tex
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Halation65.StillPhoto", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
