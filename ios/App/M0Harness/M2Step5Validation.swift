import AVFoundation
import Metal
import UIKit

// Uses the production Pass 2 PSOs. Camera is stopped and GPU drained by caller.
enum M2Step5Validation {
    struct Case: Encodable {
        let tier: String
        let format: String
        let rotation: UInt32
        let assist: Bool
        let cropped: Bool
        let headroom: Float
        let dim: Float
        let maxError: Float
        let blackBarViolations: Int
        let nonFinite: Int
        let passed: Bool
    }
    struct Benchmark: Encodable {
        let format: String
        let commandMS: TimingDistribution
        let scope = "Isolated production Pass2 at 1080x1920, 1920x1080 bgr10a2 input, no drawable/counters; not a System Trace or swapchain pacing result."
    }
    struct Result: Encodable {
        let cases: [Case]
        let benchmarks: [Benchmark]
        let dither: DitherAudit
        let edrHighlightPreserved: Bool
        let passed: Bool
    }
    struct DitherAudit: Encodable {
        let samples: Int
        let standardDeviation: Double
        let meanError: Double
        let maxError: Double
        let passed: Bool
    }

    static func run(device: MTLDevice) throws -> Result {
        func fail(_ text: String) -> NSError {
            NSError(domain: "M2.Step5", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
        }
        guard let library = device.makeDefaultLibrary(), let queue = device.makeCommandQueue() else { throw fail("Metal initialization") }
        let pipeline = try DisplayPipeline(device: device, library: library)
        func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.storageMode = .shared; d.usage = [.shaderRead, .renderTarget]
            guard let t = device.makeTexture(descriptor: d) else { throw fail("Texture allocation") }
            return t
        }
        let source = try texture(.rgba16Float, 4, 4)
        var input = [Float16]()
        for y in 0..<4 { for x in 0..<4 {
            input += [Float16(Float(x)/3), Float16(Float(y)/3), Float16(Float(x+2*y)/9), 1]
        } }
        input.withUnsafeBytes { source.replace(region: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0,
                                               withBytes: $0.baseAddress!, bytesPerRow: 32) }
        let lutDesc = MTLTextureDescriptor()
        lutDesc.textureType = .type3D; lutDesc.pixelFormat = .rgba16Float
        lutDesc.width = 33; lutDesc.height = 33; lutDesc.depth = 33
        lutDesc.storageMode = .shared; lutDesc.usage = .shaderRead
        guard let lut = device.makeTexture(descriptor: lutDesc) else { throw fail("Assist LUT allocation") }
        // An affine, asymmetric LUT has an exact independent analytical oracle.
        var lutBytes = [Float16]()
        for b in 0..<33 { for g in 0..<33 { for r in 0..<33 {
            lutBytes += [Float16(0.05 + 1.35*Float(r)/32), Float16(0.1 + 0.8*Float(g)/32), Float16(0.15 + 0.6*Float(b)/32), 1]
        } } }
        lutBytes.withUnsafeBytes { lut.replace(region: MTLRegionMake3D(0, 0, 0, 33, 33, 33), mipmapLevel: 0, slice: 0,
                                               withBytes: $0.baseAddress!, bytesPerRow: 264, bytesPerImage: 8712) }
        func render(_ output: MTLTexture, _ preview: MTLTexture, _ tier: CaptureTier,
                    _ assist: Bool, _ uniforms: inout FrameUniforms) throws -> Double {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = output
            pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
            guard let cb = queue.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pass),
                  let state = pipeline.state(tier: tier, debug: false, assist: assist, format: output.pixelFormat) else { throw fail("Pass2 encode") }
            enc.label = "Step5.ProductionPass2"
            enc.setRenderPipelineState(state)
            enc.setFragmentTexture(preview, index: 0)
            enc.setFragmentTexture(assist ? lut : nil, index: 7)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
            guard cb.status == .completed else { throw fail(cb.error?.localizedDescription ?? "GPU error") }
            return max(0, cb.gpuEndTime - cb.gpuStartTime) * 1000
        }
        func sampled(_ uv: SIMD2<Float>) -> SIMD3<Float> {
            let p = uv * 4 - SIMD2(repeating: 0.5)
            let x = Int(floor(p.x)), y = Int(floor(p.y))
            let f = p - SIMD2(Float(x), Float(y))
            func value(_ xx: Int, _ yy: Int) -> SIMD3<Float> {
                let i = (min(3, max(0, yy))*4 + min(3, max(0, xx)))*4
                return SIMD3(Float(input[i]), Float(input[i+1]), Float(input[i+2]))
            }
            let a = value(x,y)*(1-f.x) + value(x+1,y)*f.x
            let b = value(x,y+1)*(1-f.x) + value(x+1,y+1)*f.x
            return a*(1-f.y) + b*f.y
        }
        var cases: [Case] = [], edrPreserved = false
        for tier in CaptureTier.allCases {
            for format in [MTLPixelFormat.bgr10a2Unorm, .rgba16Float, .bgra8Unorm] {
                let output = try texture(format, 8, 8)
                for assist in [false, true] { for rotation in UInt32(0)..<4 {
                    for cropped in [false, true] { for finish in [SIMD2<Float>(2,1), SIMD2(1.5,0.65), SIMD2(1,0.3)] {
                        var u = OpticalModulator().makeUniforms(tier: tier, topLeftChroma: false, params: .defaults(for: tier),
                            rotationQuadrants: rotation, histSlot: 0, frameSeq: 17, debugViewMode: 0)
                        u.maxEdrHeadroom = finish.x; u.cinemaDimFactor = finish.y
                        if cropped { u.cropGateMinUV = SIMD2(0,0.3); u.cropGateMaxUV = SIMD2(1,0.7) }
                        _ = try render(output, source, tier, assist, &u)
                        var actual: [SIMD3<Float>] = []
                        if format == .rgba16Float {
                            var bytes = [Float16](repeating: 0, count: 256)
                            bytes.withUnsafeMutableBytes { output.getBytes($0.baseAddress!, bytesPerRow: 64, from: MTLRegionMake2D(0,0,8,8), mipmapLevel: 0) }
                            actual.reserveCapacity(64)
                            for pixel in 0..<64 {
                                let offset = pixel * 4
                                let red = Float(bytes[offset])
                                let green = Float(bytes[offset + 1])
                                let blue = Float(bytes[offset + 2])
                                actual.append(SIMD3<Float>(red, green, blue))
                            }
                        } else {
                            var bytes = [UInt32](repeating: 0, count: 64)
                            bytes.withUnsafeMutableBytes { output.getBytes($0.baseAddress!, bytesPerRow: 32, from: MTLRegionMake2D(0,0,8,8), mipmapLevel: 0) }
                            let tenBit = format == .bgr10a2Unorm
                            let mask: UInt32 = tenBit ? 1023 : 255
                            let redShift = tenBit ? 20 : 16
                            let greenShift = tenBit ? 10 : 8
                            let scale: Float = tenBit ? 1023 : 255
                            actual = bytes.map { p in
                                let red = Float((p >> redShift) & mask)
                                let green = Float((p >> greenShift) & mask)
                                let blue = Float(p & mask)
                                return SIMD3<Float>(red, green, blue) / scale
                            }
                        }
                        var error: Float = 0, black = 0, nonFinite = 0
                        for y in 0..<8 { for x in 0..<8 {
                            let uv = SIMD2((Float(x)+0.5)/8,(Float(y)+0.5)/8)
                            let rotated: SIMD2<Float>
                            switch rotation {
                            case 1: rotated = SIMD2(uv.y,1-uv.x)
                            case 2: rotated = SIMD2(1-uv.x,1-uv.y)
                            case 3: rotated = SIMD2(1-uv.y,uv.x)
                            default: rotated = uv
                            }
                            var c = sampled(rotated)
                            if assist { c = c * SIMD3(1.35,0.8,0.6) + SIMD3(0.05,0.1,0.15) }
                            if format == .rgba16Float {
                                for i in 0..<3 { c[i] = c[i] <= 0.04045 ? c[i]/12.92 : pow((c[i]+0.055)/1.055,2.4) }
                            }
                            let peak = max(c.x,max(c.y,c.z)), span = finish.x - 0.85
                            if peak > 0.85 {
                                let compressed = 0.85 + span*tanh((peak-0.85)/span)
                                c *= 1 + (compressed/max(peak,0.0001)-1)*max(0,2-finish.x)
                            }
                            for i in 0..<3 { c[i] = min(finish.x,max(0,c[i])) * finish.y }
                            let inside = rotated.y >= u.cropGateMinUV.y && rotated.y <= u.cropGateMaxUV.y
                            if !inside { c = .zero }
                            if format != .rgba16Float { for i in 0..<3 { c[i] = min(1,c[i]) } }
                            let a = actual[y*8+x]
                            if !a.x.isFinite || !a.y.isFinite || !a.z.isFinite { nonFinite += 1 }
                            if !inside && a != .zero { black += 1 }
                            if format == .rgba16Float && assist && finish.x == 2 && max(a.x,max(a.y,a.z)) > 1.1 { edrPreserved = true }
                            error = max(error, max(abs(a.x-c.x),max(abs(a.y-c.y),abs(a.z-c.z))))
                        } }
                        cases.append(Case(tier: tier.rawValue, format: String(describing: format), rotation: rotation,
                            assist: assist, cropped: cropped, headroom: finish.x, dim: finish.y, maxError: error,
                            blackBarViolations: black, nonFinite: nonFinite, passed: error < 0.007 && black == 0 && nonFinite == 0))
                    } }
                } }
            }
        }
        let flat = try texture(.rgba16Float,4,4)
        let gray = [Float16](repeating: 0.5,count:64)
        gray.withUnsafeBytes { flat.replace(region: MTLRegionMake2D(0,0,4,4),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:32) }
        let ditherOutput = try texture(.rgba16Float,64,64)
        var ditherUniforms = OpticalModulator().makeUniforms(tier:.s,topLeftChroma:false,params:.defaults(for:.s),
            rotationQuadrants:0,histSlot:0,frameSeq:17,debugViewMode:0)
        ditherUniforms.maxEdrHeadroom = 1; ditherUniforms.cinemaDimFactor = 0.3
        _ = try render(ditherOutput,flat,.s,false,&ditherUniforms)
        var ditherBytes = [Float16](repeating:0,count:64*64*4)
        ditherBytes.withUnsafeMutableBytes { ditherOutput.getBytes($0.baseAddress!,bytesPerRow:64*8,from:MTLRegionMake2D(0,0,64,64),mipmapLevel:0) }
        let samples = (0..<4096).map { Double(ditherBytes[$0*4]) }
        let mean = samples.reduce(0,+)/4096
        let expectedGray = pow((0.5+0.055)/1.055,2.4)*0.3
        let deviation = sqrt(samples.reduce(0) { $0 + pow($1-mean,2) }/4096)
        let grayError = samples.map { abs($0-expectedGray) }.max() ?? .infinity
        let dither = DitherAudit(samples:4096,standardDeviation:deviation,meanError:abs(mean-expectedGray),
            maxError:grayError,passed:deviation > 0.00005 && deviation < 0.0004 && abs(mean-expectedGray) < 0.0002 && grayError < 0.001)
        let preview = try texture(.bgr10a2Unorm,1920,1080)
        let fill = [UInt32](repeating: 0xE0080200, count: 1920*1080)
        fill.withUnsafeBytes { preview.replace(region: MTLRegionMake2D(0,0,1920,1080), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 7680) }
        var benchmarks: [Benchmark] = []
        for format in [MTLPixelFormat.bgr10a2Unorm,.rgba16Float] {
            let target = try texture(format,1080,1920)
            var u = OpticalModulator().makeUniforms(tier: .s, topLeftChroma: false, params: .defaults(for: .s), rotationQuadrants: 1, histSlot: 0, frameSeq: 0, debugViewMode: 0)
            u.maxEdrHeadroom = 1; u.cinemaDimFactor = 0.3
            var times: [Double] = []
            for i in 0..<128 {
                let ms = try render(target,preview,.s,false,&u)
                if i >= 8 { times.append(ms) }
            }
            benchmarks.append(Benchmark(format: String(describing: format),commandMS: TimingDistribution(times)))
        }
        return Result(cases: cases, benchmarks: benchmarks, dither: dither, edrHighlightPreserved: edrPreserved,
                      passed: cases.count == 432 && cases.allSatisfy(\.passed) && edrPreserved && dither.passed)
    }
}

