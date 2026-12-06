import AVFoundation
import QuartzCore
import UIKit

enum M2LiveGPUOutput: String, Codable, Sendable {
    case screen, offscreen, masterOnly
}

struct M2LiveGPUCase: Codable, Sendable {
    let name: String
    let output: M2LiveGPUOutput
    let sampleCounters: Bool
    let recordingTransfer: Bool
    var variant: M2Pass1Variant? = nil
    var oneTap: Bool? = nil
    var privateMaster: Bool? = nil
    var inlineProbes: Bool? = nil
    var pass1Copies: Int? = nil
    var fixture: Int? = nil
}

struct M2LiveGPUFrame: Codable, Sendable {
    let sequence: UInt32
    let capturePTS: Double?
    // Camera PTS and GPU counter ticks have separate clock domains.
    let receivedHostTime: Double
    let renderStart: Double
    let drawableWaitMS: Double?
    let commitHostTime: Double
    let gpuStart: Double?
    let gpuEnd: Double?
    let callbackHostTime: Double
    let completionQueueHostTime: Double
    let completed: Bool
    let sampledCounters: Bool
    let stageTicks: [String]?
    let gpuSecondsPerTick: Double?
    let histogram: Bool
    let encodedPreview: Bool
    let drewToScreen: Bool
    let masterOnly: Bool
    let recordingTransfer: Bool
    let thermalOneTap: Bool
    let histogramSlot: Int
    let lutGeneration: UInt32
    let displayHeadroom: Float
    let displayDimFactor: Float
    var inputSurfaceID: UInt32? = nil
    var outputSurfaceID: UInt32? = nil
    var probeTicks: [String]? = nil
    var inlineProbeResult: Float? = nil

    var gpuMS: Double? {
        guard completed, let gpuStart, let gpuEnd else { return nil }
        return (gpuEnd - gpuStart) * 1000
    }
}

struct M2LiveGPUDrop: Codable, Sendable {
    let kind: String
    let hostTime: Double
    let sourcePTS: Double?
    let reason: String?
}

private struct M2LiveGPUWindow: Encodable {
    let config: M2LiveGPUCase
    let round: Int
    let surface: String
    let actualThermalStart: String
    let actualThermalEnd: String
    let opticalControls: OpticalControlParams
    let window: WindowTelemetry
    let fullFrameGPU: TimingDistribution
    let fullFramesAtOrAbove5MS: Int
    let pass1ToFragmentEndMS: TimingDistribution
    let missingFrameRecords: Int
    let presentation: [DisplayPresentationEvent]
    let visibilityStart: DisplayVisibilitySample
    let visibilityEnd: DisplayVisibilitySample
}

private struct M2LiveGPUReport: Encodable {
    let schemaVersion = 3
    let timestamp = Date()
    let scope = "Live UHD60 S Apple Log. Warmed production render queue. Mock windows run forward and reverse. HEVC uses a temporary video-only writer. GPU command timestamps are measured independently of optional stage counters. Partial windows and thermal policy changes must be checked before comparing."
    let probeScope = "Stage ticks 0/1 Pass0, 2/3 Pass1, 4/5 render vertex/fragment envelope. Inline probes add 6/7 ALU576, 8/9 bandwidth16MiB, optional 10/11 second Pass1. Probe and double-dispatch windows alter load and power behavior. Streaming buffers cycle four 16MiB regions, residency unmeasured. Raw clocks retained with calibration. Deadline overruns slip, actual intervals determine cadence. Packed pyramid resamples C into B-resolution alpha. LUT65 resamples the existing 33-cube with tetrahedral interpolation. Original 5ms gate retained."
    let replayScope = "Same captured pixels copied to six source IOSurfaces and six separate destinations. Replay keeps effect parameters and recording transfer fixed. ALU-only windows measure relative throughput in separate commands rather than GPU clock frequency. Output comparisons sample 8192 positions per variant across captured, ramp, checkerboard, chroma patches and deterministic noise inputs."
    let gitCommit: String
    let deviceModel = hardwareModel()
    let iOSVersion: String
    let lutStrength: Float
    let monitorRotation: UInt32
    let monitorAspect: String
    let cinemaMonitor: Bool
    var status = "RUNNING"
    var phase = "prepare"
    var appliedSelection: CaptureSelection?
    var cameraConfiguration: [String: String] = [:]
    var policyEvents: [M0PolicyEvidence] = []
    var windows: [M2LiveGPUWindow] = []
    var hevcAudit: [String: String]?
    var hevcMovie: [String: String]?
    var hevcExperiments: [[String: [String: String]]] = []
    var replay: [M2ReplayWindow] = []
    var outputChecks: [M2Pass1OutputCheck] = []
    var failedCases: [String: String] = [:]
    var error: String?
    var restorationError: String?
}

