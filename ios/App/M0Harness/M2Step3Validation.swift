import Metal
import UIKit
import CryptoKit

final class M2Step3Validation: @unchecked Sendable {
    struct Audit: Codable {
        var scalarSamples = 0
        var nonFinite = 0
        var rangeViolations = 0
        var maxHalation: Float = 0
        var flatReferenceChecked = false
        var flatReferencePassed = true
        var outputSHA256: [String] = []
    }
    struct CaseResult: Codable {
        let tier: String
        let strategy: String
        let pattern: String
        let histogram: HistogramSnapshot
        let binsMatchFullResolutionCPU: Bool
        let fullResolutionReferenceP99: Float
        let p99Error: Float
        let audit: Audit
        let gpuBins: [UInt32]
        let cpuBins: [UInt32]
        let pyramidMatchesBaseline: Bool
        let passed: Bool
    }
    struct Result: Encodable {
        let deviceName: String
        let productionStrategy = "coop_gather_1bank"
        let cases: [CaseResult]
        let nonHistogramBufferUntouched: Bool
        let plainFreshFramesPassed: Bool
        let correctnessPassed: Bool
        let scope = "18 production-only full-UHD cases. Historical five-candidate 90/90 evidence retained at a308489; no repeated microbenchmark. Performance Trace remains Step6 pending."
    }
    private struct Input {
        let texture: MTLTexture
        let bins: [UInt32]
        let p99: Float
        let flat: [Float]?
    }
    private let device: MTLDevice
    private let commands: MTLCommandQueue
    private let resources: MicroPyramidResources
    private let pipeline: PyramidPipeline
    private let readbacks: [MTLBuffer]
    private var sequence: UInt32 = 0
    private let progress: @Sendable (String) throws -> Void
    init(device: MTLDevice, progress: @escaping @Sendable (String) throws -> Void = { _ in }) throws {
        self.device = device; self.progress = progress
        guard let commands = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else { throw Self.failure("Metal 初始化失败") }
        self.commands = commands
        let resources = try MicroPyramidResources(device: device)
        self.resources = resources
        pipeline = try PyramidPipeline(device: device, library: library, resources: resources)
        readbacks = try [2560 * 360, 1280 * 180, 512 * 90].map {
            guard let buffer = device.makeBuffer(length: $0, options: .storageModeShared) else { throw Self.failure("读回缓冲分配失败") }
            return buffer
        }
    }
    func run() throws -> Result {
        var cases: [CaseResult] = []
        var untouched = true, fresh = true
        for tier in CaptureTier.allCases {
            for (index, pattern) in ["superblack", "superwhite", "middleGray18", "legalRamp", "interstitialHighlights", "noise"].enumerated() {
                try progress("correctness.\(tier.rawValue).\(pattern)")
                let input = try makeInput(tier: tier, pattern: pattern), slot = index % 3
                try execute(input: input.texture, tier: tier, histogram: true, slot: slot)
                let histogram = resources.readHistogram(slot: slot, frameSequenceId: sequence - 1)
                let ptr = resources.histRingBuffers[slot].contents().bindMemory(to: UInt32.self, capacity: 256)
                let actual = Array(UnsafeBufferPointer(start: ptr, count: 256))
                let audit = try readAndAudit(flat: input.flat)
                // Histogram specialization must leave pyramid output byte-identical to plain.
                memset(ptr, 0xA5, 1024)
                try execute(input: input.texture, tier: tier, histogram: false, slot: slot)
                let plain = try readAndAudit(flat: input.flat)
                untouched = untouched && (0..<256).allSatisfy { ptr[$0] == 0xA5A5A5A5 }
                fresh = fresh && plain.flatReferencePassed && plain.nonFinite == 0 && plain.rangeViolations == 0
                let matches = audit.outputSHA256 == plain.outputSHA256
                let error = abs(histogram.yP99 - input.p99)
                cases.append(CaseResult(tier: tier.rawValue, strategy: pipeline.strategy.label, pattern: pattern,
                    histogram: histogram, binsMatchFullResolutionCPU: actual == input.bins,
                    fullResolutionReferenceP99: input.p99, p99Error: error, audit: audit,
                    gpuBins: actual, cpuBins: input.bins, pyramidMatchesBaseline: matches,
                    passed: actual == input.bins && histogram.totalPixels == 8_294_400 && error < 0.005 &&
                        audit.nonFinite == 0 && audit.rangeViolations == 0 && audit.flatReferencePassed && matches))
            }
        }
        return Result(deviceName: device.name, cases: cases, nonHistogramBufferUntouched: untouched,
            plainFreshFramesPassed: fresh, correctnessPassed: cases.count == 18 && cases.allSatisfy(\.passed) && untouched && fresh)
    }
    private func execute(input: MTLTexture, tier: CaptureTier, histogram: Bool, slot: Int) throws {
        try autoreleasepool {
            guard let command = commands.makeCommandBuffer() else { throw Self.failure("命令创建失败") }
            var uniforms = FrameUniforms()
            uniforms.invSource4KSize = SIMD2(1.0 / 3840, 1.0 / 2160)
            uniforms.histRingSlotIndex = UInt32(slot); uniforms.frameSequenceId = sequence; sequence &+= 1
            try pipeline.encode(command: command, luma: input, uniforms: &uniforms, mode: tier.idtMode, histogram: histogram, slot: slot)
            command.commit(); command.waitUntilCompleted()
            guard command.status == .completed else { throw Self.failure(command.error?.localizedDescription ?? "GPU 错误") }
        }
    }
    private func makeInput(tier: CaptureTier, pattern: String) throws -> Input {
        let width = 3840, height = 2160, count = width * height
        let ten = tier != .b, maximum = ten ? 1023 : 255, black = ten ? 64 : 16, range = ten ? 876 : 219
        func normalized(_ code: Int) -> Double { min(1, max(0, Double(code - black) / Double(range))) }
        let mode = tier.idtMode
        let middleSignal: Double
        if mode == 2 { middleSignal = 0.08550479 * log2(0.18 + 0.00964052) + 0.69336945 }
        else if mode == 0 { middleSignal = sqrt(3 * 0.18 / 3.7741) }
        else { middleSignal = pow(0.18 / 1.283, 1.0 / 2.2) }
        let middle = Int((Double(black) + middleSignal * Double(range)).rounded())
        var pixels = [UInt16](repeating: 0, count: count)
        var codeCounts = [UInt32](repeating: 0, count: maximum + 1)
        for y in 0..<height {
            for x in 0..<width {
                let code: Int
                switch pattern {
                case "superblack": code = 0
                case "superwhite": code = maximum
                case "middleGray18": code = middle
                case "legalRamp": code = black + Int((Double(x) / Double(width - 1) * Double(range)).rounded())
                case "noise":
                    var hash = UInt32(y * width + x) &+ 0x9E3779B9
                    hash = (hash ^ (hash >> 16)) &* 0x7FEB352D
                    hash = (hash ^ (hash >> 15)) &* 0x846CA68B
                    hash ^= hash >> 16
                    code = Int(hash % UInt32(maximum + 1))
                default: code = (x % 6 == 0 && y % 6 == 0) ? maximum : 0
                }
                codeCounts[code] += 1
                pixels[y * width + x] = UInt16(ten ? code << 6 : code)
            }
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: ten ? .r16Unorm : .r8Unorm,
            width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared; descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw Self.failure("UHD 测试纹理分配失败") }
        if ten {
            pixels.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0,0,width,height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 2) }
        } else {
            let bytes = pixels.map { UInt8($0) }
            bytes.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0,0,width,height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width) }
        }
        // CPU reference is computed from the full raw-code distribution, not
        // from the GPU bins or from the 640x360 sampling lattice.
        var bins = [UInt32](repeating: 0, count: 256)
        let rank = UInt64(ceil(Double(count) * 0.99))
        var cumulative: UInt64 = 0, reference: Float = 0
        var found = false
        for code in 0...maximum {
            bins[Int(floor(normalized(code) * 255 + 0.5))] += codeCounts[code]
            cumulative += UInt64(codeCounts[code])
            if !found && cumulative >= rank { reference = Float(normalized(code)); found = true }
        }
        let flat: [Float]?
        if ["superblack", "superwhite", "middleGray18"].contains(pattern) {
            let y = normalized(pattern == "superblack" ? 0 : pattern == "superwhite" ? maximum : middle)
            let l: Double
            if mode == 2 { l = y < 0.2085553 ? max(0, -0.05641088 + sqrt(y / 47.28711236)) : exp2((y - 0.69336945) / 0.08550479) - 0.00964052 }
            else if mode == 0 { l = y <= 0.5 ? y*y * 3.7741 / 3 : (exp((y - 0.55991073) / 0.17883277) + 0.28466892) * 3.7741 / 12 }
            else { l = pow(max(y, 1e-6), 2.2) * 1.283 }
            let highlight = max(0, min(64, l) - 0.85)
            flat = [Float(sqrt(min(16, max(0, l)) / 16)), 0, Float(min(32, highlight / (1 + 0.125 * highlight)))]
        } else { flat = nil }
        return Input(texture: texture, bins: bins, p99: reference, flat: flat)
    }

    private func readAndAudit(flat: [Float]?) throws -> Audit {
        let textures = [resources.texPyr0A, resources.texPyr0B, resources.texPyr0C]
        let strides = [2560, 1280, 512]
        guard let command = commands.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else { throw Self.failure("读回编码失败") }
        for i in 0..<3 {
            let t = textures[i]
            blit.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x:0,y:0,z:0),
                sourceSize: MTLSize(width:t.width,height:t.height,depth:1), to: readbacks[i], destinationOffset: 0,
                destinationBytesPerRow: strides[i], destinationBytesPerImage: strides[i] * t.height)
        }
        blit.endEncoding(); command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw Self.failure("金字塔读回失败") }
        var audit = Audit(); audit.flatReferenceChecked = flat != nil
        func decode(_ bits: UInt32, mantissa: Int) -> Float {
            let e = (bits >> mantissa) & 31, m = bits & ((1 << mantissa) - 1)
            if e == 0 { return Float(m) * (mantissa == 6 ? 0x1p-20 : 0x1p-19) }
            if e == 31 { return m == 0 ? .infinity : .nan }
            return Float(bitPattern: ((e + 112) << 23) | (m << (23 - mantissa)))
        }
        for i in 0..<3 {
            var digest = SHA256()
            for y in 0..<textures[i].height {
                let row = readbacks[i].contents().advanced(by: y * strides[i])
                digest.update(data: Data(bytes: row, count: textures[i].width * (i == 2 ? 2 : 4)))
                for x in 0..<textures[i].width {
                    let values: [Float]
                    if i == 2 { values = [Float(Float16(bitPattern: row.assumingMemoryBound(to: UInt16.self)[x]))] }
                    else {
                        let word = row.assumingMemoryBound(to: UInt32.self)[x]
                        values = [decode(word & 2047, mantissa: 6), decode((word >> 11) & 2047, mantissa: 6), decode(word >> 22, mantissa: 5)]
                    }
                    for (channel, value) in values.enumerated() {
                        audit.scalarSamples += 1
                        if !value.isFinite { audit.nonFinite += 1; continue }
                        let bound: Float = i == 2 || channel == 2 ? 32 : channel == 0 ? 1 : 4
                        if value < 0 || value > bound { audit.rangeViolations += 1 }
                        if i == 2 || channel == 2 { audit.maxHalation = max(audit.maxHalation, value) }
                        if let flat {
                            let expected = flat[i == 2 ? 2 : channel]
                            if abs(value - expected) > abs(expected) * 0.04 + 0.002 { audit.flatReferencePassed = false }
                        }
                    }
                }
            }
            audit.outputSHA256.append(digest.finalize().map { String(format: "%02x", $0) }.joined())
        }
        return audit
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Halation65.M2Step3", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

