import AVFoundation
import UIKit

enum M2LiveGPUOutput: String, Codable, Sendable {
    case screen, offscreen, masterOnly
}

struct M2LiveGPUCase: Codable, Sendable {
    let name: String
    let output: M2LiveGPUOutput
    let sampleCounters: Bool
    let recordingTransfer: Bool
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
    let missingFrameRecords: Int
    let presentation: [DisplayPresentationEvent]
    let visibilityStart: DisplayVisibilitySample
    let visibilityEnd: DisplayVisibilitySample
}

private struct M2LiveGPUReport: Encodable {
    let schemaVersion = 1
    let timestamp = Date()
    let scope = "Live UHD60 S Apple Log. Warmed production render queue. Mock windows run forward and reverse. HEVC uses a temporary video-only writer. GPU command timestamps are measured independently of optional stage counters. Partial windows and thermal policy changes must be checked before comparing."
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

        let name = "m2_gpu_live_profile.json"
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
        let hevcCase = M2LiveGPUCase(name: "screen_hevc", output: .screen,
            sampleCounters: false, recordingTransfer: true)
        let edrCase = M2LiveGPUCase(name: "edr_screen_recording_transfer", output: .screen,
            sampleCounters: false, recordingTransfer: true)

        func run(_ config: M2LiveGPUCase, round: Int, seconds: Double) async throws {
            report.phase = config.name
            status = "GPU 对照 \(report.windows.count + 1)/14 · \(config.name)"
            try save()
            let window = try await measureLiveGPUWindow(renderer, config: config, round: round, seconds: seconds)
            report.windows.append(window)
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
            for config in mockCases {
                try await run(config, round: 1, seconds: 5)
            }
            for config in mockCases.reversed() {
                try await run(config, round: 2, seconds: 5)
            }

            report.phase = hevcCase.name
            status = "GPU 对照 13/14 · HEVC"
            try save()
            let movie = URL.temporaryDirectory.appendingPathComponent("Halation65-m2-\(UUID().uuidString).mov")
            do {
                let result = try await measureLiveHEVC(renderer, config: hevcCase, url: movie)
                if let window = result.window { report.windows.append(window) }
                report.hevcAudit = result.audit
                report.hevcMovie = result.inspection
            } catch {
                report.hevcAudit = ["result": "FAILED", "error": error.localizedDescription]
            }
            try save()
            try liveGPUCheckpoint()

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
            try await run(edrCase, round: 1, seconds: 8)
            let allWindows = report.windows.count == 14 && report.windows.allSatisfy { $0.window.completed > 0 }
            report.status = allWindows && report.hevcMovie?["firstFrameDecoded"] == "true" ? "COMPLETED" : "PARTIAL"
        } catch {
            report.status = liveGPUProfileCancelRequested || batch3InBackground ? "INTERRUPTED" : "FAILED"
            report.error = error.localizedDescription
        }

        if changedConfiguration {
            await renderer.setSleeping(true)
            await camera.stop()
            await renderer.drain()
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
            status = "GPU 对照 \(report.status) · \(report.windows.count)/14 组 · 已保存 \(name)"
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
        let measurement = M2LiveGPUWindow(config: config, round: round,
            surface: displaySurfaceMode == .sdr ? "SDR" : "EDR",
            actualThermalStart: thermalStart, actualThermalEnd: thermalEnd, opticalControls: controlsStart, window: window,
            fullFrameGPU: TimingDistribution(fullGPU), fullFramesAtOrAbove5MS: fullGPU.filter { $0 >= 5 }.count,
            missingFrameRecords: max(0, window.submitted - frames.count),
            presentation: screen ? trace.filter { sequences.contains($0.frameSequence) && $0.sourcePTS.isFinite } : [],
            visibilityStart: visibilityStart, visibilityEnd: await renderer.displayVisibility())
        if interruption != nil { status = "GPU 对照已中断，正在保存已测数据" }
        return measurement
    }

    private func measureLiveHEVC(_ renderer: M0ProbeRenderer, config: M2LiveGPUCase, url: URL)
        async throws -> (window: M2LiveGPUWindow?, audit: [String: String], inspection: [String: String]) {
        try liveGPUCheckpoint()
        defer { try? FileManager.default.removeItem(at: url) }
        let probe = try M0RecordingProbe(url: url, codec: "HEVC", tenBit: true, fps: 60, audioEnabled: false)
        await renderer.setRecording(probe)
        probe.markRecordRequest()
        let measurement = try? await measureLiveGPUWindow(renderer, config: config, round: 1, seconds: 8)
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