extension M0Batch1Model {
    func runM2Step5Live(durationSeconds: Int = 600) async {
        guard durationSeconds == 30 || durationSeconds == 600 else { return }
        guard controlsMatchCapture, !isRunningAction, let renderer, let selection, selection.fps == 60 else { return }
        autoSleep = false
        let oldIdle = IdleTimerCoordinator.validationIdleDisabled
        let oldThermal = simulatedThermal, oldCinema = cinemaMonitor
        let oldCodec = probeCodec, oldAudio = recordAudio
        IdleTimerCoordinator.validationIdleDisabled = true
        defer {
            IdleTimerCoordinator.validationIdleDisabled = oldIdle
            simulatedThermal = oldThermal; cinemaMonitor = oldCinema; syncMonitorControls()
            probeCodec = oldCodec; recordAudio = oldAudio; busy = false
        }
        probeCodec = "HEVC"; recordAudio = false
        simulatedThermal = "system"; cinemaMonitor = false; syncMonitorControls()
        await startBatch3Recording()
        guard recordingActive else { status = "Step5 录制未启动：\(batch3Status)"; return }
        busy = true
        var samples: [M2Step5TransitionSample] = []
        var interrupted: String?
        _ = await renderer.endWindow()
        await renderer.resetDisplayIntervals()
        let before = await renderer.displaySnapshot()
        await renderer.beginWindow()
        let start = ProcessInfo.processInfo.systemUptime
        // Policy changes while the real encoder is active. No surface mutation.
        simulatedThermal = "fair"; await batch3Tick()
        do {
            // First 6 seconds: fair shoulder, cinema down, cinema up.
            for tick in 0..<60 {
                try await Task.sleep(for: .milliseconds(100))
                guard !batch3InBackground, recordingActive else { throw CancellationError() }
                guard ProcessInfo.processInfo.thermalState != .critical else { throw CancellationError() }
                if tick == 19 { cinemaMonitor = true; syncMonitorControls() }
                if tick == 39 { cinemaMonitor = false; syncMonitorControls() }
                let d = await renderer.displaySnapshot()
                samples.append(M2Step5TransitionSample(elapsedSeconds: ProcessInfo.processInfo.systemUptime-start,
                                                      headroom: d.displayClamp, dim: d.cinemaDimFactor))
            }
            while ProcessInfo.processInfo.systemUptime-start < Double(durationSeconds) {
                status = "Step5 fair 真实录制：\(Int(ProcessInfo.processInfo.systemUptime-start))/\(durationSeconds)秒，保持应用前台…"
                try await Task.sleep(for: .seconds(1))
                guard !batch3InBackground, recordingActive else { throw CancellationError() }
                guard ProcessInfo.processInfo.thermalState != .critical else { throw CancellationError() }
            }
        } catch { interrupted = error.localizedDescription }
        // Drain makes both GPU completion and the master frame counts stable.
        // A concurrent manual stop/background finalizer owns the recorder until
        // batch3Busy clears; do not race its restart or export an unfinished MOV.
        while batch3Busy {
            // Cleanup must keep yielding even if this task has been cancelled.
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { c.resume() }
            }
        }
        await camera.stop(); await renderer.drain()
        for _ in 0..<100 {
            let snapshot = await renderer.displaySnapshot()
            if snapshot.pendingPresentations == 0 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let window = await renderer.endWindow()
        let after = await renderer.displaySnapshot()
        step5LiveRuns.append(M2Step5LiveRun(selection: selection, requestedSeconds: durationSeconds,
            elapsedSeconds: ProcessInfo.processInfo.systemUptime-start, interrupted: interrupted,
            before: before, after: after, transitions: samples, window: window,
            actualThermalAtEnd: thermalStateString(ProcessInfo.processInfo.thermalState)))
        await stopBatch3Recording(reason: interrupted == nil ? "m2_step5_\(durationSeconds)s" : "m2_step5_interrupted")
        do {
            _ = try M0ReportStore.write(M2Step5LiveReport(gitCommit: gitCommit, runs: step5LiveRuns,
                                                        recordings: recordingEvidence),name:"m2_step5_live_report.json")
            status = interrupted == nil ? "Step5 \(durationSeconds)秒录制已导出，需复核原始节奏、MOV 和 Trace；未自动判定通过。"
                : "Step5 中断，原始窗口已保存：\(interrupted!)"
        } catch { status = "Step5 实采报告写入失败：\(error.localizedDescription)" }
    }