struct M2Step3Report: Encodable {
    let schemaVersion = 4
    let step = 3
    let timestamp = Date()
    let gitCommit: String
    let synthetic: M2Step3Validation.Result?
    let liveRuns: [GpuBenchmarkRun]
    let productionStrategy = "coop_gather_1bank"
    let releaseStatus = "CONDITIONAL_RELEASE_USER_APPROVED_2026-12-05"
    let finalAcceptanceEvaluated = false
    let pending = "Step6: S/A/B real 4K60 recording 10s each, audit-off Metal System Trace Pass0 <0.45ms / Exit <0.50ms, total <5ms, zero in-flight drops; separate audited full-count/nonfinite regression."
    init(gitCommit: String, synthetic: M2Step3Validation.Result?, live: [GpuBenchmarkRun]) {
        self.gitCommit = gitCommit; self.synthetic = synthetic; self.liveRuns = live
    }
}

extension M0Batch1Model {
    func validateM2Step3() async {
        guard ready, !isRunningAction, let renderer, let selection else { return }
        busy = true; ready = false; autoSleep = false
        step3Synthetic = nil
        let previousIdle = IdleTimerCoordinator.validationIdleDisabled
        IdleTimerCoordinator.validationIdleDisabled = true
        defer { IdleTimerCoordinator.validationIdleDisabled = previousIdle; busy = false }
        status = "Step 3：生产单桶 18 项精度回归…"
        let runCommit = gitCommit
        let recordProgress: @Sendable (String) throws -> Void = { phase in
            _ = try M0ReportStore.write(["status": "RUNNING", "phase": phase, "gitCommit": runCommit,
                "timestamp": ISO8601DateFormatter().string(from: Date())], name: "m2_step3_progress.json")
        }
        do { try recordProgress("stopping.camera") }
        catch { status = "Step 3 无法写入进度：\(error.localizedDescription)"; ready = true; return }
        await renderer.setSleeping(true); await camera.stop(); await renderer.drain()
        do {
            step3Synthetic = try await Task.detached(priority: .userInitiated) {
                try M2Step3Validation(device: renderer.device, progress: recordProgress).run()
            }.value
            try exportM2Step3()
            _ = try M0ReportStore.write(["status": "COMPLETED", "phase": "report.exported", "gitCommit": runCommit],
                name: "m2_step3_progress.json")
            status = "Step 3 生产精度回归已导出：\(step3Synthetic?.correctnessPassed == true)。性能实采/Trace 在 Step 6 收口。"
        } catch {
            status = "Step 3 失败：\(error.localizedDescription)"
            _ = try? M0ReportStore.write(["status": "FAILED", "error": error.localizedDescription, "gitCommit": runCommit],
                name: "m2_step3_progress.json")
            _ = try? M0ReportStore.write(["status":"FAILED", "error":error.localizedDescription, "gitCommit":gitCommit], name:"m2_step3_report.json")
        }
        if !batch3InBackground {
            do {
                _ = try await camera.start(selection: selection)
                if batch3InBackground { await camera.stop() }
                else { await renderer.setSleeping(false); ready = true; sleepStage = "awake"; wakeMaskOpacity = 0 }
            } catch { status += "；相机恢复失败：\(error.localizedDescription)" }
        }
        lastActivity = Date(); lastActivityUptime = ProcessInfo.processInfo.systemUptime
    }

    func runM2Step3Live() async {
        guard ready, !isRunningAction else { return }
        autoSleep = false
        let start = Date()
        await runGpuBenchmark(mode: .idle1080p, diagnosticsEnabled: true, durationSeconds: 10, label: "M2Step3_LiveBrightAudit")
        guard let run = lastBenchmark, run.label == "M2Step3_LiveBrightAudit", run.window.startTimestamp >= start else {
            status = "Step 3 亮场诊断未开始；未复用旧测试结果"
            return
        }
        step3LiveRuns.append(run)
        do { try exportM2Step3(); status = "Step 3 亮场诊断已导出 m2_step3_report.json" }
        catch { status = "Step 3 导出失败：\(error.localizedDescription)" }
    }

    func exportM2Step3() throws {
        _ = try M0ReportStore.write(M2Step3Report(gitCommit: gitCommit, synthetic: step3Synthetic, live: step3LiveRuns), name: "m2_step3_report.json")
    }
}