extension M0Batch1Model {
    func runM2LiveGPUProfile() async {
        guard ready, !isRunningAction, !liveGPUProfileRunning, let renderer, let original = selection else { return }
        guard let wide = capability?.lenses.first(where: {
            $0.position == "back" && $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue
        }), DeviceTierPolicy.select(lens: wide, fps: 60, requested: .s) != nil else {
            status = "GPU 对照需要主摄支持 S 档 4K60"
            return
        }

        let name = "m2_expert_diagnosis.json"
        let originalControls = (lensID, fps, tier, forceTierBMock)
        let originalRender = (workMode, debugViewMode, diagnosticAuditsEnabled, opticalParams)
        let originalThermal = simulatedThermal
        let originalSurface = displaySurfaceMode
        let originalAutoSleep = autoSleep
        let originalIdleTimer = UIApplication.shared.isIdleTimerDisabled
        let initialPolicyCount = policyEvidence.count
        var report = M2LiveGPUReport(gitCommit: gitCommit, iOSVersion: UIDevice.current.systemVersion,
            lutStrength: strength, monitorRotation: monitorRotation, monitorAspect: monitorAspect, cinemaMonitor: cinemaMonitor)
        liveGPUProfileRunning = true
        liveGPUProfileCancelRequested = false
        autoSleep = false
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            busy = false
            liveGPUProfileRunning = false
            if ready { autoSleep = originalAutoSleep }
            UIApplication.shared.isIdleTimerDisabled = originalIdleTimer
            lastActivity = Date()
            lastActivityUptime = ProcessInfo.processInfo.systemUptime
        }

        func save() throws {
            report.policyEvents = Array(policyEvidence.dropFirst(initialPolicyCount))
            _ = try M0ReportStore.write(report, name: name)
        }

