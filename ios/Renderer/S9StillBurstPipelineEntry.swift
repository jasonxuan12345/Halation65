import Foundation
import Metal
import simd

struct S9FrozenBurstFrameSet: @unchecked Sendable {
    let refSlot: BurstTextureSlot
    let historySlots: [BurstTextureSlot]
    let allSlots: [BurstTextureSlot]
    let validFrameCount: Int
    let homographiesToRef: [matrix_float3x3]
    let aspect: S9CameraAspect
    let cropRectUV: SIMD4<Float>
    let captureReferenceTimestamp: TimeInterval

    func makePass12Uniforms(
        activeTier: UInt32,
        currentISO: Float,
        desharpStrength: Float = 0.25
    ) -> S9BurstPass12Uniforms {
        let hs = homographiesToRef
        let ref = refSlot.lumaTex
        return S9BurstPass12Uniforms(
            H1to0: hs[1],
            H2to0: hs[2],
            H3to0: hs[3],
            cropRectUV: cropRectUV,
            sourceSize: SIMD2(Float(ref.width), Float(ref.height)),
            validFrameCount: UInt32(validFrameCount),
            activeTier: activeTier,
            currentISO: currentISO,
            linearExposureMakeUpGain: 1.0,
            desharpStrength: desharpStrength,
            _pad0: 0
        )
    }

    func shadowLiftParam(from exposureAE: ExposureAEController?) -> Float {
        exposureAE?.shadowLiftSample(at: refSlot.timestamp, idtMode: 3) ?? 0
    }
}

