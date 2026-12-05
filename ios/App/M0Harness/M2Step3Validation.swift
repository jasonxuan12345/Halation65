import Metal
import QuartzCore
import UIKit

// Test waits/readbacks run on a worker with capture paused. Production Pass 0
// uses the exact same encoder asynchronously, without these diagnostic copies.
final class M2Step3Validation: @unchecked Sendable {
    struct Audit: Codable {
        var scalarSamples = 0
        var nonFinite = 0
        var rangeViolations = 0
        var maxHalation: Float = 0
        var flatReferenceChecked = false
        var flatReferencePassed = true
    }
    struct CaseResult: Codable {
        let tier: String
        let pattern: String
        let histogram: HistogramSnapshot
        let binsMatchFullResolutionCPU: Bool
        let fullResolutionReferenceP99: Float
        let p99Error: Float
        let audit: Audit
        let passed: Bool
    }
    struct Benchmark: Codable {
        let tier: String
        let histogramEnabled: Bool
        let gpuMS: TimingDistribution
        let passed: Bool
    }
    struct Result: Encodable {
        let deviceName: String
        let plainThreadgroupBytes: [Int]
        let histogramThreadgroupBytes: [Int]
        let nonHistogramBufferUntouched: Bool
        let plainFreshFramesPassed: Bool
        let cases: [CaseResult]
        let benchmarks: [Benchmark]
        let correctnessPassed: Bool
        let performancePassed: Bool
        let timingMethod = "MTLCommandBuffer.gpuEndTime-gpuStartTime; isolated histogram-clear + Pass0A/B/C command buffer; readback/CPU reference excluded. 12 warmups, then 120 samples per tier and histogram specialization. Uniform-white UHD input. Strict maximum <0.45ms, no outlier trimming. Not a Metal System Trace or live-camera-load certification."
        let referenceMethod = "All 8,294,400 source pixels, independent CPU raw-code CDF and 256-bin histogram. Includes superblack/white, 18% gray, legal ramp and >1% highlights between the old decimated sampling centers. P99 error must be <0.005."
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

    init(device: MTLDevice) throws {
        guard let commands = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else { throw Self.failure("Metal 初始化失败") }
        self.device = device; self.commands = commands
        let resources = try MicroPyramidResources(device: device)
        self.resources = resources
        pipeline = try PyramidPipeline(device: device, library: library, resources: resources)
        readbacks = try [2560 * 360, 1280 * 180, 512 * 90].map { length in
            guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else { throw Self.failure("金字塔读回缓冲分配失败") }
            return buffer
        }
    }

    func run() throws -> Result {
        var cases: [CaseResult] = [], benchmarks: [Benchmark] = []
        var untouched = true
        var freshPlain = true
        for tier in [CaptureTier.s, .a, .b] {
            for (index, name) in ["superblack", "superwhite", "middleGray18", "legalRamp", "interstitialHighlights"].enumerated() {
                let input = try makeInput(tier: tier, pattern: name)
                let slot = index % 3
                _ = try execute(input: input.texture, tier: tier, histogram: true, slot: slot)
                let histogram = resources.readHistogram(slot: slot, frameSequenceId: sequence - 1)
                let pointer = resources.histRingBuffers[slot].contents().bindMemory(to: UInt32.self, capacity: 256)
                let binsMatch = input.bins.withUnsafeBufferPointer { expected in
                    (0..<256).allSatisfy { pointer[$0] == expected[$0] }
                }
                let error = abs(histogram.yP99 - input.p99)
                let audit = try readAndAudit(flat: input.flat)
                cases.append(CaseResult(tier: tier.rawValue, pattern: name, histogram: histogram,
                    binsMatchFullResolutionCPU: binsMatch, fullResolutionReferenceP99: input.p99,
                    p99Error: error, audit: audit,
                    passed: binsMatch && histogram.totalPixels == 8_294_400 && error < 0.005 &&
                        audit.nonFinite == 0 && audit.rangeViolations == 0 && audit.flatReferencePassed))
                if name == "superwhite" {
                    for histogramEnabled in [false, true] {
                        for _ in 0..<12 { _ = try execute(input: input.texture, tier: tier, histogram: histogramEnabled, slot: slot) }
                        var times: [Double] = []
                        for _ in 0..<120 { times.append(try execute(input: input.texture, tier: tier, histogram: histogramEnabled, slot: slot)) }
                        let distribution = TimingDistribution(times)
                        benchmarks.append(Benchmark(tier: tier.rawValue, histogramEnabled: histogramEnabled,
                            gpuMS: distribution, passed: times.allSatisfy { $0 > 0 && $0 < 0.45 }))
                    }
                    memset(resources.histRingBuffers[slot].contents(), 0xA5, 1024)
                    _ = try execute(input: input.texture, tier: tier, histogram: false, slot: slot)
                    untouched = untouched && (0..<256).allSatisfy { pointer[$0] == 0xA5A5A5A5 }
                    // White -> black on the plain PSO catches a no-op/stale
                    // pyramid even when histogram frames remain correct.
                    let black = try makeInput(tier: tier, pattern: "superblack")
                    _ = try execute(input: black.texture, tier: tier, histogram: false, slot: slot)
                    let fresh = try readAndAudit(flat: black.flat)
                    freshPlain = freshPlain && fresh.flatReferencePassed && fresh.nonFinite == 0 && fresh.rangeViolations == 0
                }
            }
        }
        return Result(deviceName: device.name, plainThreadgroupBytes: pipeline.plainThreadgroupBytes,
            histogramThreadgroupBytes: pipeline.histogramThreadgroupBytes,
            nonHistogramBufferUntouched: untouched, plainFreshFramesPassed: freshPlain, cases: cases, benchmarks: benchmarks,
            correctnessPassed: untouched && freshPlain && cases.count == 15 && cases.allSatisfy(\.passed) && pipeline.plainThreadgroupBytes.allSatisfy { $0 == 0 },
            performancePassed: benchmarks.count == 6 && benchmarks.allSatisfy(\.passed))
    }