        let mockCases: [M2LiveGPUCase] = [
            .init(name: "screen_counters_on", output: .screen, sampleCounters: true, recordingTransfer: false),
            .init(name: "screen_counters_off", output: .screen, sampleCounters: false, recordingTransfer: false),
            .init(name: "offscreen_counters_off", output: .offscreen, sampleCounters: false, recordingTransfer: false),
            .init(name: "offscreen_counters_on", output: .offscreen, sampleCounters: true, recordingTransfer: false),
            .init(name: "master_only", output: .masterOnly, sampleCounters: false, recordingTransfer: false),
            .init(name: "screen_recording_transfer", output: .screen, sampleCounters: false, recordingTransfer: true)
        ]
        let hevcCase = M2LiveGPUCase(name: "hevc_offscreen_probes", output: .offscreen,
            sampleCounters: true, recordingTransfer: true, inlineProbes: true)
        let edrCase = M2LiveGPUCase(name: "edr_screen_recording_transfer", output: .screen,
            sampleCounters: false, recordingTransfer: true)
        let isolated: [M2LiveGPUCase] = [
            .init(name: "pass1_original", output: .offscreen, sampleCounters: true, recordingTransfer: true),
            .init(name: "pass1_private_master", output: .offscreen, sampleCounters: true, recordingTransfer: true, privateMaster: true),
            .init(name: "pass1_32x8", output: .offscreen, sampleCounters: true, recordingTransfer: true, variant: .wide32),
            .init(name: "pass1_64x4", output: .offscreen, sampleCounters: true, recordingTransfer: true, variant: .wide64),
            .init(name: "pass1_one_tap", output: .offscreen, sampleCounters: true, recordingTransfer: true, oneTap: true),
            .init(name: "pass1_center_read", output: .offscreen, sampleCounters: true, recordingTransfer: true, variant: .centerRead),
            .init(name: "pass1_trilinear", output: .offscreen, sampleCounters: true, recordingTransfer: true, variant: .trilinear),
            .init(name: "pass1_transfer_simplified", output: .offscreen, sampleCounters: true, recordingTransfer: true, variant: .reducedTransfer),
            .init(name: "pass1_scalar_ltm", output: .offscreen, sampleCounters: true, recordingTransfer: true, variant: .scalarLTM),
            .init(name: "pass1_transfer_disabled", output: .offscreen, sampleCounters: true, recordingTransfer: false)
        ]
        let expert: [M2LiveGPUCase] = [
            .init(name: "inline_control", output: .offscreen, sampleCounters: true, recordingTransfer: true),
            .init(name: "inline_probes", output: .offscreen, sampleCounters: true, recordingTransfer: true, inlineProbes: true),
            .init(name: "inline_double_pass1", output: .offscreen, sampleCounters: true, recordingTransfer: true, inlineProbes: true, pass1Copies: 2)
        ]
        let candidates: [M2Pass1Variant] = [.tetraTwoSample, .packedLUT, .packedTwoSample, .lut65,
            .sharedDesharp, .decodeAfterMean, .symmetricTwoTap, .step4Disabled, .step4Branched, .step4Curves,
            .packedPyramid, .conservative, .combined,
            .inverseLTMDisabled, .halfLuma, .halationOnly, .vignetteOnly]
        let newCases = candidates.map { M2LiveGPUCase(name: "expert_\($0)", output: .offscreen,
            sampleCounters: true, recordingTransfer: true, variant: $0) }
        let allIsolated = isolated + newCases
        let windowCount = mockCases.count * 2 + allIsolated.count * 2 + expert.count + 5

        func run(_ config: M2LiveGPUCase, round: Int, seconds: Double) async throws {
            report.phase = config.name
            status = "实时 GPU 对照 \(report.windows.count + 1)/\(windowCount) · \(config.name)"
            try save()
            do {
                let window = try await measureLiveGPUWindow(renderer, config: config, round: round, seconds: seconds)
                report.windows.append(window)
            } catch {
                try liveGPUCheckpoint()
                report.failedCases[config.name + "_round" + String(round)] = error.localizedDescription
            }
            try save()
            try liveGPUCheckpoint()
        }

