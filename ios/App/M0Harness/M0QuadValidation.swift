import Foundation
import Metal

struct M0QuadValidation: Encodable {
    struct Block: Encodable {
        let destination: [Int]
        let sources: [[UInt32]]
        let quad: UInt32
        let lanes: [UInt32]
        let expected: [Float]
        let shuffled: [Float]
        let corrected: [Float]
        let writes: UInt32
    }

    struct Output: Encodable {
        struct Mismatch: Encodable {
            let destination: [Int]
            let expectedUV: [Int]
            let rawUV: [UInt32]
            let expectedRGB: [Int]
            let rawRGBA: [UInt32]
        }

        let format: String
        let blocksChecked: Int
        let maxUVErrorLSB: Int
        let maxPreviewErrorLSB: Int
        let lsbAlignmentViolations: Int
        let firstMismatch: Mismatch?
        let passed: Bool
    }

    let original: QuadShuffleSelfTestResult
    let corrected: QuadShuffleSelfTestResult
    let blocks: [Block]
    let outputs: [Output]
    let passed: Bool

    static func run(
        device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary,
        shuffleFunction: MTLFunction, mapper: MetalPipelineBridge, preview: MTLTexture,
        pool10Bit: MockEncodeBufferPool, pool8Bit: MockEncodeBufferPool
    ) throws -> Self {
        let shuffle = try device.makeComputePipelineState(function: shuffleFunction)
        let blocks = try checkGrid(device: device, queue: queue, pipeline: shuffle)
        let tolerance: Float = 0.0001
        let originalError = blocks.map { error($0.shuffled, expected: $0.expected) }.max()!
        let correctedError = blocks.map { error($0.corrected, expected: $0.expected) }.max()!
        let writesMatch = blocks.allSatisfy { $0.writes == 1 }
        let original = QuadShuffleSelfTestResult(
            passed: writesMatch && originalError < tolerance, quadsChecked: blocks.count, maxError: originalError)
        let corrected = QuadShuffleSelfTestResult(
            passed: writesMatch && correctedError < tolerance, quadsChecked: blocks.count, maxError: correctedError)

        guard let readFunction = library.makeFunction(name: "m0ReadQuadTestPattern") else {
            throw failure("找不到 2×2 输出读回 Shader")
        }
        let read = try device.makeComputePipelineState(function: readFunction)
        let outputs = try [(CaptureTier.s, pool10Bit), (CaptureTier.b, pool8Bit)].map { tier, pool in
            let constants = MTLFunctionConstantValues()
            var mode = UInt32(tier.idtMode)
            constants.setConstantValue(&mode, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
            let function = try library.makeFunction(name: "m0WriteQuadTestPattern", constantValues: constants)
            let write = try device.makeComputePipelineState(function: function)
            let frame = try pool.acquireFrame(mapper)
            return try checkOutput(device: device, queue: queue, write: write, read: read,
                                   frame: frame, preview: preview, is10Bit: tier == .s)
        }
        return Self(original: original, corrected: corrected, blocks: blocks, outputs: outputs,
                    passed: corrected.passed && outputs.allSatisfy { $0.passed })
    }

    private static let group = MTLSize(width: 16, height: 16, depth: 1)

    private static func checkGrid(
        device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLComputePipelineState
    ) throws -> [Block] {
        let count = 64
        let vectorBytes = count * MemoryLayout<SIMD4<UInt32>>.stride
        let countBytes = count * MemoryLayout<UInt32>.stride
        guard let averages = device.makeBuffer(length: vectorBytes, options: .storageModeShared),
              let sources = device.makeBuffer(length: vectorBytes, options: .storageModeShared),
              let writes = device.makeBuffer(length: countBytes, options: .storageModeShared),
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else {
            throw failure("无法创建 2×2 自检资源")
        }
        memset(averages.contents(), 0, vectorBytes)
        memset(sources.contents(), 0, vectorBytes)
        memset(writes.contents(), 0, countBytes)
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(averages, offset: 0, index: 0)
        encoder.setBuffer(sources, offset: 0, index: 1)
        encoder.setBuffer(writes, offset: 0, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: group)
        encoder.endEncoding()
        try finish(command)

        let values = averages.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
        let coordinates = sources.contents().bindMemory(to: SIMD4<UInt32>.self, capacity: count)
        let writeCounts = writes.contents().bindMemory(to: UInt32.self, capacity: count)
        return (0..<count).map { index in
            let x = index % 8
            let y = index / 8
            let expected = offsets.reduce(SIMD2<Float>.zero) { sum, offset in
                let px = 2 * x + offset.x
                let py = 2 * y + offset.y
                return sum + SIMD2(Float(3 * px + 5 * py), Float(7 * px + 11))
            } * 0.25
            let actual = values[index]
            let packed = coordinates[index]
            return Block(destination: [x, y],
                         sources: (0..<4).map { [packed[$0] & 255, (packed[$0] >> 8) & 255] },
                         quad: packed.x >> 24, lanes: (0..<4).map { (packed[$0] >> 16) & 255 },
                         expected: [expected.x, expected.y], shuffled: [actual.x, actual.y],
                         corrected: [actual.z, actual.w], writes: writeCounts[index])
        }
    }

    private static func checkOutput(
        device: MTLDevice, queue: MTLCommandQueue, write: MTLComputePipelineState,
        read: MTLComputePipelineState, frame: MappedCameraFrame, preview: MTLTexture, is10Bit: Bool
    ) throws -> Output {
        // A 32x32 source covers horizontal and vertical threadgroup boundaries.
        let count = 16 * 16
        guard let buffer = device.makeBuffer(length: count * 2 * MemoryLayout<SIMD4<UInt32>>.stride,
                                              options: .storageModeShared),
              let command = queue.makeCommandBuffer(),
              let writer = command.makeComputeCommandEncoder() else {
            throw failure("无法创建 2×2 输出测试资源")
        }
        writer.setComputePipelineState(write)
        writer.setTexture(frame.luma, index: 0)
        writer.setTexture(frame.chroma, index: 1)
        writer.setTexture(preview, index: 2)
        writer.dispatchThreadgroups(MTLSize(width: 2, height: 2, depth: 1), threadsPerThreadgroup: group)
        writer.endEncoding()

        guard let reader = command.makeComputeCommandEncoder() else {
            throw failure("无法创建 2×2 输出读回 Encoder")
        }
        var maxRawUV: UInt32 = is10Bit ? 65535 : 255
        reader.setComputePipelineState(read)
        reader.setTexture(frame.chroma, index: 0)
        reader.setTexture(preview, index: 1)
        reader.setBuffer(buffer, offset: 0, index: 0)
        reader.setBytes(&maxRawUV, length: MemoryLayout<UInt32>.size, index: 1)
        reader.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: group)
        reader.endEncoding()
        try withExtendedLifetime(frame) { try finish(command) }

        let samples = buffer.contents().bindMemory(to: SIMD4<UInt32>.self, capacity: count * 2)
        var maxUVError = 0
        var maxPreviewError = 0
        var alignmentViolations = 0
        var firstMismatch: Output.Mismatch?
        for index in 0..<count {
            let x = index % 16
            let y = index / 16
            let (uv, rgb) = reference(x: x, y: y, is10Bit: is10Bit)
            let rawUV = samples[2 * index]
            let rawRGBA = samples[2 * index + 1]
            let aligned = !is10Bit || ((rawUV.x | rawUV.y) & 63) == 0
            let shift = is10Bit ? 6 : 0
            let uvError = max(abs(Int(rawUV.x >> shift) - uv.x), abs(Int(rawUV.y >> shift) - uv.y))
            let previewError = (0..<3).map { abs(Int(rawRGBA[$0]) - rgb[$0]) }.max()!
            maxUVError = max(maxUVError, uvError)
            maxPreviewError = max(maxPreviewError, previewError)
            alignmentViolations += aligned ? 0 : 1
            if firstMismatch == nil && (!aligned || uvError > 1 || previewError > 1 || rawRGBA.w != 3) {
                firstMismatch = Output.Mismatch(destination: [x, y], expectedUV: [uv.x, uv.y],
                                                rawUV: [rawUV.x, rawUV.y], expectedRGB: [rgb.x, rgb.y, rgb.z],
                                                rawRGBA: [rawRGBA.x, rawRGBA.y, rawRGBA.z, rawRGBA.w])
            }
        }
        return Output(format: is10Bit ? "S x420" : "B 420v", blocksChecked: count,
                      maxUVErrorLSB: maxUVError, maxPreviewErrorLSB: maxPreviewError,
                      lsbAlignmentViolations: alignmentViolations, firstMismatch: firstMismatch,
                      passed: firstMismatch == nil)
    }

