import CoreVideo
import Metal
import simd
import XCTest
@testable import Halation65M0

final class S9DualPathCropRouterTests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testThreeAspectCropRectsAndOutputSizes() {
        assertAspect(
            .threeTwo,
            crop: SIMD4(0.078125, 0, 0.84375, 1),
            sourceCrop: (3240, 2160),
            preview: (1440, 960),
            still: (4032, 2688),
            isotropicScale: Float(4032) / Float(3240))
        assertAspect(
            .xpan65x24,
            crop: SIMD4(0, 0.17176, 1, 0.65648),
            sourceCrop: (3840, 1418),
            preview: (1440, 532),
            still: (3840, 1418),
            isotropicScale: 1)
        assertAspect(
            .sixteenNine,
            crop: SIMD4(0, 0, 1, 1),
            sourceCrop: (3840, 2160),
            preview: (1440, 810),
            still: (3840, 2160),
            isotropicScale: 1)
    }

    func testUVCornerAndCenterMapping() {
        let aspect = S9CameraAspect.threeTwo
        let mappedCenter = aspect.mapDstUVToCroppedSourceUV(SIMD2(0.5, 0.5))
        XCTAssertEqual(mappedCenter.x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(mappedCenter.y, 0.5, accuracy: 1e-5)

        let bounds = aspect.cropGateBoundsUV()
        let mappedMin = aspect.mapDstUVToCroppedSourceUV(SIMD2(0, 0))
        let mappedMax = aspect.mapDstUVToCroppedSourceUV(SIMD2(1, 1))
        XCTAssertEqual(mappedMin.x, bounds.min.x, accuracy: 1e-6)
        XCTAssertEqual(mappedMin.y, bounds.min.y, accuracy: 1e-6)
        XCTAssertEqual(mappedMax.x, bounds.max.x, accuracy: 1e-6)
        XCTAssertEqual(mappedMax.y, bounds.max.y, accuracy: 1e-6)
    }

    func testPreviewTextureReuseAndRebuildOnAspectChange() throws {
        let gpu = try device()
        let router = S9DualPathCropRouter(device: gpu)
        router.setAspect(.sixteenNine)
        let first = try router.acquirePreviewTargetTexture()
        let second = try router.acquirePreviewTargetTexture()
        XCTAssertTrue(first === second)
        XCTAssertEqual(first.width, 1440)
        XCTAssertEqual(first.height, 810)

        router.setAspect(.threeTwo)
        let rebuilt = try router.acquirePreviewTargetTexture()
        XCTAssertFalse(first === rebuilt)
        XCTAssertEqual(rebuilt.width, 1440)
        XCTAssertEqual(rebuilt.height, 960)

        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        var encodedConfig: S9PreviewPathConfig?
        let config = try router.routePreviewFrame(commandBuffer: commandBuffer) { target, cfg, _ in
            encodedConfig = cfg
            XCTAssertEqual(target.width, cfg.renderWidth)
            XCTAssertEqual(target.height, cfg.renderHeight)
        }
        XCTAssertEqual(config.cropRectUV, S9CameraAspect.threeTwo.cropRectUV)
        XCTAssertEqual(encodedConfig, config)
    }

    func testStillBurstEmptyPoolThrows() throws {
        let gpu = try device()
        let router = S9DualPathCropRouter(device: gpu)
        let ring = PrivateBurstTextureRingBuffer(device: gpu)
        XCTAssertThrowsError(
            try router.triggerStillBurstCapture(from: ring) { _ in }
        ) { error in
            XCTAssertEqual(error as? S9DualPathError, .noBurstFramesAvailable)
        }
        XCTAssertEqual(router.activePath, .previewPathA)
    }

    func testStillBurstSnapshotFreezeAndHomographies() throws {
        let gpu = try device()
        let router = S9DualPathCropRouter(device: gpu)
        router.setAspect(.xpan65x24)
        let ring = PrivateBurstTextureRingBuffer(device: gpu)
        var cache: CVMetalTextureCache?
        XCTAssertEqual(CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, gpu, nil, &cache), kCVReturnSuccess)
        let textureCache = try XCTUnwrap(cache)
        let pool = try XCTUnwrap(MockEncodeBufferPool(
            width: 3840, height: 2160, pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange))
        let bridge = try XCTUnwrap(MetalPipelineBridge(device: gpu))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        for frame in 0..<4 {
            let mapped = try XCTUnwrap(pool.acquireFrame(bridge))
            let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
            XCTAssertTrue(ring.ingestFrame(
                pixelBuffer: mapped.pixelBuffer,
                textureCache: textureCache,
                commandBuffer: commandBuffer,
                timestamp: TimeInterval(frame),
                attitudeQuat: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
                intrinsics: matrix_identity_float3x3))
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
        }

        var wokeSnapshot: S9StillBurstSnapshot?
        let snapshot = try router.triggerStillBurstCapture(from: ring) { woke in
            wokeSnapshot = woke
        }
        XCTAssertEqual(snapshot.slots.count, 4)
        XCTAssertEqual(snapshot.cropRectUV, S9CameraAspect.xpan65x24.cropRectUV)
        XCTAssertEqual(snapshot.outputWidth, 3840)
        XCTAssertEqual(snapshot.outputHeight, 1418)
        XCTAssertEqual(snapshot.homographiesToRef.count, 4)
        XCTAssertEqual(snapshot.homographiesToRef[0], matrix_identity_float3x3)
        XCTAssertEqual(wokeSnapshot?.slots.count, 4)
        XCTAssertEqual(router.activePath, .previewPathA)
    }

    private func assertAspect(
        _ aspect: S9CameraAspect,
        crop: SIMD4<Float>,
        sourceCrop: (Int, Int),
        preview: (Int, Int),
        still: (Int, Int),
        isotropicScale: Float
    ) {
        XCTAssertEqual(aspect.cropRectUV, crop)
        XCTAssertEqual(aspect.sourceCropWidth, sourceCrop.0)
        XCTAssertEqual(aspect.sourceCropHeight, sourceCrop.1)
        XCTAssertEqual(aspect.previewWidth, preview.0)
        XCTAssertEqual(aspect.previewHeight, preview.1)
        XCTAssertEqual(aspect.stillOutputWidth, still.0)
        XCTAssertEqual(aspect.stillOutputHeight, still.1)
        XCTAssertEqual(aspect.isotropicScale, isotropicScale, accuracy: 1e-5)

        let cropAspect = Float(sourceCrop.0) / Float(sourceCrop.1)
        let previewAspect = Float(preview.0) / Float(preview.1)
        let stillAspect = Float(still.0) / Float(still.1)
        XCTAssertEqual(previewAspect, cropAspect, accuracy: 1e-3)
        XCTAssertEqual(stillAspect, cropAspect, accuracy: 1e-3)
    }
}