final class S9StillBurstPipelineEntry: @unchecked Sendable {
    let stillCommandQueue: MTLCommandQueue
    weak var pass12Pipeline: S9BurstMergePass12Pipeline?

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue() else { return nil }
        stillCommandQueue = queue
        stillCommandQueue.label = "halation65.stillBurst"
    }

    init(stillCommandQueue: MTLCommandQueue) {
        self.stillCommandQueue = stillCommandQueue
    }

    private static func normalizedQuat(_ q: simd_quatf) -> simd_quatf {
        let len = simd_length(q.vector)
        guard len > 1e-8 else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        return simd_quatf(vector: q.vector / len)
    }

    static func computeHomography(from srcSlot: BurstTextureSlot, to refSlot: BurstTextureSlot) -> matrix_float3x3 {
        let q0 = normalizedQuat(refSlot.attitudeQuat)
        let qi = normalizedQuat(srcSlot.attitudeQuat)
        let relQuat = q0 * qi.inverse
        let rotation = matrix_float3x3(relQuat)
        let k = refSlot.intrinsics
        guard abs(simd_determinant(k)) > 1e-6 else {
            return matrix_identity_float3x3
        }
        return k * rotation * k.inverse
    }

    private func buildFrozenBurstFrameSet(
        snapshot: [BurstTextureSlot],
        validFrameCount: Int,
        sharpness: [Float],
        aspect: S9CameraAspect,
        currentISO: Float
    ) -> S9FrozenBurstFrameSet {
        let refIndex = S9BurstReferenceSelection.selectReferenceIndex(
            sharpnessScores: sharpness,
            snapshot: snapshot,
            validCount: validFrameCount,
            currentISO: currentISO)

        let (allSlots, _) = S9BurstReferenceSelection.reorderSlotsToReference(
            snapshot: snapshot,
            validCount: validFrameCount,
            refIndex: refIndex)
        let refSlot = allSlots[0]

        var homographiesToRef: [matrix_float3x3] = []
        homographiesToRef.reserveCapacity(allSlots.count)
        for index in allSlots.indices {
            if index == 0 {
                homographiesToRef.append(matrix_identity_float3x3)
            } else if index < validFrameCount {
                homographiesToRef.append(Self.computeHomography(from: allSlots[index], to: refSlot))
            } else {
                homographiesToRef.append(matrix_identity_float3x3)
            }
        }

        let historyStart = 1
        let historyEnd = min(PrivateBurstTextureRingBuffer.defaultCapacity, allSlots.count)
        let historySlots = Array(allSlots[historyStart..<historyEnd])

        return S9FrozenBurstFrameSet(
            refSlot: refSlot,
            historySlots: historySlots,
            allSlots: allSlots,
            validFrameCount: validFrameCount,
            homographiesToRef: homographiesToRef,
            aspect: aspect,
            cropRectUV: aspect.cropRectUV,
            captureReferenceTimestamp: refSlot.timestamp
        )
    }

    func freezeAndComputeHomographies(
        from ringBuffer: PrivateBurstTextureRingBuffer,
        aspect: S9CameraAspect,
        currentISO: Float = 400
    ) throws -> S9FrozenBurstFrameSet {
        let snapshot = ringBuffer.snapshotSlots()
        guard snapshot.first != nil else {
            throw S9DualPathError.noBurstFramesAvailable
        }
        let validFrameCount = snapshot.count
        ringBuffer.freezeSlots(for: 0.035)
        let sharpness = Array(repeating: Float(0), count: validFrameCount)
        return buildFrozenBurstFrameSet(
            snapshot: snapshot,
            validFrameCount: validFrameCount,
            sharpness: sharpness,
            aspect: aspect,
            currentISO: currentISO)
    }

    func cancelProbeRetention(on ringBuffer: PrivateBurstTextureRingBuffer) {
        ringBuffer.releaseProbeRetention()
    }

    func enqueueStillBurstCapture(
        from ringBuffer: PrivateBurstTextureRingBuffer,
        aspect: S9CameraAspect,
        currentISO: Float = 400,
        workQueue: DispatchQueue,
        encode: @escaping (S9FrozenBurstFrameSet, MTLCommandBuffer) throws -> Void,
        completion: @escaping (Result<(snapshot: S9FrozenBurstFrameSet, commandBuffer: MTLCommandBuffer), Error>) -> Void
    ) {
        let snapshot = ringBuffer.snapshotSlots()
        guard snapshot.first != nil else {
            completion(.failure(S9DualPathError.noBurstFramesAvailable))
            return
        }
        let validFrameCount = snapshot.count

        if let pass12Pipeline, validFrameCount > 1,
           let _ = pass12Pipeline.enqueueLumaSharpnessProbeBatch(
               slots: snapshot,
               validCount: validFrameCount,
               commandQueue: stillCommandQueue,
               onCompleted: { [weak self] batch in
                   workQueue.async {
                       guard let self else {
                           ringBuffer.releaseProbeRetention()
                           completion(.failure(S9DualPathError.textureAllocationFailed))
                           return
                       }
                       do {
                           let sharpness = batch.readScoresAfterGPUCompletion()
                           let frozen = self.buildFrozenBurstFrameSet(
                               snapshot: snapshot,
                               validFrameCount: validFrameCount,
                               sharpness: sharpness,
                               aspect: aspect,
                               currentISO: currentISO)
                           guard let commandBuffer = self.stillCommandQueue.makeCommandBuffer() else {
                               ringBuffer.releaseProbeRetention()
                               throw S9DualPathError.textureAllocationFailed
                           }
                           try encode(frozen, commandBuffer)
                           ringBuffer.scheduleSnapshotReleaseWhenCommandBufferCompletes(commandBuffer)
                           commandBuffer.commit()
                           completion(.success((frozen, commandBuffer)))
                       } catch {
                           ringBuffer.releaseProbeRetention()
                           completion(.failure(error))
                       }
                   }
               }) {
            ringBuffer.beginSnapshotRetentionForStillCapture()
            return
        }

        workQueue.async { [weak self] in
            guard let self else {
                completion(.failure(S9DualPathError.textureAllocationFailed))
                return
            }
            do {
                ringBuffer.beginSnapshotRetentionForStillCapture()
                let sharpness = Array(repeating: Float(0), count: validFrameCount)
                let frozen = self.buildFrozenBurstFrameSet(
                    snapshot: snapshot,
                    validFrameCount: validFrameCount,
                    sharpness: sharpness,
                    aspect: aspect,
                    currentISO: currentISO)
                guard let commandBuffer = self.stillCommandQueue.makeCommandBuffer() else {
                    ringBuffer.releaseProbeRetention()
                    throw S9DualPathError.textureAllocationFailed
                }
                try encode(frozen, commandBuffer)
                ringBuffer.scheduleSnapshotReleaseWhenCommandBufferCompletes(commandBuffer)
                commandBuffer.commit()
                completion(.success((frozen, commandBuffer)))
            } catch {
                ringBuffer.releaseProbeRetention()
                completion(.failure(error))
            }
        }
    }
}