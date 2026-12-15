import Foundation
import Metal
import simd

enum S9BurstReferenceSelection {
    static func gyroStabilityScore(
        slot: BurstTextureSlot,
        snapshot: [BurstTextureSlot],
        validCount: Int
    ) -> Float {
        guard validCount > 1 else { return 1 }
        var maxAngle: Float = 0
        for other in snapshot.prefix(validCount) where other.lumaTex !== slot.lumaTex {
            let rel = slot.attitudeQuat.inverse * other.attitudeQuat
            let angle = 2 * acos(min(1, abs(rel.vector.w)))
            maxAngle = max(maxAngle, angle)
        }
        return 1 / (1 + maxAngle * 180 / .pi)
    }

    /// Higher is sharper; noise-aware via ISO-scaled variance floor.
    static func combineReferenceScore(
        sharpness: Float,
        gyroStability: Float,
        recencyRank: Int,
        validCount: Int,
        currentISO: Float
    ) -> Float {
        let isoScale = min(8, max(0.5, currentISO / 400))
        let noiseFloor = (0.00002 as Float) * isoScale
        let sharpTerm = max(0, sharpness - noiseFloor)
        let recency = Float(validCount - recencyRank) / Float(max(validCount, 1))
        return sharpTerm * gyroStability + recency * 1e-4
    }

    static func selectReferenceIndex(
        sharpnessScores: [Float],
        snapshot: [BurstTextureSlot],
        validCount: Int,
        currentISO: Float
    ) -> Int {
        guard validCount > 0 else { return 0 }
        var best = 0
        var bestScore = -Float.greatestFiniteMagnitude
        for i in 0..<validCount {
            let gyro = gyroStabilityScore(slot: snapshot[i], snapshot: snapshot, validCount: validCount)
            let score = combineReferenceScore(
                sharpness: i < sharpnessScores.count ? sharpnessScores[i] : 0,
                gyroStability: gyro,
                recencyRank: i,
                validCount: validCount,
                currentISO: currentISO)
            if score > bestScore {
                bestScore = score
                best = i
            }
        }
        return best
    }

    static func reorderSlotsToReference(
        snapshot: [BurstTextureSlot],
        validCount: Int,
        refIndex: Int
    ) -> ([BurstTextureSlot], Int) {
        guard refIndex > 0, refIndex < validCount else {
            var padded = snapshot
            let ref = snapshot[0]
            while padded.count < PrivateBurstTextureRingBuffer.defaultCapacity {
                padded.append(ref)
            }
            return (padded, validCount)
        }
        var ordered: [BurstTextureSlot] = []
        ordered.reserveCapacity(PrivateBurstTextureRingBuffer.defaultCapacity)
        ordered.append(snapshot[refIndex])
        for i in 0..<validCount where i != refIndex {
            ordered.append(snapshot[i])
        }
        let ref = ordered[0]
        while ordered.count < PrivateBurstTextureRingBuffer.defaultCapacity {
            ordered.append(ref)
        }
        return (ordered, validCount)
    }
}