    func runM2Step5ShortDiagnostic() async {
        guard ready, !isRunningAction, !shortDisplayDiagnosticRunning, let renderer, let active = selection else { return }
        shortDisplayDiagnosticRunning = true
        defer { shortDisplayDiagnosticRunning = false }
        fps = 60; tier = active.tier; forceTierBMock = false
        displaySurfaceMode = .extendedLinear
        cinemaMonitor = false; monitorAspect = "full"; monitorRotation = 1; syncMonitorControls()
        await applyControls()
        guard controlsMatchCapture, selection?.fps == 60 else {
            status = "30秒诊断未开始：请确认当前镜头支持本底片4K60。"; return
        }
        _ = await renderer.setPresentationTrace(true)
        let marker = Date()
        let collector = Task { @MainActor in
            var samples: [DisplayVisibilitySample] = []
            while !Task.isCancelled {
                samples.append(await renderer.displayVisibility())
                do { try await Task.sleep(for: .milliseconds(500)) } catch { break }
            }
            return samples
        }
        await runM2Step5Live(durationSeconds: 30)
        collector.cancel()
        let visibility = await collector.value
        let events = await renderer.setPresentationTrace(false)
        guard let run = step5LiveRuns.last, run.timestamp >= marker else {
            status = "30秒诊断未生成有效录制窗口：\(batch3Status)"; return
        }
        do {
            _ = try M0ReportStore.write(M2Step5PresentationReport(gitCommit: gitCommit, run: run,
                events: events, visibility: visibility), name: "m2_step5_presentation_diagnostic.json")
            status = "30秒诊断完成：只需导出 m2_step5_presentation_diagnostic.json，不用传视频。"
        } catch { status = "30秒诊断报告保存失败：\(error.localizedDescription)" }
    }

