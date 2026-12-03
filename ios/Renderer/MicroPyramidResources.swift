import Foundation
import Metal
import QuartzCore

struct HistogramSnapshot: Codable {
    let frameSequenceId: UInt32
    let slotIndex: Int
    let totalPixels: UInt32
    let yP50: Float
    let yP95: Float
    let yP99: Float
    let yP999: Float
    let readbackMicroseconds: Double
}

final class MicroPyramidResources {
    static let pyramid0Width = 640
    static let pyramid0Height = 360
    static let pyramid1Width = 320
    static let pyramid1Height = 180
    static let pyramid2Width = 160
    static let pyramid2Height = 90
    static let previewWidth = 1920
    static let previewHeight = 1080
    static let histogramBins = 256
    static let expectedHistogramPixels = UInt32(pyramid0Width * pyramid0Height)

    let texPyr0A: MTLTexture
    let texPyr0B: MTLTexture
    let texPyr0C: MTLTexture
    let texPreview1080p: MTLTexture
    let texBlueNoise: MTLTexture
    let histRingBuffers: [MTLBuffer]

    init(device: MTLDevice) throws {
        func makePrivateTexture(format: MTLPixelFormat, width: Int, height: Int, label: String) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite]
            guard let tex = device.makeTexture(descriptor: desc) else {
                throw NSError(domain: "Halation65.Pyramid", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "无法创建 \(label) 纹理"])
            }
            tex.label = label
            return tex
        }

        texPyr0A = try makePrivateTexture(
            format: .rg11b10Float, width: Self.pyramid0Width, height: Self.pyramid0Height, label: "Pass0A Pyramid")
        texPyr0B = try makePrivateTexture(
            format: .rg11b10Float, width: Self.pyramid1Width, height: Self.pyramid1Height, label: "Pass0B Pyramid")
        texPyr0C = try makePrivateTexture(
            format: .r16Float, width: Self.pyramid2Width, height: Self.pyramid2Height, label: "Pass0C Halation")
        texPreview1080p = try makePrivateTexture(
            format: .bgr10a2Unorm, width: Self.previewWidth, height: Self.previewHeight, label: "SLC Preview 1080p")

        let histByteLength = Self.histogramBins * MemoryLayout<UInt32>.stride
        histRingBuffers = try (0..<3).map { slot in
            guard let buffer = device.makeBuffer(length: histByteLength, options: .storageModeShared) else {
                throw NSError(domain: "Halation65.Pyramid", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "无法分配直方图环形缓冲 \(slot)"])
            }
            buffer.label = "HistRing \(slot)"
            memset(buffer.contents(), 0, histByteLength)
            return buffer
        }

        let noiseDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: 64, height: 64, mipmapped: false)
        noiseDesc.storageMode = .shared
        noiseDesc.usage = .shaderRead
        guard let noiseTex = device.makeTexture(descriptor: noiseDesc) else {
            throw NSError(domain: "Halation65.Pyramid", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建蓝噪声纹理"])
        }
        noiseTex.label = "BlueNoise 64x64"
        var noiseBytes = Self.generateTileableBlueNoise64x64()
        noiseBytes.withUnsafeBytes { raw in
            noiseTex.replace(
                region: MTLRegionMake2D(0, 0, 64, 64),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: 64)
        }
        texBlueNoise = noiseTex
    }

    func readHistogram(slot: Int, frameSequenceId: UInt32) -> HistogramSnapshot {
        let start = CACurrentMediaTime()
        let ptr = histRingBuffers[slot].contents().bindMemory(to: UInt32.self, capacity: Self.histogramBins)
        var total: UInt64 = 0
        for i in 0..<Self.histogramBins {
            total += UInt64(ptr[i])
        }
        let elapsedUs = (CACurrentMediaTime() - start) * 1_000_000.0
        guard total > 0 else {
            return HistogramSnapshot(
                frameSequenceId: frameSequenceId, slotIndex: slot, totalPixels: 0,
                yP50: 0, yP95: 0, yP99: 0, yP999: 0, readbackMicroseconds: elapsedUs)
        }
        let t50 = UInt64(Double(total) * 0.50)
        let t95 = UInt64(Double(total) * 0.95)
        let t99 = UInt64(Double(total) * 0.99)
        let t999 = UInt64(Double(total) * 0.999)
        var acc: UInt64 = 0
        var p50: Float = 1, p95: Float = 1, p99: Float = 1, p999: Float = 1
        var got50 = false, got95 = false, got99 = false, got999 = false
        for i in 0..<Self.histogramBins {
            acc += UInt64(ptr[i])
            let norm = Float(i) / 255.0
            if !got50 && acc >= t50 { p50 = norm; got50 = true }
            if !got95 && acc >= t95 { p95 = norm; got95 = true }
            if !got99 && acc >= t99 { p99 = norm; got99 = true }
            if !got999 && acc >= t999 { p999 = norm; got999 = true; break }
        }
        return HistogramSnapshot(
            frameSequenceId: frameSequenceId,
            slotIndex: slot,
            totalPixels: UInt32(truncatingIfNeeded: total),
            yP50: p50, yP95: p95, yP99: p99, yP999: p999,
            readbackMicroseconds: elapsedUs)
    }

    // Deterministic 64x64 tileable high-frequency noise (void-and-cluster style rank permutation).
    private static func generateTileableBlueNoise64x64() -> [UInt8] {
        let n = 64
        let count = n * n
        var energy = [Float](repeating: 0, count: count)
        var mask = [Bool](repeating: false, count: count)
        var ranks = [Int](repeating: 0, count: count)

        // Build toroidal Gaussian kernel (sigma = 1.5 px)
        let rMax = 6
        let twoSigmaSq: Float = 2.0 * 1.5 * 1.5
        var kernel = [Float](repeating: 0, count: (2 * rMax + 1) * (2 * rMax + 1))
        for dy in -rMax...rMax {
            for dx in -rMax...rMax {
                let d2 = Float(dx * dx + dy * dy)
                kernel[(dy + rMax) * (2 * rMax + 1) + (dx + rMax)] = exp(-d2 / twoSigmaSq)
            }
        }

        func splat(_ x0: Int, _ y0: Int, _ sign: Float) {
            for dy in -rMax...rMax {
                let y = (y0 + dy + n) & (n - 1)
                let kRow = (dy + rMax) * (2 * rMax + 1)
                for dx in -rMax...rMax {
                    let x = (x0 + dx + n) & (n - 1)
                    energy[y * n + x] += sign * kernel[kRow + (dx + rMax)]
                }
            }
        }

        // Seed initial deterministic sparse pattern using R2 sequence
        var rx: UInt32 = 0x12345678
        var ry: UInt32 = 0x9abcdef0
        var ones = 0
        let initialOnes = 64
        while ones < initialOnes {
            rx &+= 3242174889
            ry &+= 2447445414
            let x = Int(rx >> 26)
            let y = Int(ry >> 26)
            let idx = y * n + x
            if !mask[idx] {
                mask[idx] = true
                splat(x, y, 1.0)
                ones += 1
            }
        }

        // Phase 1: rank initial ones by removing tightest cluster
        var tempMask = mask
        var tempEnergy = energy
        for rank in stride(from: initialOnes - 1, through: 0, by: -1) {
            var bestIdx = -1
            var bestVal: Float = -Float.greatestFiniteMagnitude
            for i in 0..<count where tempMask[i] {
                if tempEnergy[i] > bestVal {
                    bestVal = tempEnergy[i]
                    bestIdx = i
                }
            }
            tempMask[bestIdx] = false
            ranks[bestIdx] = rank
            let x0 = bestIdx & (n - 1)
            let y0 = bestIdx >> 6
            for dy in -rMax...rMax {
                let y = (y0 + dy + n) & (n - 1)
                let kRow = (dy + rMax) * (2 * rMax + 1)
                for dx in -rMax...rMax {
                    let x = (x0 + dx + n) & (n - 1)
                    tempEnergy[y * n + x] -= kernel[kRow + (dx + rMax)]
                }
            }
        }

        // Phase 2: progressively insert into largest void
        for rank in initialOnes..<count {
            var bestIdx = -1
            var bestVal: Float = Float.greatestFiniteMagnitude
            for i in 0..<count where !mask[i] {
                if energy[i] < bestVal {
                    bestVal = energy[i]
                    bestIdx = i
                }
            }
            mask[bestIdx] = true
            ranks[bestIdx] = rank
            splat(bestIdx & (n - 1), bestIdx >> 6, 1.0)
        }

        return ranks.map { UInt8(($0 * 256) / count) }
    }
}