        var changedConfiguration = false
        do {
            try save()
            changedConfiguration = true
            lensID = wide.id; fps = 60; tier = .s; forceTierBMock = false
            simulatedThermal = "system"
            displaySurfaceMode = .sdr
            workMode = .recDualOut; debugViewMode = .normal; diagnosticAuditsEnabled = false
            await applyControls()
            busy = true
            guard ready, let active = selection, active.fps == 60, active.tier == .s, active.deviceID == wide.id else {
                throw liveGPUFailure("未能启动主摄 S 档 4K60")
            }
            report.appliedSelection = active
            await camera.setPowerState(.recordingDualOut)
            report.cameraConfiguration = await camera.powerAudit()

            report.phase = "capture_replay_source"
            status = "正在准备 4K 重放基准"
            guard await renderer.captureProfileFrame() else { throw liveGPUFailure("无法取得重放用的 4K 帧") }
            await renderer.setSleeping(true)
            await camera.stop()
            await renderer.drain()
            try liveGPUCheckpoint()
            try await renderer.preparePass1Replay()
            let offlineCases = M2ReplayCase.offline + M2ReplayCase.expertOffline
            for round in 1...2 {
                for config in round == 1 ? offlineCases : Array(offlineCases.reversed()) {
                    report.phase = config.name
                    status = "GPU 重放 · \(config.name) · 第 \(round) 轮"
                    try save()
                    report.replay.append(try await measurePass1Replay(renderer, config: config, round: round))
                    try save()
                }
            }
            _ = try await camera.start(selection: active)
            await camera.setPowerState(.recordingDualOut)
            try await liveGPUWait(seconds: 1)
            for config in M2ReplayCase.withCamera + M2ReplayCase.expertCamera {
                report.phase = config.name
                status = "GPU 重放 · \(config.name)"
                report.replay.append(try await measurePass1Replay(renderer, config: config, round: 1))
                try save()
            }
            await camera.stop()
            await renderer.drain()
            for config in allIsolated.dropFirst() {
                try liveGPUCheckpoint()
                report.phase = "check_\(config.name)"
                for fixture in 0...4 {
                    var check = config
                    check.fixture = fixture
                    do {
                        report.outputChecks.append(try await renderer.checkPass1Output(check))
                    } catch {
                        try liveGPUCheckpoint()
                        report.failedCases[config.name + "_fixture" + String(fixture)] = error.localizedDescription
                    }
                }
                try save()
            }
            await renderer.releasePass1Replay()
            _ = try await camera.start(selection: active)
            await camera.setPowerState(.recordingDualOut)
            await renderer.setSleeping(false)
            for config in mockCases {
                try await run(config, round: 1, seconds: 5)
            }
            for config in mockCases.reversed() {
                try await run(config, round: 2, seconds: 5)
            }
            for round in 1...2 {
                for config in round == 1 ? allIsolated : Array(allIsolated.reversed()) {
                    try await run(config, round: round, seconds: 4)
                }
            }

            for config in expert { try await run(config, round: 1, seconds: 10) }

            let hevcCases = [
                M2LiveGPUCase(name: "hevc_offscreen_control", output: .offscreen, sampleCounters: true, recordingTransfer: true),
                hevcCase,
                M2LiveGPUCase(name: "hevc_conservative", output: .offscreen, sampleCounters: true, recordingTransfer: true, variant: .conservative),
                M2LiveGPUCase(name: "hevc_combined", output: .offscreen, sampleCounters: true, recordingTransfer: true, variant: .combined)
            ]
            for config in hevcCases {
                report.phase = config.name
                status = "真实 HEVC 对照 · " + config.name
                try save()
                let movie = URL.temporaryDirectory.appendingPathComponent("Halation65-m2-\(UUID().uuidString).mov")
                do {
                    let result = try await measureLiveHEVC(renderer, config: config, url: movie)
                    if let window = result.window { report.windows.append(window) }
                    report.hevcAudit = result.audit
                    report.hevcMovie = result.inspection
                    report.hevcExperiments.append(["config": ["name": config.name], "audit": result.audit, "movie": result.inspection])
                } catch {
                    try liveGPUCheckpoint()
                    report.failedCases[config.name] = error.localizedDescription
                }
                try save()
                try liveGPUCheckpoint()
            }

            report.phase = edrCase.name
            await renderer.setSleeping(true)
            await camera.stop()
            await renderer.drain()
            try liveGPUCheckpoint()
            try await renderer.configureDisplaySurface(.extendedLinear)
            displaySurfaceMode = .extendedLinear
            _ = try await camera.start(selection: active)
            try liveGPUCheckpoint()
            await camera.setPowerState(.recordingDualOut)
            await renderer.setSleeping(false)
            try await run(edrCase, round: 1, seconds: 10)
            let allWindows = report.windows.count == windowCount && report.windows.allSatisfy { $0.window.completed > 0 }
            report.status = allWindows && report.failedCases.isEmpty && report.hevcExperiments.count == 4 && report.hevcExperiments.allSatisfy {
                $0["movie"]?["firstFrameDecoded"] == "true" && $0["audit"]?["videoDropsOrFailures"] == "0"
            } ? "COMPLETED" : "PARTIAL"
        } catch {
            report.status = liveGPUProfileCancelRequested || batch3InBackground ? "INTERRUPTED" : "FAILED"
            report.error = error.localizedDescription
        }