    private func execute(input: MTLTexture, tier: CaptureTier, histogram: Bool, slot: Int) throws -> Double {
        guard let command = commands.makeCommandBuffer() else { throw Self.failure("Pass0 命令创建失败") }
        var uniforms = FrameUniforms()
        uniforms.invSource4KSize = SIMD2<Float>(1.0 / 3840, 1.0 / 2160)
        uniforms.histRingSlotIndex = UInt32(slot); uniforms.frameSequenceId = sequence
        sequence &+= 1
        try pipeline.encode(command: command, luma: input, uniforms: &uniforms,
            mode: tier.idtMode, histogram: histogram, slot: slot)
        command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw Self.failure(command.error?.localizedDescription ?? "Pass0 GPU 错误") }
        return (command.gpuEndTime - command.gpuStartTime) * 1000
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
            for y in 0..<textures[i].height {
                let row = readbacks[i].contents().advanced(by: y * strides[i])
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
        }
        return audit
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Halation65.M2Step3", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

struct M2Step3Report: Encodable {
    let schemaVersion = 1
    let step = 3
    let timestamp = Date()
    let gitCommit: String
    let deviceModel = hardwareModel()
    let iOSVersion = ProcessInfo.processInfo.operatingSystemVersionString
    let synthetic: M2Step3Validation.Result?
    let liveRuns: [GpuBenchmarkRun]
    let liveTimingScope = "Legacy live per-pass counter attribution is informational. The <0.45ms acceptance gate uses the isolated Pass0 command-buffer timings in synthetic.benchmarks."
    let liveAuditPassed: Bool
    let passed: Bool
    init(gitCommit: String, synthetic: M2Step3Validation.Result?, live: [GpuBenchmarkRun]) {
        self.gitCommit = gitCommit; self.synthetic = synthetic; liveRuns = live
        liveAuditPassed = !live.isEmpty && live.allSatisfy {
            let w = $0.window
            return w.completed > 0 && w.pyramidAudit.auditedFrames == w.completed &&
                w.pyramidAudit.nanCount == 0 && w.pyramidAudit.infCount == 0 && w.pyramidAudit.negCount == 0 &&
                w.pyramidAudit.maxHalation <= 32 && w.gpuErrors == 0 && w.mappingErrors == 0 && w.formatErrors == 0 &&
                w.endSnapshot.histogramErrors == w.baselineSnapshot.histogramErrors &&
                w.lastHistogram?.totalPixels == MicroPyramidResources.expectedHistogramPixels
        }
        passed = synthetic?.correctnessPassed == true && synthetic?.performancePassed == true && liveAuditPassed
    }
}

extension M0Batch1Model {
    func validateM2Step3() async {
        guard ready, !isRunningAction, let renderer, let selection else { return }
        busy = true; ready = false; autoSleep = false
        step3Synthetic = nil
        let previousIdle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = previousIdle; busy = false }
        status = "Step 3：全 4K 直方图参考、金字塔全像素读回与独立 GPU 基准…"
        await renderer.setSleeping(true); await camera.stop(); await renderer.drain()
        do {
            step3Synthetic = try await Task.detached(priority: .userInitiated) {
                try M2Step3Validation(device: renderer.device).run()
            }.value
            try exportM2Step3()
            status = "Step 3 合成正确性 \(step3Synthetic?.correctnessPassed == true)，GPU <0.45ms \(step3Synthetic?.performancePassed == true)；请继续运行亮场诊断。"
        } catch {
            status = "Step 3 失败：\(error.localizedDescription)"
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
