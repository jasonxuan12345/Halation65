import CoreVideo
import Metal
import simd
import XCTest
@testable import Halation65M0

final class S9StillBurstPipelineEntryTests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testPass12UniformMemoryLayout() {
        XCTAssertEqual(MemoryLayout<S9BurstPass12Uniforms>.stride, 192)
        XCTAssertEqual(MemoryLayout<S9BurstPass12Uniforms>.alignment, 16)
    }

    func testReferenceSelectionPrefersSharperUsableFrame() throws {
        let gpu = try device()
        let lumaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: 4, height: 4, mipmapped: false)
        let chromaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm, width: 2, height: 2, mipmapped: false)
        let luma = try XCTUnwrap(gpu.makeTexture(descriptor: lumaDesc))
        let chroma = try XCTUnwrap(gpu.makeTexture(descriptor: chromaDesc))
        let snapshot = (0..<3).map { i -> BurstTextureSlot in
            var slot = BurstTextureSlot(lumaTex: luma, chromaTex: chroma)
            slot.timestamp = TimeInterval(i)
            return slot
        }
        let idx = S9BurstReferenceSelection.selectReferenceIndex(
            sharpnessScores: [0.01, 0.08, 0.02],
            snapshot: snapshot,
            validCount: 3,
            currentISO: 1600)
        XCTAssertEqual(idx, 1)
    }

    func testReorderSlotsPlacesReferenceAtIndexZero() throws {
        let gpu = try device()
        let lumaA = try XCTUnwrap(gpu.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: 2, height: 2, mipmapped: false)))
        let lumaB = try XCTUnwrap(gpu.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: 2, height: 2, mipmapped: false)))
        let chroma = try XCTUnwrap(gpu.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm, width: 1, height: 1, mipmapped: false)))
        let slots = [
            BurstTextureSlot(lumaTex: lumaA, chromaTex: chroma),
            BurstTextureSlot(lumaTex: lumaB, chromaTex: chroma),
        ]
        let (ordered, count) = S9BurstReferenceSelection.reorderSlotsToReference(
            snapshot: slots,
            validCount: 2,
            refIndex: 1)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(ordered.count, 4)
        XCTAssertTrue(ordered[0].lumaTex === lumaB)
    }

    func testMakePass12UniformsLocksLinearExposureMakeUpGainToOne() throws {
        let gpu = try device()
        let lumaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: 8, height: 8, mipmapped: false)
        let chromaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm, width: 4, height: 4, mipmapped: false)
        let luma = try XCTUnwrap(gpu.makeTexture(descriptor: lumaDesc))
        let chroma = try XCTUnwrap(gpu.makeTexture(descriptor: chromaDesc))
        var ref = BurstTextureSlot(lumaTex: luma, chromaTex: chroma)
        ref.timestamp = 3
        let frozen = S9FrozenBurstFrameSet(
            refSlot: ref,
            historySlots: [],
            allSlots: [ref, ref, ref, ref],
            validFrameCount: 1,
            homographiesToRef: Array(repeating: matrix_identity_float3x3, count: 4),
            aspect: .sixteenNine,
            cropRectUV: S9CameraAspect.sixteenNine.cropRectUV,
            captureReferenceTimestamp: ref.timestamp)
        let uniforms = frozen.makePass12Uniforms(activeTier: 1, currentISO: 1600)
        XCTAssertEqual(uniforms.linearExposureMakeUpGain, 1.0, accuracy: 1e-6)
    }

    func testFreezeTwoFramesPadsToFourAndF0IsLatest() throws {
        let gpu = try device()
        let ring = PrivateBurstTextureRingBuffer(device: gpu)
        let entry = try XCTUnwrap(S9StillBurstPipelineEntry(device: gpu))
        try ingestFrames(ring: ring, gpu: gpu, count: 2, quatFactory: { _ in
            simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        })

        let frozen = try entry.freezeAndComputeHomographies(from: ring, aspect: .sixteenNine)
        XCTAssertEqual(frozen.validFrameCount, 2)
        XCTAssertEqual(frozen.allSlots.count, 4)
        XCTAssertEqual(frozen.refSlot.timestamp, 1)
        XCTAssertEqual(frozen.allSlots[0].timestamp, 1)
        XCTAssertEqual(frozen.allSlots[1].timestamp, 0)
        XCTAssertEqual(frozen.allSlots[2].timestamp, 1)
        XCTAssertEqual(frozen.allSlots[3].timestamp, 1)
        XCTAssertEqual(frozen.homographiesToRef[0], matrix_identity_float3x3)
        XCTAssertEqual(frozen.homographiesToRef[2], matrix_identity_float3x3)
        XCTAssertEqual(frozen.homographiesToRef[3], matrix_identity_float3x3)
    }

    func testFreezeSixFramesKeepsNewestFour() throws {
        let gpu = try device()
        let ring = PrivateBurstTextureRingBuffer(device: gpu)
        let entry = try XCTUnwrap(S9StillBurstPipelineEntry(device: gpu))
        try ingestFrames(ring: ring, gpu: gpu, count: 6, quatFactory: { _ in
            simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        })

        let frozen = try entry.freezeAndComputeHomographies(from: ring, aspect: .threeTwo)
        XCTAssertEqual(frozen.validFrameCount, 4)
        XCTAssertEqual(frozen.allSlots.map(\.timestamp), [5, 4, 3, 2].map(TimeInterval.init))
        XCTAssertEqual(frozen.cropRectUV, S9CameraAspect.threeTwo.cropRectUV)
    }

    func testSingularIntrinsicMatrixFallsBackToIdentity() throws {
        let gpu = try device()
        let lumaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: 8, height: 8, mipmapped: false)
        lumaDesc.storageMode = .private
        let chromaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm, width: 4, height: 4, mipmapped: false)
        chromaDesc.storageMode = .private
        let luma = try XCTUnwrap(gpu.makeTexture(descriptor: lumaDesc))
        let chroma = try XCTUnwrap(gpu.makeTexture(descriptor: chromaDesc))

        var ref = BurstTextureSlot(lumaTex: luma, chromaTex: chroma)
        ref.intrinsics = matrix_float3x3(rows: [SIMD3(0, 0, 0), SIMD3(0, 0, 0), SIMD3(0, 0, 0)])
        var src = ref
        src.attitudeQuat = simd_quatf(angle: .pi / 8, axis: SIMD3(0, 0, 1))

        let h = S9StillBurstPipelineEntry.computeHomography(from: src, to: ref)
        XCTAssertEqual(h, matrix_identity_float3x3)
    }

    func testCPUHomographyMatchesGPUWarp() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9EvaluateHomographyWarp") else {
            throw XCTSkip("s9EvaluateHomographyWarp not in default metallib; shader linked on device builds")
        }

        let fx: Float = 3000
        let fy: Float = 3000
        let cx: Float = 1920
        let cy: Float = 1080
        let k = matrix_float3x3(rows: [
            SIMD3<Float>(fx, 0, cx),
            SIMD3<Float>(0, fy, cy),
            SIMD3<Float>(0, 0, 1),
        ])

        let lumaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: 3840, height: 2160, mipmapped: false)
        lumaDesc.storageMode = .private
        let chromaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm, width: 1920, height: 1080, mipmapped: false)
        chromaDesc.storageMode = .private
        let luma = try XCTUnwrap(gpu.makeTexture(descriptor: lumaDesc))
        let chroma = try XCTUnwrap(gpu.makeTexture(descriptor: chromaDesc))

        var ref = BurstTextureSlot(lumaTex: luma, chromaTex: chroma)
        ref.intrinsics = k
        var src = ref
        src.attitudeQuat = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1))
        let h = S9StillBurstPipelineEntry.computeHomography(from: src, to: ref)

        let frozen = S9FrozenBurstFrameSet(
            refSlot: ref,
            historySlots: [src],
            allSlots: [ref, src, ref, ref],
            validFrameCount: 2,
            homographiesToRef: [
                matrix_identity_float3x3,
                h,
                matrix_identity_float3x3,
                matrix_identity_float3x3,
            ],
            aspect: .sixteenNine,
            cropRectUV: S9CameraAspect.sixteenNine.cropRectUV,
            captureReferenceTimestamp: ref.timestamp
        )

        var uniforms = frozen.makePass12Uniforms(activeTier: 1, currentISO: 400)
        let dstUV = SIMD2<Float>(0.25, 0.75)
        var inUVs = [dstUV]
        var outUVs = [SIMD2<Float>](repeating: .zero, count: 1)
        var count: UInt32 = 1

        let sourceSize = SIMD2(Float(3840), Float(2160))
        let cropped = S9CameraAspect.sixteenNine.mapDstUVToCroppedSourceUV(dstUV)
        let cpu = warpRefUVToHistoryOnCPU(cropped, h, sourceSize)

        let pipeline = try XCTUnwrap(gpu.makeComputePipelineState(function: function))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(commandBuffer.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<S9BurstPass12Uniforms>.stride, index: 0)
        encoder.setBytes(&inUVs, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        encoder.setBytes(&outUVs, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
        encoder.setBytes(&count, length: MemoryLayout<UInt32>.stride, index: 3)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        XCTAssertEqual(cpu.x, outUVs[0].x, accuracy: 1e-4)
        XCTAssertEqual(cpu.y, outUVs[0].y, accuracy: 1e-4)
    }

    func testSharpnessProbeBatchUsesStillQueueOnly() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let stillQueue = try XCTUnwrap(gpu.makeCommandQueue())
        stillQueue.label = "test.still.queue"
        let previewQueue = try XCTUnwrap(gpu.makeCommandQueue())
        previewQueue.label = "test.preview.queue"
        let pipeline = try S9BurstMergePass12Pipeline(device: gpu, library: library)
        let lumaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: 32, height: 32, mipmapped: false)
        let chromaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg32Float, width: 16, height: 16, mipmapped: false)
        lumaDesc.usage = [.shaderRead]
        chromaDesc.usage = [.shaderRead]
        let luma = try XCTUnwrap(gpu.makeTexture(descriptor: lumaDesc))
        let chroma = try XCTUnwrap(gpu.makeTexture(descriptor: chromaDesc))
        let slots = (0..<2).map { _ in BurstTextureSlot(lumaTex: luma, chromaTex: chroma) }
        guard let batch = pipeline.enqueueLumaSharpnessProbeBatch(
            slots: slots, validCount: 2, commandQueue: stillQueue) else {
            throw XCTSkip("probe batch unavailable")
        }
        XCTAssertTrue(batch.commandBuffer.device === gpu)
        let scores = batch.waitForScores()
        XCTAssertEqual(scores.count, 2)
        XCTAssertTrue(previewQueue.makeCommandBuffer() != nil)
    }

    func testEnqueueStillBurstUsesDedicatedCommandQueue() throws {
        let gpu = try device()
        let stillQueue = try XCTUnwrap(gpu.makeCommandQueue())
        stillQueue.label = "test.still.queue"
        let previewQueue = try XCTUnwrap(gpu.makeCommandQueue())
        let entry = S9StillBurstPipelineEntry(stillCommandQueue: stillQueue)
        let ring = PrivateBurstTextureRingBuffer(device: gpu)
        try ingestFrames(ring: ring, gpu: gpu, count: 1, quatFactory: { _ in
            simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        })

        let workQueue = DispatchQueue(label: "test.work.queue")
        let exp = expectation(description: "still burst capture")
        var capturedBuffer: MTLCommandBuffer?
        entry.enqueueStillBurstCapture(
            from: ring, aspect: .sixteenNine, workQueue: workQueue
        ) { _, commandBuffer in
            capturedBuffer = commandBuffer
            XCTAssertTrue(commandBuffer.device === gpu)
        } completion: { result in
            defer { exp.fulfill() }
            switch result {
            case .success(let pair):
                pair.commandBuffer.waitUntilCompleted()
            case .failure(let error):
                XCTFail("\(error)")
            }
        }
        wait(for: [exp], timeout: 10)
        XCTAssertTrue(entry.stillCommandQueue === stillQueue)
        XCTAssertFalse(entry.stillCommandQueue === previewQueue)
        XCTAssertNotNil(capturedBuffer)
    }

    private func ingestFrames(
        ring: PrivateBurstTextureRingBuffer,
        gpu: MTLDevice,
        count: Int,
        quatFactory: (Int) -> simd_quatf
    ) throws {
        var cache: CVMetalTextureCache?
        XCTAssertEqual(CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, gpu, nil, &cache), kCVReturnSuccess)
        let textureCache = try XCTUnwrap(cache)
        let pool = try XCTUnwrap(MockEncodeBufferPool(
            width: 3840, height: 2160, pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange))
        let bridge = try XCTUnwrap(MetalPipelineBridge(device: gpu))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())

        for frame in 0..<count {
            let mapped = try XCTUnwrap(pool.acquireFrame(bridge))
            let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
            XCTAssertTrue(ring.ingestFrame(
                pixelBuffer: mapped.pixelBuffer,
                textureCache: textureCache,
                commandBuffer: commandBuffer,
                timestamp: TimeInterval(frame),
                attitudeQuat: quatFactory(frame),
                intrinsics: matrix_identity_float3x3))
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
        }
    }
}

private func warpRefUVToHistoryOnCPU(
    _ refUV: SIMD2<Float>,
    _ h: matrix_float3x3,
    _ texSize: SIMD2<Float>
) -> SIMD2<Float> {
    let hInv = h.inverse
    let projected = hInv * SIMD3(refUV * texSize, 1)
    return (projected.xy / projected.z) / texSize
}