        if changedConfiguration {
            await renderer.setSleeping(true)
            await camera.stop()
            await renderer.drain()
            await renderer.releasePass1Replay()
            await renderer.discardProfileFrame()
            await renderer.setRecording(nil)
            try? await renderer.setLiveProfileCase(nil)
            _ = await renderer.setPresentationTrace(false)
            lensID = original.deviceID; fps = original.fps; tier = original.tier; forceTierBMock = original.forceTierBMock
            (workMode, debugViewMode, diagnosticAuditsEnabled, opticalParams) = originalRender
            displaySurfaceMode = originalSurface
            simulatedThermal = originalThermal
            busy = false
            if !batch3InBackground && sleepStage == "awake" {
                await applyControls()
                opticalParams = originalRender.3
                syncOpticalControls()
                if !ready || selection != original { report.restorationError = "原采集配置恢复失败" }
            }
            (lensID, fps, tier, forceTierBMock) = originalControls
        }
        do {
            try save()
            status = "GPU 对照 \(report.status) · 已保存 \(name)"
        } catch {
            status = "GPU 对照报告保存失败，\(error.localizedDescription)"
        }
    }

    private func measureLiveGPUWindow(_ renderer: M0ProbeRenderer, config: M2LiveGPUCase,
                                      round: Int, seconds: Double) async throws -> M2LiveGPUWindow {
        try liveGPUCheckpoint()
        try await renderer.setLiveProfileCase(config)
        try await liveGPUWait(seconds: 1)
        let screen = config.output == .screen
        _ = await renderer.setPresentationTrace(screen)
        let visibilityStart = await renderer.displayVisibility()
        let thermalStart = thermalStateString(ProcessInfo.processInfo.thermalState)
        let controlsStart = opticalParams
        await renderer.beginWindow(collectLiveProfile: true)
        var interruption: Error?
        do { try await liveGPUWait(seconds: seconds) }
        catch { interruption = error }
        let window = await renderer.endWindow()
        let thermalEnd = thermalStateString(ProcessInfo.processInfo.thermalState)
        if screen { try? await Task.sleep(for: .milliseconds(300)) }
        let trace = await renderer.setPresentationTrace(false)
        let frames = window.liveProfileFrames ?? []
        let sequences = Set(frames.filter(\.drewToScreen).map(\.sequence))
        let fullGPU = frames.filter { $0.encodedPreview && !$0.masterOnly }.compactMap(\.gpuMS)
        let residual = frames.compactMap { frame -> Double? in
            guard frame.completed, frame.encodedPreview, let ticks = frame.stageTicks, ticks.count == 6,
                  let endPass1 = UInt64(ticks[3]), let endFragment = UInt64(ticks[5]),
                  let ratio = frame.gpuSecondsPerTick, endFragment >= endPass1, endFragment < UInt64.max else { return nil }
            return Double(endFragment - endPass1) * ratio * 1000
        }
        let measurement = M2LiveGPUWindow(config: config, round: round,
            surface: displaySurfaceMode == .sdr ? "SDR" : "EDR",
            actualThermalStart: thermalStart, actualThermalEnd: thermalEnd, opticalControls: controlsStart, window: window,
            fullFrameGPU: TimingDistribution(fullGPU), fullFramesAtOrAbove5MS: fullGPU.filter { $0 >= 5 }.count,
            pass1ToFragmentEndMS: TimingDistribution(residual),
            missingFrameRecords: max(0, window.submitted - frames.count),
            presentation: screen ? trace.filter { sequences.contains($0.frameSequence) && $0.sourcePTS.isFinite } : [],
            visibilityStart: visibilityStart, visibilityEnd: await renderer.displayVisibility())
        if interruption != nil { status = "GPU 对照已中断，正在保存已测数据" }
        return measurement
    }

    private func measurePass1Replay(_ renderer: M0ProbeRenderer, config: M2ReplayCase,
                                    round: Int) async throws -> M2ReplayWindow {
        let startThermal = thermalStateString(ProcessInfo.processInfo.thermalState)
        let cameraBefore = Int((await camera.powerAudit())["captureReceived"] ?? "")
        var samples: [M2ReplaySample] = []
        var deadline = CACurrentMediaTime()
        for i in 0..<(config.measuredFrames + 24) {
            if i % 12 == 0 { try liveGPUCheckpoint() }
            if config.paced {
                let delay = deadline - CACurrentMediaTime()
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                // Missed deadlines slip rather than causing an artificial burst.
                let interval = (config.intervalMS ?? (1000.0 / 60.0)) / 1000.0
                deadline += interval
                if deadline < CACurrentMediaTime() { deadline = CACurrentMediaTime() + interval }
            }
            let sample = try await renderer.runReplaySample(config, number: i)
            if i >= 24 { samples.append(sample) }
        }
        let cameraAfter = Int((await camera.powerAudit())["captureReceived"] ?? "")
        let captureDelta = cameraBefore.flatMap { before in cameraAfter.map { $0 - before } }
        let intervals = zip(samples.dropFirst(), samples).map { ($0.commit - $1.commit) * 1000 }
        let gpu = samples.map(\.gpuMS)
        return M2ReplayWindow(config: config, round: round, thermalStart: startThermal,
            thermalEnd: thermalStateString(ProcessInfo.processInfo.thermalState), gpuMS: TimingDistribution(gpu),
            commitIntervalMS: TimingDistribution(intervals), framesAtOrAbove5MS: gpu.filter { $0 >= 5 }.count,
            captureReceivedDelta: captureDelta, samples: samples)
    }

    private func measureLiveHEVC(_ renderer: M0ProbeRenderer, config: M2LiveGPUCase, url: URL)
        async throws -> (window: M2LiveGPUWindow?, audit: [String: String], inspection: [String: String]) {
        try liveGPUCheckpoint()
        defer { try? FileManager.default.removeItem(at: url) }
        let probe = try M0RecordingProbe(url: url, codec: "HEVC", tenBit: true, fps: 60, audioEnabled: false)
        await renderer.setRecording(probe)
        probe.markRecordRequest()
        let measurement = try? await measureLiveGPUWindow(renderer, config: config, round: 1, seconds: 10)
        await renderer.setSleeping(true)
        await renderer.drain()
        await renderer.setRecording(nil)
        let audit: [String: String] = await withCheckedContinuation { c in probe.finish { c.resume(returning: $0) } }
        let inspection = await M0MovieInspector.inspect(url)
        if !batch3InBackground, sleepStage == "awake" { await renderer.setSleeping(false) }
        return (measurement, audit, inspection)
    }

    private func liveGPUWait(seconds: Double) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            try liveGPUCheckpoint()
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func liveGPUCheckpoint() throws {
        guard !liveGPUProfileCancelRequested, !batch3InBackground, sleepStage == "awake", !Task.isCancelled else {
            throw liveGPUFailure("测试中断")
        }
        guard ProcessInfo.processInfo.thermalState != .critical else {
            throw liveGPUFailure("手机温度过高，测试已结束")
        }
    }

    private func liveGPUFailure(_ message: String) -> NSError {
        NSError(domain: "M2.LiveGPUProfile", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
