import Foundation
import Metal
import simd

enum S9CameraAspect: String, Codable, CaseIterable, Sendable {
    case threeTwo = "3:2"
    case xpan65x24 = "65:24"
    case sixteenNine = "16:9"

    static let sourceWidth: Int = 3840
    static let sourceHeight: Int = 2160
    static let previewLongEdge: Int = 1440

    var cropRectUV: SIMD4<Float> {
        switch self {
        case .threeTwo:
            return SIMD4(0.078125, 0, 0.84375, 1)
        case .xpan65x24:
            return SIMD4(0, 0.17176, 1, 0.65648)
        case .sixteenNine:
            return SIMD4(0, 0, 1, 1)
        }
    }

    var sourceCropWidth: Int {
        switch self {
        case .threeTwo: return 3240
        case .xpan65x24: return 3840
        case .sixteenNine: return 3840
        }
    }

    var sourceCropHeight: Int {
        switch self {
        case .threeTwo: return 2160
        case .xpan65x24: return 1418
        case .sixteenNine: return 2160
        }
    }

    var previewWidth: Int {
        switch self {
        case .threeTwo, .xpan65x24, .sixteenNine: return Self.previewLongEdge
        }
    }

    var previewHeight: Int {
        switch self {
        case .threeTwo: return 960
        case .xpan65x24: return 532
        case .sixteenNine: return 810
        }
    }

    var stillOutputWidth: Int {
        switch self {
        case .threeTwo: return 4032
        case .xpan65x24: return 3840
        case .sixteenNine: return 3840
        }
    }

    var stillOutputHeight: Int {
        switch self {
        case .threeTwo: return 2688
        case .xpan65x24: return 1418
        case .sixteenNine: return 2160
        }
    }

    var isotropicScale: Float {
        switch self {
        case .threeTwo: return Float(stillOutputWidth) / Float(sourceCropWidth)
        case .xpan65x24, .sixteenNine: return 1
        }
    }

    func mapDstUVToCroppedSourceUV(_ dstUV: SIMD2<Float>) -> SIMD2<Float> {
        let origin = SIMD2<Float>(cropRectUV.x, cropRectUV.y)
        let size = SIMD2<Float>(cropRectUV.z, cropRectUV.w)
        return origin + dstUV * size
    }

    func cropGateBoundsUV() -> (min: SIMD2<Float>, max: SIMD2<Float>) {
        let origin = SIMD2<Float>(cropRectUV.x, cropRectUV.y)
        let size = SIMD2<Float>(cropRectUV.z, cropRectUV.w)
        return (min: origin, max: origin + size)
    }
}

enum S9RenderPath: Equatable, Sendable {
    case previewPathA
    case stillBurstPathB
}

struct S9PreviewPathConfig: Equatable, Sendable {
    let aspect: S9CameraAspect
    let cropRectUV: SIMD4<Float>
    let renderWidth: Int
    let renderHeight: Int
    let sourceCropWidth: Int
    let sourceCropHeight: Int
}

struct S9StillBurstSnapshot: @unchecked Sendable {
    let aspect: S9CameraAspect
    let cropRectUV: SIMD4<Float>
    let sourceCropWidth: Int
    let sourceCropHeight: Int
    let outputWidth: Int
    let outputHeight: Int
    let slots: [BurstTextureSlot]
    let homographiesToRef: [matrix_float3x3]
}

func h65SupportsNonUniformThreadgroups(_ device: any MTLDevice) -> Bool {
    guard let object = device as? NSObject,
          object.responds(to: NSSelectorFromString("supportsNonUniformThreadgroups")) else {
        return false
    }
    return object.value(forKey: "supportsNonUniformThreadgroups") as? Bool ?? false
}

enum S9DualPathError: Error, Equatable {
    case noBurstFramesAvailable
    case textureAllocationFailed
}

final class S9DualPathCropRouter: @unchecked Sendable {
    private let device: MTLDevice
    private let previewPixelFormat: MTLPixelFormat
    private let lock = NSLock()