    func validateM2Step5() async {
        guard ready, !isRunningAction, let renderer, let selection else { return }
        busy = true; ready = false; autoSleep = false
        let oldIdle = IdleTimerCoordinator.validationIdleDisabled
        IdleTimerCoordinator.validationIdleDisabled = true
        defer { busy = false; IdleTimerCoordinator.validationIdleDisabled = oldIdle }
        await renderer.setSleeping(true); await camera.stop(); await renderer.drain()
        do {
            let result = try await Task.detached(priority: .userInitiated) { try M2Step5Validation.run(device: renderer.device) }.value
            _ = try M0ReportStore.write(M2Step5Report(gitCommit: gitCommit, synthetic: result), name: "m2_step5_report.json")
            status = "Step5 Pass2 数值 \(result.passed)：\(result.cases.count)项，报告已保存；耗时/节奏/黑闪仍待真机复核。"
        } catch {
            status = "Step5 验证失败：\(error.localizedDescription)"
            _ = try? M0ReportStore.write(["status":"FAILED","error":error.localizedDescription,"gitCommit":gitCommit],name:"m2_step5_report.json")
        }
        if !batch3InBackground {
            do {
                _ = try await camera.start(selection: selection)
                if batch3InBackground { await camera.stop() }
                else { await renderer.setSleeping(false); ready = true }
            } catch { status += "；恢复采集失败：\(error.localizedDescription)" }
        }
        lastActivity = Date(); lastActivityUptime = ProcessInfo.processInfo.systemUptime
    }
}

