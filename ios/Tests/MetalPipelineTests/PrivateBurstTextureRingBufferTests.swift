import CoreVideo
import XCTest
import Metal
import simd
@testable import Halation65M0

final class PrivateBurstTextureRingBufferTests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    private func makeTextureCache(device: MTLDevice) throws -> CVMetalTextureCache {
        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        XCTAssertEqual(status, kCVReturnSuccess)
        return try XCTUnwrap(cache)
    }

    func testDefaultPrivateSlotLayout() throws {
        let gpu = try device()
        let ring = PrivateBurstTextureRingBuffer(device: gpu)
        XCTAssertEqual(ring.slotCount, 4)
        XCTAssertEqual(PrivateBurstTextureRingBuffer.defaultCapacity, 4)
        let slots = ring.snapshotSlots()
        XCTAssertTrue(slots.isEmpty)
        let probe = PrivateBurstTextureRingBuffer(device: gpu, width: 3840, height: 2160)
        XCTAssertEqual(probe.slotCount, 4)
    }

    func testPrivateTexturesMatch3840x2160Contract() throws {
        let gpu = try device()
        let ring = PrivateBurstTextureRingBuffer(device: gpu)
        let pool = try XCTUnwrap(MockEncodeBufferPool(
            width: 3840, height: 2160, pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange))
        let bridge = try XCTUnwrap(MetalPipelineBridge(device: gpu))
        let mapped = try XCTUnwrap(pool.acquireFrame(bridge))
        XCTAssertEqual(mapped.luma.width, 3840)
        XCTAssertEqual(mapped.luma.height, 2160)
        XCTAssertEqual(mapped.chroma.width, 1920)
        XCTAssertEqual(mapped.chroma.height, 1080)
        let pixelBuffer = mapped.pixelBuffer
        let cache = try makeTextureCache(device: gpu)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        XCTAssertTrue(ring.ingestFrame(
            pixelBuffer: pixelBuffer,
            textureCache: cache,
            commandBuffer: commandBuffer,
            timestamp: 0,
            attitudeQuat: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
            intrinsics: matrix_identity_float3x3))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        let written = try XCTUnwrap(ring.snapshotSlots().first)
        XCTAssertEqual(written.lumaTex.width, 3840)
        XCTAssertEqual(written.lumaTex.height, 2160)
        XCTAssertEqual(written.lumaTex.pixelFormat, .r16Unorm)
        XCTAssertEqual(written.chromaTex.width, 1920)
        XCTAssertEqual(written.chromaTex.height, 1080)
        XCTAssertEqual(written.chromaTex.pixelFormat, .rg16Unorm)
        XCTAssertEqual(written.lumaTex.storageMode, .private)
        XCTAssertEqual(written.chromaTex.storageMode, .private)
        XCTAssertTrue(written.lumaTex.usage.contains(.shaderRead))
        XCTAssertTrue(written.chromaTex.usage.contains(.shaderRead))
    }

    func testIngestRingFlushAndSnapshotOrdering() throws {
        let gpu = try device()
        let ring = PrivateBurstTextureRingBuffer(device: gpu)
        let cache = try makeTextureCache(device: gpu)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let pool = try XCTUnwrap(MockEncodeBufferPool(
            width: 3840, height: 2160, pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange))
        let bridge = try XCTUnwrap(MetalPipelineBridge(device: gpu))
        var completedBuffers: [MTLCommandBuffer] = []

        for frame in 0..<35 {
            autoreleasepool {
                guard let mapped = try? pool.acquireFrame(bridge) else {
                    XCTFail("acquire failed"); return
                }
                let pixelBuffer = mapped.pixelBuffer
                let commandBuffer = queue.makeCommandBuffer()!
                XCTAssertTrue(ring.ingestFrame(
                    pixelBuffer: pixelBuffer,
                    textureCache: cache,
                    commandBuffer: commandBuffer,
                    timestamp: TimeInterval(frame),
                    attitudeQuat: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
                    intrinsics: matrix_identity_float3x3))
                commandBuffer.commit()
                completedBuffers.append(commandBuffer)
                if frame == 28 {
                    commandBuffer.waitUntilCompleted()
                    XCTAssertEqual(ring.flushCount, 0)
                }
            }
        }

        for buffer in completedBuffers { buffer.waitUntilCompleted() }
        XCTAssertEqual(ring.totalIngestedFrames, 35)
        XCTAssertEqual(ring.flushCount, 1)

        let snapshot = ring.snapshotSlots()
        XCTAssertEqual(snapshot.count, 4)
        XCTAssertEqual(snapshot.map(\.timestamp), [34, 33, 32, 31].map(TimeInterval.init))
    }

    func testFreezeSlotsBlocksIngestUntilWindowExpires() throws {
        let gpu = try device()
        let ring = PrivateBurstTextureRingBuffer(device: gpu)
        let cache = try makeTextureCache(device: gpu)
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let pool = try XCTUnwrap(MockEncodeBufferPool(
            width: 3840, height: 2160, pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange))
        let bridge = try XCTUnwrap(MetalPipelineBridge(device: gpu))
        let mapped = try XCTUnwrap(pool.acquireFrame(bridge))
        let ingest: (Int) -> Bool = { frame in
            let commandBuffer = queue.makeCommandBuffer()!
            let accepted = ring.ingestFrame(
                pixelBuffer: mapped.pixelBuffer,
                textureCache: cache,
                commandBuffer: commandBuffer,
                timestamp: TimeInterval(frame),
                attitudeQuat: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
                intrinsics: matrix_identity_float3x3)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            return accepted
        }
        XCTAssertTrue(ingest(0))
        ring.freezeSlots(for: 0.035)
        XCTAssertTrue(ring.isFrozen)
        XCTAssertFalse(ingest(1))
        usleep(40_000)
        XCTAssertFalse(ring.isFrozen)
        XCTAssertTrue(ingest(2))
    }

    func testComputeHomographyIdentityAndKnownRotation() throws {
        let gpu = try device()
        let ring = PrivateBurstTextureRingBuffer(device: gpu, width: 4, height: 4)
        let baseline = ring.snapshotSlots()
        XCTAssertTrue(baseline.isEmpty)
        let lumaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: 1, height: 1, mipmapped: false)
        lumaDesc.storageMode = .private
        let chromaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm, width: 1, height: 1, mipmapped: false)
        chromaDesc.storageMode = .private
        let luma = try XCTUnwrap(gpu.makeTexture(descriptor: lumaDesc))
        let chroma = try XCTUnwrap(gpu.makeTexture(descriptor: chromaDesc))

        var slot = BurstTextureSlot(lumaTex: luma, chromaTex: chroma)
        slot.attitudeQuat = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        slot.intrinsics = matrix_identity_float3x3

        let identityH = PrivateBurstTextureRingBuffer.computeHomography(from: slot, to: slot)
        assertMatrixNear(identityH, matrix_identity_float3x3, tol: 1e-5)

        let fx: Float = 3000
        let fy: Float = 3000
        let cx: Float = 1920
        let cy: Float = 1080
        let k = matrix_float3x3(rows: [
            SIMD3<Float>(fx, 0, cx),
            SIMD3<Float>(0, fy, cy),
            SIMD3<Float>(0, 0, 1),
        ])

        var ref = slot
        ref.intrinsics = k
        var src = slot
        src.intrinsics = k
        let angle: Float = .pi / 2
        src.attitudeQuat = simd_quatf(angle: angle, axis: SIMD3<Float>(0, 0, 1))

        let relQuat = ref.attitudeQuat * src.attitudeQuat.inverse
        let expected = k * matrix_float3x3(relQuat) * k.inverse
        let actual = PrivateBurstTextureRingBuffer.computeHomography(from: src, to: ref)
        assertMatrixNear(actual, expected, tol: 1e-3)
    }
}

private func assertMatrixNear(_ lhs: matrix_float3x3, _ rhs: matrix_float3x3, tol: Float) {
    for column in 0..<3 {
        for row in 0..<3 {
            let delta = abs(lhs[column][row] - rhs[column][row])
            XCTAssertLessThan(delta, tol, "matrix mismatch at (\(row),\(column))")
        }
    }
}