    private var aspect: S9CameraAspect = .sixteenNine
    private var path: S9RenderPath = .previewPathA
    private var previewTexture: MTLTexture?
    private var cachedPreviewWidth: Int = 0
    private var cachedPreviewHeight: Int = 0

    var currentAspect: S9CameraAspect {
        lock.lock()
        defer { lock.unlock() }
        return aspect
    }

    var activePath: S9RenderPath {
        lock.lock()
        defer { lock.unlock() }
        return path
    }

    init(device: MTLDevice, previewPixelFormat: MTLPixelFormat = .rgba16Float) {
        self.device = device
        self.previewPixelFormat = previewPixelFormat
    }

    func setAspect(_ aspect: S9CameraAspect) {
        lock.lock()
        self.aspect = aspect
        lock.unlock()
    }

    func previewDispatchConfig() -> S9PreviewPathConfig {
        lock.lock()
        defer { lock.unlock() }
        return Self.makePreviewConfig(for: aspect)
    }

    private static func makePreviewConfig(for aspect: S9CameraAspect) -> S9PreviewPathConfig {
        S9PreviewPathConfig(
            aspect: aspect,
            cropRectUV: aspect.cropRectUV,
            renderWidth: aspect.previewWidth,
            renderHeight: aspect.previewHeight,
            sourceCropWidth: aspect.sourceCropWidth,
            sourceCropHeight: aspect.sourceCropHeight
        )
    }

    func acquirePreviewTargetTexture() throws -> MTLTexture {
        lock.lock()
        defer { lock.unlock() }
        let width = aspect.previewWidth
        let height = aspect.previewHeight
        if let texture = previewTexture,
           cachedPreviewWidth == width,
           cachedPreviewHeight == height {
            return texture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: previewPixelFormat, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw S9DualPathError.textureAllocationFailed
        }
        previewTexture = texture
        cachedPreviewWidth = width
        cachedPreviewHeight = height
        return texture
    }

    @discardableResult
    func routePreviewFrame(
        commandBuffer: MTLCommandBuffer,
        encodePreview: (MTLTexture, S9PreviewPathConfig, MTLCommandBuffer) throws -> Void
    ) throws -> S9PreviewPathConfig {
        let target = try acquirePreviewTargetTexture()
        let config = previewDispatchConfig()
        try encodePreview(target, config, commandBuffer)
        return config
    }

    @discardableResult
    func triggerStillBurstCapture(
        from ringBuffer: PrivateBurstTextureRingBuffer,
        wakeStillPipeline: (S9StillBurstSnapshot) throws -> Void
    ) throws -> S9StillBurstSnapshot {
        let slots = ringBuffer.snapshotSlots()
        guard !slots.isEmpty else {
            throw S9DualPathError.noBurstFramesAvailable
        }

        lock.lock()
        let captureAspect = aspect
        path = .stillBurstPathB
        lock.unlock()

        defer {
            lock.lock()
            path = .previewPathA
            lock.unlock()
        }

        let reference = slots[0]
        var homographiesToRef: [matrix_float3x3] = []
        homographiesToRef.reserveCapacity(slots.count)
        for index in slots.indices {
            if index == 0 {
                homographiesToRef.append(matrix_identity_float3x3)
            } else {
                homographiesToRef.append(
                    PrivateBurstTextureRingBuffer.computeHomography(from: slots[index], to: reference))
            }
        }

        let snapshot = S9StillBurstSnapshot(
            aspect: captureAspect,
            cropRectUV: captureAspect.cropRectUV,
            sourceCropWidth: captureAspect.sourceCropWidth,
            sourceCropHeight: captureAspect.sourceCropHeight,
            outputWidth: captureAspect.stillOutputWidth,
            outputHeight: captureAspect.stillOutputHeight,
            slots: slots,
            homographiesToRef: homographiesToRef
        )
        try wakeStillPipeline(snapshot)
        return snapshot
    }
}