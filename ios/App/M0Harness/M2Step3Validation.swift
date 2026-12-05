import Metal
import QuartzCore
import UIKit
import CryptoKit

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
    struct Benchmark: Codable {
        let tier: String
        let strategy: String
        let pattern: String
        let histogramEnabled: Bool
        let gpuMS: TimingDistribution
        let rawGpuMS: [Double]
        let thermalBefore: String
        let thermalAfter: String
        let executionOrder: Int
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
        let diagnostics: Diagnostics
        let timingMethod = "MTLCommandBuffer.gpuEndTime-gpuStartTime; isolated histogram-clear + Pass0A/B/C; readback/CPU reference excluded. 12 warmups + 120 uninstrumented samples, rotating interleaved controls/candidates. Top-level benchmarks retain baseline uniform-white six-group acceptance only. Strict maximum <0.45ms, no trimming. Not a System Trace or live-load certification."
        let referenceMethod = "All 8,294,400 source pixels, independent CPU raw-code CDF and 256-bin histogram. Includes superblack/white, 18% gray, legal ramp and >1% highlights between the old decimated sampling centers. P99 error must be <0.005."
    }
    struct PipelineInfo: Codable {
        let strategy: String
        let plainThreadgroupBytes: [Int]
        let histogramThreadgroupBytes: [Int]
    }
    struct StageProfile: Codable {
        let tier: String
        let strategy: String
        let pattern: String
        let histogramEnabled: Bool
        var status = "UNAVAILABLE"
        var error: String?
        var thermalBefore = ""
        var thermalAfter = ""
        var cpuStart: UInt64 = 0
        var cpuEnd: UInt64 = 0
        var gpuStart: UInt64 = 0
        var gpuEnd: UInt64 = 0
        var millisecondsPerGpuTick: Double?
        var rawTicks: [[UInt64]] = []
        var profiledCommandBufferMS: [Double] = []
        var stageMS: [String: [Double]] = [:]
        var rejectedSamples = 0
    }
    struct Diagnostics: Encodable {
        let pipelines: [PipelineInfo]
        let cases: [CaseResult]
        let benchmarks: [Benchmark]
        let stageProfiles: [StageProfile]
        let correctnessPassed: Bool
        let collectionComplete: Bool
        let thermalBefore: String
        let thermalAfter: String
        let lowPowerMode: Bool
        let sampleSchedule = "For each tier/input: jobs=[baseline plain, baseline hist, runLength hist, bankedRunLength4 hist, cooperative hist, cooperativeRunLength hist]. Each warmup/sample round r executes job (r+offset)%6 for offset 0..<6; rawGpuMS[r] preserves that round. Stage profiles follow uninstrumented measurements."
        let scope = "Five strategies, S/A/B, six correctness patterns; white/ramp/noise performance. Live remains baseline. Each benchmark has 12 warmups + 120 uninstrumented samples; candidates are interleaved with rotating order. Separate 24-sample stage profiles use paired device CPU/GPU clock calibration, never the old live calibration, and never decide the <0.45ms gate. Counter sampling overhead remains in profiles. No automatic candidate promotion or System Trace certification."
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
    private let pipelines: [PyramidPipeline]
    private let stageCounters: MTLCounterSampleBuffer?
    private let readbacks: [MTLBuffer]
    private var sequence: UInt32 = 0

    init(device: MTLDevice) throws {
        guard let commands = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else { throw Self.failure("Metal 初始化失败") }
        self.device = device; self.commands = commands
        let resources = try MicroPyramidResources(device: device)
        self.resources = resources
        let pipelines = try PyramidHistogramStrategy.allCases.map {
            try PyramidPipeline(device: device, library: library, resources: resources, strategy: $0)
        }
        self.pipelines = pipelines
        pipeline = pipelines[0]
        if device.supportsCounterSampling(.atStageBoundary),
           let set = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) {
            let descriptor = MTLCounterSampleBufferDescriptor()
            descriptor.counterSet = set; descriptor.storageMode = .shared; descriptor.sampleCount = 8
            stageCounters = try? device.makeCounterSampleBuffer(descriptor: descriptor)
        } else { stageCounters = nil }
        readbacks = try [2560 * 360, 1280 * 180, 512 * 90].map { length in
            guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else { throw Self.failure("金字塔读回缓冲分配失败") }
            return buffer
        }
    }

    func run() throws -> Result {
        let thermalStart = Self.thermal()
        let lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        var allCases: [CaseResult] = [], benchmarks: [Benchmark] = [], profiles: [StageProfile] = []
        var untouched = true, freshPlain = true
        let patterns = ["superblack", "superwhite", "middleGray18", "legalRamp", "interstitialHighlights", "noise"]
        for tier in [CaptureTier.s, .a, .b] {
            for (index, name) in patterns.enumerated() {
                // Build one independent full-UHD reference, reused by every candidate.
                let input = try makeInput(tier: tier, pattern: name)
                let slot = index % 3
                var baselineHashes: [String] = []
                for candidate in pipelines {
                    _ = try execute(input: input.texture, tier: tier, histogram: true, slot: slot, candidate: candidate)
                    let histogram = resources.readHistogram(slot: slot, frameSequenceId: sequence - 1)
                    let pointer = resources.histRingBuffers[slot].contents().bindMemory(to: UInt32.self, capacity: 256)
                    let actualBins = Array(UnsafeBufferPointer(start: pointer, count: 256))
                    let binsMatch = actualBins == input.bins
                    let error = abs(histogram.yP99 - input.p99)
                    let audit = try readAndAudit(flat: input.flat)
                    if candidate.strategy == .baseline { baselineHashes = audit.outputSHA256 }
                    let matches = audit.outputSHA256 == baselineHashes
                    allCases.append(CaseResult(tier: tier.rawValue, strategy: candidate.strategy.label,
                        pattern: name, histogram: histogram, binsMatchFullResolutionCPU: binsMatch,
                        fullResolutionReferenceP99: input.p99, p99Error: error, audit: audit,
                        gpuBins: actualBins, cpuBins: input.bins, pyramidMatchesBaseline: matches,
                        passed: binsMatch && histogram.totalPixels == 8_294_400 && error < 0.005 &&
                            audit.nonFinite == 0 && audit.rangeViolations == 0 && audit.flatReferencePassed && matches))
                }
                if name == "superwhite" {
                    let pointer = resources.histRingBuffers[slot].contents().bindMemory(to: UInt32.self, capacity: 256)
                    memset(pointer, 0xA5, 1024)
                    _ = try execute(input: input.texture, tier: tier, histogram: false, slot: slot)
                    untouched = untouched && (0..<256).allSatisfy { pointer[$0] == 0xA5A5A5A5 }
                    let black = try makeInput(tier: tier, pattern: "superblack")
                    _ = try execute(input: black.texture, tier: tier, histogram: false, slot: slot)
                    let fresh = try readAndAudit(flat: black.flat)
                    freshPlain = freshPlain && fresh.flatReferencePassed && fresh.nonFinite == 0 && fresh.rangeViolations == 0
                }
                if ["superwhite", "legalRamp", "noise"].contains(name) {
                    // One shared plain control + five histogram candidates. Rotate
                    // execution order each sample to reduce fixed-order clock bias.
                    let jobs = [(pipeline, false)] + pipelines.map { ($0, true) }
                    var samples = Array(repeating: [Double](), count: jobs.count)
                    for round in 0..<12 {
                        for offset in jobs.indices {
                            let j = (round + offset) % jobs.count
                            _ = try execute(input: input.texture, tier: tier, histogram: jobs[j].1, slot: slot, candidate: jobs[j].0)
                        }
                    }
                    let thermalBefore = Self.thermal()
                    let firstOrder = benchmarks.count
                    for round in 0..<120 {
                        for offset in jobs.indices {
                            let j = (round + offset) % jobs.count
                            samples[j].append(try execute(input: input.texture, tier: tier, histogram: jobs[j].1,
                                slot: slot, candidate: jobs[j].0))
                        }
                    }
                    let thermalAfter = Self.thermal()
                    for j in jobs.indices {
                        benchmarks.append(Benchmark(tier: tier.rawValue, strategy: jobs[j].0.strategy.label,
                            pattern: name, histogramEnabled: jobs[j].1, gpuMS: TimingDistribution(samples[j]),
                            rawGpuMS: samples[j], thermalBefore: thermalBefore, thermalAfter: thermalAfter,
                            executionOrder: firstOrder + j, passed: PyramidDiagnosticMath.passes(samples[j])))
                    }
                    // Instrumentation is deliberately after all uninstrumented
                    // controls for this input. Keep raw ticks and calibrated gaps.
                    for job in jobs {
                        profiles.append(profile(input: input.texture, tier: tier, pattern: name,
                            histogram: job.1, slot: slot, candidate: job.0))
                    }
                }
            }
        }
        let cases = allCases.filter { $0.strategy == "baseline" && $0.pattern != "noise" }
        let baselineBenchmarks = benchmarks.filter { $0.strategy == "baseline" && $0.pattern == "superwhite" }
        let correct = untouched && freshPlain && cases.count == 15 && cases.allSatisfy(\.passed) && pipeline.plainThreadgroupBytes.allSatisfy { $0 == 0 }
        let diagnosticCorrect = allCases.count == 90 && allCases.allSatisfy(\.passed) && untouched && freshPlain &&
            pipelines.allSatisfy { $0.plainThreadgroupBytes.allSatisfy { $0 == 0 } }
        let diagnostics = Diagnostics(pipelines: pipelines.map {
            PipelineInfo(strategy: $0.strategy.label, plainThreadgroupBytes: $0.plainThreadgroupBytes,
                         histogramThreadgroupBytes: $0.histogramThreadgroupBytes)
        }, cases: allCases, benchmarks: benchmarks, stageProfiles: profiles,
            correctnessPassed: diagnosticCorrect,
            collectionComplete: allCases.count == 90 && benchmarks.count == 54 && profiles.count == 54 &&
                profiles.allSatisfy { $0.status == "OK" },
            thermalBefore: thermalStart, thermalAfter: Self.thermal(), lowPowerMode: lowPowerMode)
        return Result(deviceName: device.name, plainThreadgroupBytes: pipeline.plainThreadgroupBytes,
            histogramThreadgroupBytes: pipeline.histogramThreadgroupBytes, nonHistogramBufferUntouched: untouched,
            plainFreshFramesPassed: freshPlain, cases: cases, benchmarks: baselineBenchmarks,
            correctnessPassed: correct, performancePassed: baselineBenchmarks.count == 6 && baselineBenchmarks.allSatisfy(\.passed),
            diagnostics: diagnostics)
    }

    private static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private func execute(input: MTLTexture, tier: CaptureTier, histogram: Bool, slot: Int,
                         candidate: PyramidPipeline? = nil, counters: MTLCounterSampleBuffer? = nil) throws -> Double {
        guard let command = commands.makeCommandBuffer() else { throw Self.failure("Pass0 命令创建失败") }
        var uniforms = FrameUniforms()
        uniforms.invSource4KSize = SIMD2<Float>(1.0 / 3840, 1.0 / 2160)
        uniforms.histRingSlotIndex = UInt32(slot); uniforms.frameSequenceId = sequence
        sequence &+= 1
        try (candidate ?? pipeline).encode(command: command, luma: input, uniforms: &uniforms,
            mode: tier.idtMode, histogram: histogram, slot: slot, diagnosticCounters: counters)
        command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw Self.failure(command.error?.localizedDescription ?? "Pass0 GPU 错误") }
        let elapsed = (command.gpuEndTime - command.gpuStartTime) * 1000
        guard elapsed.isFinite && elapsed > 0 else { throw Self.failure("Pass0 GPU 时间戳无效") }
        return elapsed
    }

    private func profile(input: MTLTexture, tier: CaptureTier, pattern: String, histogram: Bool,
                         slot: Int, candidate: PyramidPipeline) -> StageProfile {
        var result = StageProfile(tier: tier.rawValue, strategy: candidate.strategy.label,
                                  pattern: pattern, histogramEnabled: histogram)
        guard let counters = stageCounters else {
            result.error = "Stage-boundary timestamp counter unavailable; no fabricated stage times."
            return result
        }
        result.thermalBefore = Self.thermal()
        let start = device.sampleTimestamps()
        result.cpuStart = start.cpu; result.gpuStart = start.gpu
        do {
            for _ in 0..<24 {
                result.profiledCommandBufferMS.append(try execute(input: input, tier: tier, histogram: histogram,
                    slot: slot, candidate: candidate, counters: counters))
                let range = histogram ? 0..<8 : 2..<8
                guard let data = try counters.resolveCounterRange(range) else {
                    throw Self.failure("阶段时间戳读回为空")
                }
                let ticks = data.withUnsafeBytes { $0.bindMemory(to: MTLCounterResultTimestamp.self).map { $0.timestamp } }
                guard ticks.count == range.count else { throw Self.failure("阶段时间戳读回长度异常") }
                result.rawTicks.append(histogram ? ticks : [0, 0] + ticks)
            }
            let end = device.sampleTimestamps()
            result.cpuEnd = end.cpu; result.gpuEnd = end.gpu
            guard let scale = PyramidDiagnosticMath.millisecondsPerTick(cpuStart: start.cpu, cpuEnd: end.cpu,
                gpuStart: start.gpu, gpuEnd: end.gpu) else { throw Self.failure("阶段时间戳校准无效") }
            result.millisecondsPerGpuTick = scale
            let names = ["clear", "A", "B", "C"]
            for (index, ticks) in result.rawTicks.enumerated() {
                let active = Array(ticks[(histogram ? 0 : 2)..<8])
                guard active.allSatisfy({ $0 > 0 && $0 != MTLCounterErrorValue }),
                      zip(active, active.dropFirst()).allSatisfy({ $0 <= $1 }) else {
                    result.rejectedSamples += 1; continue
                }
                var sum = 0.0
                for stage in (histogram ? 0 : 1)..<4 {
                    let ms = Double(ticks[stage * 2 + 1] - ticks[stage * 2]) * scale
                    sum += ms
                    result.stageMS[names[stage], default: []].append(ms)
                    if stage < 3 {
                        let gap = Double(ticks[(stage + 1) * 2] - ticks[stage * 2 + 1]) * scale
                        result.stageMS[names[stage] + "To" + names[stage + 1], default: []].append(gap)
                    }
                }
                let span = Double(active.last! - active.first!) * scale
                result.stageMS["counterSpan", default: []].append(span)
                result.stageMS["commandMinusStages", default: []].append(result.profiledCommandBufferMS[index] - sum)
                // Retain suspect data, but don't label impossible calibration OK.
                if span > result.profiledCommandBufferMS[index] * 1.25 + 0.02 { result.rejectedSamples += 1 }
            }
            result.status = result.rejectedSamples == 0 ? "OK" : "INVALID_SAMPLES_RETAINED"
        } catch {
            result.status = "ERROR"; result.error = error.localizedDescription
        }
        result.thermalAfter = Self.thermal()
        return result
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
    let schemaVersion = 2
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
        status = "Step 3 全套定位：五种实现 / 90 项精度 / 54 组耗时 / 分阶段采样…"
        await renderer.setSleeping(true); await camera.stop(); await renderer.drain()
        do {
            step3Synthetic = try await Task.detached(priority: .userInitiated) {
                try M2Step3Validation(device: renderer.device).run()
            }.value
            try exportM2Step3()
            status = "Step 3 全套定位已导出；对照正确性 \(step3Synthetic?.diagnostics.correctnessPassed == true)，采集完整 \(step3Synthetic?.diagnostics.collectionComplete == true)。日常渲染仍用 baseline；性能失败数据已保留。"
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