    private static let offsets = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)]

    private static func reference(x: Int, y: Int, is10Bit: Bool) -> (SIMD2<Int>, SIMD3<Int>) {
        var chroma = SIMD2<Double>.zero
        var preview = SIMD3<Double>.zero
        for offset in offsets {
            let px = 2 * x + offset.x
            let py = 2 * y + offset.y
            let r = Double((px >= 15 ? 8 : 2) + px % 2) / 16
            let g = Double((py >= 17 ? 9 : 3) + py % 2) / 16
            let b = Double(3 + (px / 2 + py / 2) % 4 + px % 2 + py % 2) / 16
            let grain = px % 2 == 0 ? -1.0 / 64 : 1.0 / 64
            let master = SIMD3(r, g, b) + SIMD3(repeating: grain)
            chroma += SIMD2(-0.114572 * master.x - 0.385428 * master.y + 0.5 * master.z,
                             0.5 * master.x - 0.454153 * master.y - 0.045847 * master.z)
            preview += SIMD3(r, g, b) + SIMD3(repeating: grain * 1.5)
        }
        let uvScale = is10Bit ? 896.0 : 224.0
        let uvCenter = is10Bit ? 512.0 : 128.0
        return (SIMD2(Int((chroma.x * 0.25 * uvScale + uvCenter).rounded()),
                     Int((chroma.y * 0.25 * uvScale + uvCenter).rounded())),
                SIMD3(Int((preview.x * 0.25 * 1023).rounded()), Int((preview.y * 0.25 * 1023).rounded()),
                      Int((preview.z * 0.25 * 1023).rounded())))
    }

    private static func error(_ actual: [Float], expected: [Float]) -> Float {
        max(abs(actual[0] - expected[0]), abs(actual[1] - expected[1]))
    }

    private static func finish(_ command: MTLCommandBuffer) throws {
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw command.error ?? failure("2×2 自检 GPU 执行失败")
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Halation65.M0QuadValidation", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    static let skipped = M0QuadValidation(
        original: QuadShuffleSelfTestResult(passed: true, quadsChecked: 0, maxError: 0),
        corrected: QuadShuffleSelfTestResult(passed: true, quadsChecked: 0, maxError: 0),
        blocks: [], outputs: [], passed: true)
}
