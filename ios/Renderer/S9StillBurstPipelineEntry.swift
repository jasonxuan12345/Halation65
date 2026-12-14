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

    func freezeAndComputeHomographies(
        from ringBuffer: PrivateBurstTextureRingBuffer,
        aspect: S9CameraAspect
    ) throws -> S9FrozenBurstFrameSet {
        let snapshot = ringBuffer.snapshotSlots()
        ringBuffer.freezeSlots(for: 0.035)
        guard let refSlot = snapshot.first else {
            throw S9DualPathError.noBurstFramesAvailable
        }

        let validFrameCount = snapshot.count
        var allSlots = snapshot
        while allSlots.count < PrivateBurstTextureRingBuffer.defaultCapacity {
            allSlots.append(refSlot)
        }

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
            cropRectUV: aspect.cropRectUV
        )
    }

    @discardableResult
    func enqueueStillBurstCapture(
        from ringBuffer: PrivateBurstTextureRingBuffer,
        aspect: S9CameraAspect,
        encode: (S9FrozenBurstFrameSet, MTLCommandBuffer) throws -> Void
    ) throws -> (snapshot: S9FrozenBurstFrameSet, commandBuffer: MTLCommandBuffer) {
        let snapshot = try freezeAndComputeHomographies(from: ringBuffer, aspect: aspect)
        guard let commandBuffer = stillCommandQueue.makeCommandBuffer() else {
            throw S9DualPathError.textureAllocationFailed
        }
        try encode(snapshot, commandBuffer)
        commandBuffer.commit()
        return (snapshot, commandBuffer)
    }
}