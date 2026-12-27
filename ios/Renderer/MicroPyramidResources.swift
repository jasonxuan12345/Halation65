import Foundation
import Metal
import QuartzCore

struct HistogramSnapshot: Codable {
    let frameSequenceId: UInt32
    let slotIndex: Int
    let totalPixels: UInt64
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
    static let photoPreviewWidth = 1440
    static let photoPreviewHeight = 1080
    static let histogramBins = 256
    static let sourceWidth = 3840
    static let sourceHeight = 2160
    static let expectedHistogramPixels = UInt64(sourceWidth * sourceHeight)
    static let awbGridWidth = 32
    static let awbGridHeight = 18
    static let awbGridCount = 576
    static let chromaHistWidth = 480
    static let chromaHistHeight = 270
    static let lutGrainSide = 512
    static let lutGrainLayerCount = 16

    let texPyr0A: MTLTexture
    let texPyr0B: MTLTexture
    let texPyr0C: MTLTexture
    let texPreview1080p: MTLTexture
    let texPreviewPhoto4x3: MTLTexture
    let texBlueNoise: MTLTexture
    let texFilmGrain: MTLTexture
    let texLutGrain: MTLTexture
    let histRingBuffers: [MTLBuffer]
    let spotHistRingBuffers: [MTLBuffer]
    let awbGridRingBuffers: [MTLBuffer]
    var texChromaHistPrev: MTLTexture
    var texChromaHistCurr: MTLTexture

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
            format: .rg16Float, width: Self.pyramid2Width, height: Self.pyramid2Height, label: "Pass0C Halation")
        texPreview1080p = try makePrivateTexture(
            format: .bgr10a2Unorm, width: Self.previewWidth, height: Self.previewHeight, label: "SLC Preview 1080p")
        texPreviewPhoto4x3 = try makePrivateTexture(
            format: .bgr10a2Unorm, width: Self.photoPreviewWidth, height: Self.photoPreviewHeight,
            label: "SLC Preview Photo 4x3")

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

        spotHistRingBuffers = try (0..<3).map { slot in
            guard let buffer = device.makeBuffer(length: histByteLength, options: .storageModeShared) else {
                throw NSError(domain: "Halation65.Pyramid", code: 2)
            }
            buffer.label = "SpotHistRing \(slot)"
            return buffer
        }

        let awbByteLength = Self.awbGridCount * MemoryLayout<SIMD4<Float>>.stride
        awbGridRingBuffers = try (0..<3).map { slot in
            guard let buffer = device.makeBuffer(length: awbByteLength, options: .storageModeShared) else {
                throw NSError(domain: "Halation65.Pyramid", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "无法分配 AWB 网格环形缓冲 \(slot)"])
            }
            buffer.label = "AwbGridRing \(slot)"
            memset(buffer.contents(), 0, awbByteLength)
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
        let noiseBytes = Self.generateTileableBlueNoise64x64()
        noiseBytes.withUnsafeBytes { raw in
            noiseTex.replace(
                region: MTLRegionMake2D(0, 0, 64, 64),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: 64)
        }
        texBlueNoise = noiseTex

        let legacyGrainDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: 256, height: 256, mipmapped: false)
        legacyGrainDesc.storageMode = .shared
        legacyGrainDesc.usage = .shaderRead
        guard let legacyGrainTex = device.makeTexture(descriptor: legacyGrainDesc) else {
            throw NSError(domain: "Halation65.Pyramid", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建胶片颗粒纹理"])
        }
        legacyGrainTex.label = "FilmGrain 256x256"
        let legacyGrainBytes = Self.generateTileableFilmGrain256x256()
        legacyGrainBytes.withUnsafeBytes { raw in
            legacyGrainTex.replace(
                region: MTLRegionMake2D(0, 0, 256, 256),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: 256)
        }
        texFilmGrain = legacyGrainTex

        let lutGrainDesc = MTLTextureDescriptor()
        lutGrainDesc.textureType = .type2DArray
        lutGrainDesc.pixelFormat = .r8Unorm
        lutGrainDesc.width = Self.lutGrainSide
        lutGrainDesc.height = Self.lutGrainSide
        lutGrainDesc.arrayLength = Self.lutGrainLayerCount
        lutGrainDesc.mipmapLevelCount = 1
        lutGrainDesc.storageMode = .shared
        lutGrainDesc.usage = .shaderRead
        guard let lutGrainTex = device.makeTexture(descriptor: lutGrainDesc) else {
            throw NSError(domain: "Halation65.Pyramid", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建 LUT 颗粒纹理"])
        }
        lutGrainTex.label = "LutGrain \(Self.lutGrainLayerCount)x\(Self.lutGrainSide)²"
        let lutGrainBytesPerRow = Self.lutGrainSide
        let lutGrainBytesPerImage = Self.lutGrainSide * Self.lutGrainSide
        for layer in 0..<Self.lutGrainLayerCount {
            let grainBytes = Self.generateLutGrainLayer512x512(layerSeed: Self.lutGrainLayerSeed(layer))
            grainBytes.withUnsafeBytes { raw in
                lutGrainTex.replace(
                    region: MTLRegionMake2D(0, 0, Self.lutGrainSide, Self.lutGrainSide),
                    mipmapLevel: 0,
                    slice: layer,
                    withBytes: raw.baseAddress!,
                    bytesPerRow: lutGrainBytesPerRow,
                    bytesPerImage: lutGrainBytesPerImage)
            }
        }
        texLutGrain = lutGrainTex

        texChromaHistPrev = try makePrivateTexture(
            format: .rgba16Float, width: Self.chromaHistWidth, height: Self.chromaHistHeight,
            label: "ChromaHist Prev")
        texChromaHistCurr = try makePrivateTexture(
            format: .rgba16Float, width: Self.chromaHistWidth, height: Self.chromaHistHeight,
            label: "ChromaHist Curr")
    }

    func swapChromaHist() {
        swap(&texChromaHistPrev, &texChromaHistCurr)
    }

    // Caller owns this frame slot until the corresponding GPU command completes
    // and this CPU read finishes. Never infer completion from in-flight counts.
    func readHistogram(slot: Int, frameSequenceId: UInt32) -> HistogramSnapshot {
        let start = CACurrentMediaTime()
        let ptr = histRingBuffers[slot].contents().bindMemory(to: UInt32.self, capacity: Self.histogramBins)
        let summary = HistogramStatistics.evaluate(UnsafeBufferPointer(start: ptr, count: Self.histogramBins))
        let elapsedUs = (CACurrentMediaTime() - start) * 1_000_000.0
        return HistogramSnapshot(
            frameSequenceId: frameSequenceId,
            slotIndex: slot,
            totalPixels: summary.total,
            yP50: summary.values[0], yP95: summary.values[1], yP99: summary.values[2], yP999: summary.values[3],
            readbackMicroseconds: elapsedUs)
    }

    // Deterministic 64x64 tileable high-frequency noise (void-and-cluster style rank permutation).
    static func generateTileableBlueNoise64x64() -> [UInt8] {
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

    static func lutGrainLayerSeed(_ layer: Int) -> UInt32 {
        UInt32(truncatingIfNeeded: layer) &* 0x9E37_79B9 &+ 0x51_2A_8F_12
    }

    /// Deterministic 256×256 tileable band-limited cluster grain (~1.5–2 px correlation).
    static func generateTileableFilmGrain256x256() -> [UInt8] {
        let n = 256
        let count = n * n
        var white = [Float](repeating: 0, count: count)
        var rx: UInt32 = 0x8f3a2c19
        var ry: UInt32 = 0x6d4e7b01
        for i in 0..<count {
            rx &+= 3_242_174_889
            ry &+= 2_447_445_414
            white[i] = Float(rx) * (1.0 / Float(UInt32.max))
        }
        let k: [Float] = [1, 2, 1, 2, 4, 2, 1, 2, 1].map { $0 / 16.0 }
        var filtered = [Float](repeating: 0, count: count)
        for y in 0..<n {
            for x in 0..<n {
                var sum: Float = 0
                for dy in -1...1 {
                    let yy = (y + dy + n) % n
                    for dx in -1...1 {
                        let xx = (x + dx + n) % n
                        sum += white[yy * n + xx] * k[(dy + 1) * 3 + (dx + 1)]
                    }
                }
                filtered[y * n + x] = sum
            }
        }
        let mean = filtered.reduce(0, +) / Float(count)
        var varAcc: Float = 0
        for v in filtered { varAcc += (v - mean) * (v - mean) }
        let std = sqrt(varAcc / Float(count))
        let scale: Float = 42
        return filtered.map { v in
            let u = (v - mean) / std * scale + 128
            return UInt8(min(255, max(0, Int(round(u)))))
        }
    }

    private static func lutGrainXorShift32(_ seed: UInt32) -> UInt32 {
        var x = seed
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        return x
    }

    /// Deterministic 512×512 tileable isotropic multi-scale grain for one atlas layer.
    static func generateLutGrainLayer512x512(layerSeed: UInt32) -> [UInt8] {
        let n = lutGrainSide
        let count = n * n
        var white = [Float](repeating: 0, count: count)
        for y in 0..<n {
            for x in 0..<n {
                var s = layerSeed
                s ^= UInt32(truncatingIfNeeded: x) &* 0x85EB_CA6B
                s ^= UInt32(truncatingIfNeeded: y) &* 0xC2B2AE35
                s &+= 0x9E37_79B9
                let u = lutGrainXorShift32(s)
                white[y * n + x] = Float(u) * (1.0 / Float(UInt32.max))
            }
        }
        let fineW: [Float] = [1, 2, 1].map { $0 / 4 }
        let midW: [Float] = [1, 4, 6, 4, 1].map { $0 / 16 }
        func separableToroidal(_ src: [Float], weights: [Float]) -> [Float] {
            let r = weights.count / 2
            var horiz = [Float](repeating: 0, count: count)
            for y in 0..<n {
                for x in 0..<n {
                    var sum: Float = 0
                    for k in 0..<weights.count {
                        let xx = (x + k - r + n) % n
                        sum += src[y * n + xx] * weights[k]
                    }
                    horiz[y * n + x] = sum
                }
            }
            var out = [Float](repeating: 0, count: count)
            for y in 0..<n {
                for x in 0..<n {
                    var sum: Float = 0
                    for k in 0..<weights.count {
                        let yy = (y + k - r + n) % n
                        sum += horiz[yy * n + x] * weights[k]
                    }
                    out[y * n + x] = sum
                }
            }
            return out
        }
        let fine = separableToroidal(white, weights: fineW)
        let mid = separableToroidal(fine, weights: midW)
        let coarse = separableToroidal(mid, weights: fineW)
        var combined = [Float](repeating: 0, count: count)
        for i in 0..<count {
            combined[i] = fine[i] * 0.45 + mid[i] * 0.35 + coarse[i] * 0.20
        }
        let mean = combined.reduce(0, +) / Float(count)
        var varAcc: Float = 0
        for v in combined { varAcc += (v - mean) * (v - mean) }
        let std = sqrt(varAcc / Float(count))
        let scale: Float = 42
        return combined.map { v in
            let u = (v - mean) / std * scale + 128
            return UInt8(min(255, max(0, Int(round(u)))))
        }
    }

    /// Neighbor vs distant sample correlation (wiring sanity for multi-scale grain).
    static func lutGrainNeighborCorrelation(layerSeed: UInt32) -> Float {
        let bytes = generateLutGrainLayer512x512(layerSeed: layerSeed)
        let n = lutGrainSide
        func centered(_ x: Int, _ y: Int) -> Float {
            Float(bytes[(y & (n - 1)) * n + (x & (n - 1))]) / 255.0 - 0.5
        }
        var nearSum: Float = 0
        var farSum: Float = 0
        let count = 2048
        var sx = layerSeed
        var sy = layerSeed &+ 0x51_2A_8F_12
        for _ in 0..<count {
            sx &+= 0x9E37_79B9
            sy &+= 0x85_EB_CA_6B
            let x = Int(sx >> 16) & (n - 1)
            let y = Int(sy >> 16) & (n - 1)
            nearSum += centered(x, y) * centered(x + 1, y)
            farSum += centered(x, y) * centered(x + 16, y + 16)
        }
        return nearSum / Float(count) - farSum / Float(count)
    }
}