struct M2Step5Report: Encodable {
    let schemaVersion = 1
    let step = 5
    let timestamp = Date()
    let gitCommit: String
    let synthetic: M2Step5Validation.Result
    let pending = "Pass2 Metal System Trace <0.25ms; 1.5s zero-black-flash transition; 59.94fps ten-minute actual presentation pacing; OLED power remains unmeasured. Float surface is not proof of HDR source content."
}

struct M2Step5TransitionSample: Codable {
    let elapsedSeconds: Double
    let headroom: Float
    let dim: Float
}
struct M2Step5LiveRun: Encodable {
    let timestamp = Date()
    let selection: CaptureSelection
    let requestedSeconds: Int
    let elapsedSeconds: Double
    let interrupted: String?
    let before: M0DisplayAudit
    let after: M0DisplayAudit
    let transitions: [M2Step5TransitionSample]
    let window: WindowTelemetry
    let actualThermalAtEnd: String
}
struct M2Step5LiveReport: Encodable {
    let schemaVersion = 1
    let gitCommit: String
    let runs: [M2Step5LiveRun]
    let recordings: [M0RecordingEvidence]
    let scope = "Simulated fair policy, real HEVC. Review sourceIntervalMS to establish actual camera cadence; a configured 60fps route is not proof of 59.94fps. Raw presentation intervals and all drops remain in report. 30Hz and zero flashes/power are not automatically certified."
}

struct M2Step5PresentationReport: Encodable {
    let schemaVersion = 1
    let gitCommit: String
    let run: M2Step5LiveRun
    let events: [DisplayPresentationEvent]
    let visibility: [DisplayVisibilitySample]
    let scope = "30-second EDR/fair real HEVC diagnostic. Callback and deferred presentedTime captured separately; bounded 4096 events. Visibility is UIKit clipping/hidden state, not proof of compositor visibility. Pass2 samples exclude no-display frames but stage intervals still require Trace."
}
