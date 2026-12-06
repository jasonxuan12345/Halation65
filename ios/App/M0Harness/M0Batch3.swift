import AVFoundation
import UIKit

// Native implementation serializes encoder/writer mutations and retains immutable pool configuration.
extension M0RecordingProbe: @unchecked Sendable {}

struct M0DisplayAudit: Codable {
    var presentedFrames = 0
    var suppressedFrames = 0
    var drawableUnavailable = 0
    var drawableRequests = 0
    var pass2Encoded = 0
    var pendingPresentations = 0
    var presentationCallbacks = 0
    var nonPositivePresentationTimes = 0
    var presentationTraceOverflow = 0
    var minimumDurationPresents = 0
    var noPreviewFrames = 0
    var oddFairRecordingFrames = 0
    var oddDrawableRequests = 0
    var oddPass2Encoded = 0
    var cinemaDimFactor: Float = 1
    var surfaceMode = "sdr"
    var requestedIntervalSeconds = 0.0
    var displayClamp: Float = 2
    var intervalMS: [Double] = []
    var sourceIntervalMS: [Double] = []
    // A float surface alone does not certify HDR source content or OLED power.
    var extendedDynamicRangeEnabled = false
}

struct M0SleepEvidence: Codable {
    let timestamp: Date
    let kind: String
    let trigger: String
    let idleSeconds: Double
    let captureStopped: Bool
    var captureAudit: [String: String] = [:]
}

struct M0WakeEvidence: Codable {
    let timestamp: Date
    let kind: String
    let wakeMS: Double
    let firstGPUFrameSeen: Bool
    let firstPresentedFrameSeen: Bool
    let gpuErrorDelta: Int
    let error: String?
    var validPresentedFrames = 0
    var captureAudit: [String: String] = [:]
}

struct M0PolicyEvidence: Codable {
    let timestamp: Date
    let actualThermal: String
    let requestedThermal: String
    let previewInterval: Double
    let serious1Tap: Bool
    let criticalStopRequested: Bool
}

struct M0RecordingEvidence: Codable {
    let timestamp: Date
    let selection: CaptureSelection
    let stopReason: String
    let audit: [String: String]
    let movieInspection: [String: String]
    let renderWindow: WindowTelemetry?
}

struct M0DisplayRun: Codable {
    let timestamp: Date
    let actualThermal: String
    let override: String
    let presentedFrames: Int
    let presentationIntervalMS: TimingDistribution
    let display: M0DisplayAudit
    let window: WindowTelemetry
}

struct M0RecordingRestore {
    let workMode: PipelineWorkMode
    let debug: DebugViewMode
    let diagnostics: Bool
}

struct M0Batch3Report: Encodable {
    let schemaVersion = 1
    let batch = 3
    let timestamp = Date()
    let gitCommit: String
    let buildConfig: BuildConfigurationAudit
    let deviceModel: String
    let iOSVersion: String
    let sleepStage: String
    let autoSleep: Bool
    let wakeEvidence: [M0WakeEvidence]
    let sleepEvidence: [M0SleepEvidence]
    let thermalPolicies: [M0PolicyEvidence]
    let display: M0DisplayAudit
    let recordings: [M0RecordingEvidence]
    let displayRuns: [M0DisplayRun]
    let proResCapability: [EncoderCapability]
    let currentRender: RenderTelemetry
    let scope = "DR-011 baseline feasibility only. Actual wake, heat, MOV and playback results require device review; performance and fine calibration are follow-ups."
    let sleepPolicy = "M2 Step 2: at 60fps, 8s idle AND gyro norm<0.05 drops odd capture callbacks; sensor timing unchanged. 45s idle or face-down parks capture. Deep wake restores clamped controls before restart, waits for two GPU-completed AND presented frames, fades mask 120ms, then restores auto controls. 50 accelerated deep cycles do not replace real threshold or visual checks."
    let limits = "Surface mode is recorded; thermal overrides are simulations. No OLED power, final HLG calibration, long-duration A/V sync or production interruption recovery certification. Inspect exported MOV using verify_batch3_movie.py and external players."
}

struct M2Step2Report: Encodable {
    let schemaVersion = 1
    let step = 2
    let timestamp = Date()
    let gitCommit: String
    let deviceModel: String
    let iOSVersion: String
    let powerState: StreamPowerState
    let motionAvailable: Bool
    let captureAudit: [String: String]
    let sleepEvidence: [M0SleepEvidence]
    let wakeEvidence: [M0WakeEvidence]
    let successfulDeepWakes: Int
    let failedDeepWakes: Int
    let fiftyDeepCyclesPassed: Bool
    let render: RenderTelemetry
    let visualAcceptance = "Requires human verification of 8s 60->30Hz brightness/focus stability and 50 deep wakes without black/overexposed flashes. Automated gate records do not certify image appearance."
}

enum M0MovieInspector {
    static func inspect(_ url: URL) async -> [String: String] {
        var result: [String: String] = [:]
        do {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            result["durationSeconds"] = String(CMTimeGetSeconds(duration))
            result["bytes"] = String((try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
            let videos = try await asset.loadTracks(withMediaType: .video)
            let audios = try await asset.loadTracks(withMediaType: .audio)
            result["videoTracks"] = String(videos.count)
            result["audioTracks"] = String(audios.count)
            guard let track = videos.first else { throw NSError(domain: "M0.Movie", code: 1) }
            let size = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let descriptions = try await track.load(.formatDescriptions)
            result["codedSize"] = "\(size.width)x\(size.height)"
            result["preferredTransform"] = String(describing: transform)
            if let description = descriptions.first {
                result["codecFourCC"] = fourCC(CMFormatDescriptionGetMediaSubType(description))
                result["formatExtensions"] = String(describing: CMFormatDescriptionGetExtensions(description))
            }
            // Decode one real compressed file frame, separately from GPU buffer audit.
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw NSError(domain: "M0.Movie", code: 2) }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? NSError(domain: "M0.Movie", code: 3) }
            let sample = output.copyNextSampleBuffer()
            result["firstFrameDecoded"] = String(sample.flatMap { CMSampleBufferGetImageBuffer($0) } != nil)
            reader.cancelReading()
            result["result"] = sample == nil ? "FAILED_DECODE" : "INSPECTED_REQUIRES_EXTERNAL_PLAYBACK"
        } catch {
            result["result"] = "FAILED"
            result["error"] = error.localizedDescription
        }
        return result
    }
}

extension M0Batch1Model {
    func syncMonitorControls() {
        let aspect: Float? = monitorAspect == "xpan" ? 65.0 / 24.0 : (monitorAspect == "wide" ? 2.35 : nil)
        renderer?.setMonitorControls(cinema: cinemaMonitor, rotation: monitorRotation, aspect: aspect)
    }
    func touchBatch3() {
        cameraPower.touch()
        lastActivity = Date()
        lastActivityUptime = ProcessInfo.processInfo.systemUptime
        if sleepStage != "awake", !batch3Busy, !busy, !recordingActive, !batch3InBackground, !m4QuickRunning {
            if sleepStage == "light" { activateLightPreview() }
            else { Task { await wakeBatch3() } }
        }
    }

    private func activateLightPreview() {
        sleepStage = "awake"; ready = true
        // No wake wait or UI busy state: a shutter tap can proceed immediately.
        Task { await camera.setPowerState(.activeIdle) }
    }

    func configureAutomaticSleep() {
        touchBatch3()
        if autoSleep {
            motion.onMovement = { [weak self] in
                guard let self else { return }
                // Motion wakes light sleep; stopped capture requires a touch.
                self.lastActivity = Date()
                self.lastActivityUptime = ProcessInfo.processInfo.systemUptime
                if self.sleepStage == "light", !self.batch3Busy { self.activateLightPreview() }
            }
            motion.start()
        } else { motion.stop() }
    }

    func batch3Tick() async {
        await m4PowerTick()
        guard !batch3InBackground else { return }
        let actual = thermalStateString(ProcessInfo.processInfo.thermalState)
        let effective = simulatedThermal == "system" ? actual : simulatedThermal
        let limited = ["fair", "serious", "critical"].contains(effective)
        let serious = ["serious", "critical"].contains(effective)
        // M4 renderer receives only the resolved policy from m4PowerTick.
        // Keep policy ownership in the model so later UI updates cannot undo it.
        if opticalParams.seriousThermal1Tap != serious {
            opticalParams.seriousThermal1Tap = serious
            syncOpticalControls()
        }
        let policyKey = "\(actual)/\(simulatedThermal)"
        if lastPolicy != policyKey {
            lastPolicy = policyKey
            policyEvidence.append(M0PolicyEvidence(timestamp: Date(), actualThermal: actual,
                requestedThermal: simulatedThermal, previewInterval: limited ? 0.032 : 0,
                serious1Tap: serious, criticalStopRequested: effective == "critical"))
        }
        if effective == "critical", recordingActive, !batch3Busy {
            await stopBatch3Recording(reason: "thermal_critical_\(simulatedThermal == "system" ? "actual" : "simulated")")
        }
        guard autoSleep, !busy, !sweeping, !benchmarking, !batch3Busy, !recordingActive, !m4QuickRunning else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let desired = StreamPowerPolicy.desiredState(current: streamPowerState, fps: selection?.fps ?? fps,
            idleSeconds: now - lastActivityUptime, stationarySeconds: motion.stationarySeconds(at: now),
            faceDown: motion.faceDown(at: now), touchActive: touchActive)
        if desired == .deepSleepStopped, streamPowerState != desired { await sleepBatch3(deep: true, trigger: "automatic") }
        else if desired == .lightSleep30Hz, streamPowerState != desired { await sleepBatch3(deep: false, trigger: "automatic") }
        else if desired == .activeIdle, streamPowerState == .lightSleep30Hz { await wakeBatch3() }
    }

    func sleepBatch3(deep: Bool, trigger: String = "manual") async {
        guard !batch3Busy, !recordingActive, !busy, !sweeping, !benchmarking else { return }
        batch3Busy = true
        await enterProbeSleep(deep: deep, trigger: trigger)
        batch3Busy = false
    }

    private func enterProbeSleep(deep: Bool, trigger: String = "manual") async {
        guard let renderer else { return }
        if deep {
            ready = false; wakeMaskOpacity = 1
            if sleepRestoreMode == nil { sleepRestoreMode = workMode }
            workMode = .idle1080p; syncOpticalControls()
            await renderer.setSleeping(true)
            await camera.suspendForDeepSleep()
            await renderer.drain()
            sleepStage = "deep"
        } else {
            guard selection?.fps == 60 else { batch3Status = "30Hz 轻睡眠仅用于 60fps 采集档"; return }
            await camera.setPowerState(.lightSleep30Hz)
            sleepStage = "light" // Preview keeps rendering; no sensor/format change.
        }
        var evidence = M0SleepEvidence(timestamp: Date(), kind: sleepStage, trigger: trigger,
            idleSeconds: max(0, ProcessInfo.processInfo.systemUptime - lastActivityUptime), captureStopped: deep)
        evidence.captureAudit = await camera.powerAudit()
        sleepEvidence.append(evidence)
        batch3Status = deep ? "深睡眠：控制参数已缓存，相机停止，轻触唤醒" : "轻睡眠：60fps 采集不变，丢弃奇数帧，约 30fps 实时预览"
    }

    func wakeBatch3() async {
        guard !batch3Busy, !busy, !sweeping, !benchmarking, !recordingActive, !m4QuickRunning, sleepStage != "awake" else { return }
        batch3Busy = true
        await performProbeWake()
        batch3Busy = false
    }

    private func performProbeWake() async {
        guard let renderer, selection != nil, !batch3InBackground else { return }
        let kind = sleepStage
        let baseline = await renderer.snapshot()
        let beforeAudit = await camera.powerAudit()
        let start = ProcessInfo.processInfo.systemUptime
        if kind == "light" {
            await camera.setPowerState(.activeIdle)
            sleepStage = "awake"; ready = true
            lastActivity = Date(); lastActivityUptime = ProcessInfo.processInfo.systemUptime
            batch3Status = "轻睡眠已立即唤醒，采集参数保持不变"
            return
        }
        var failure: String?
        let epoch = await renderer.beginWake()
        do {
            try await camera.resumeFromDeepSleep()
        } catch { failure = error.localizedDescription }
        var gate = await renderer.wakeSnapshot()
        while failure == nil && ProcessInfo.processInfo.systemUptime - start < 5 && !batch3InBackground && !Task.isCancelled {
            gate = await renderer.wakeSnapshot()
            if gate.epoch == epoch && gate.ready { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        if failure == nil && (gate.epoch != epoch || !gate.ready) { failure = "未在 5 秒内完成第二帧有效呈现" }
        if failure == nil && !batch3InBackground && !Task.isCancelled {
            wakeMaskOpacity = 0 // SwiftUI applies the 120ms fade.
            do {
                try await Task.sleep(for: .milliseconds(120))
                if batch3InBackground { failure = "Background interrupted wake" }
                else { try await camera.finishWake() }
            } catch { failure = error.localizedDescription }
        }
        if batch3InBackground || Task.isCancelled { failure = "Background/cancellation interrupted wake" }
        let end = await renderer.snapshot()
        ready = gate.ready && gate.epoch == epoch && failure == nil && end.gpuErrors == baseline.gpuErrors
        var evidence = M0WakeEvidence(timestamp: Date(), kind: kind,
            wakeMS: (ProcessInfo.processInfo.systemUptime-start)*1000, firstGPUFrameSeen: end.rendered > baseline.rendered,
            firstPresentedFrameSeen: gate.validPresentedFrames > 0,
            gpuErrorDelta: end.gpuErrors-baseline.gpuErrors, error: failure)
        evidence.validPresentedFrames = gate.validPresentedFrames
        evidence.captureAudit = await camera.powerAudit()
        evidence.captureAudit["configurationUnchangedAcrossWake"] = String(
            beforeAudit["configurationCount"] == evidence.captureAudit["configurationCount"])
        wakeEvidence.append(evidence)
        sleepStage = ready ? "awake" : "deep"
        if !ready {
            wakeMaskOpacity = 1
            await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
        } else if let restore = sleepRestoreMode {
            workMode = restore; sleepRestoreMode = nil; syncOpticalControls()
        }
        lastActivity = Date(); lastActivityUptime = ProcessInfo.processInfo.systemUptime
        batch3Status = ready ? "唤醒成功：第二帧有效呈现 → 120ms 揭幕 → 恢复自动控制（累计 \(wakeEvidence.count) 次）" : "唤醒失败，遮罩保留，可重试：\(failure ?? "GPU 错误")"
    }

    func runWakeCycles() async {
        guard controlsMatchCapture, !isRunningAction else { return }
        autoSleep = false
        batch3Busy = true
        wakeLoopCancelled = false
        let previousIdleTimer = IdleTimerCoordinator.validationIdleDisabled
        IdleTimerCoordinator.validationIdleDisabled = true
        defer { IdleTimerCoordinator.validationIdleDisabled = previousIdleTimer }
        for index in 0..<50 {
            if wakeLoopCancelled || batch3InBackground { break }
            await enterProbeSleep(deep: true, trigger: "accelerated_deep_cycle")
            try? await Task.sleep(for: .milliseconds(150))
            if wakeLoopCancelled || batch3InBackground { break }
            await performProbeWake()
            if !ready { break }
            batch3Status = "50 次深睡眠唤醒：\(index + 1)/50"
        }
        batch3Busy = false
        await exportBatch3()
    }

    func runDisplayProbe() async {
        guard controlsMatchCapture, !isRunningAction, let renderer else { return }
        batch3Busy = true
        autoSleep = false
        let restore = M0RecordingRestore(workMode: workMode, debug: debugViewMode, diagnostics: diagnosticAuditsEnabled)
        workMode = .recDualOut; debugViewMode = .normal; diagnosticAuditsEnabled = false
        syncOpticalControls()
        let before = await renderer.displaySnapshot()
        await renderer.beginWindow()
        try? await Task.sleep(for: .seconds(10))
        let window = await renderer.endWindow()
        let after = await renderer.displaySnapshot()
        let count = after.presentedFrames - before.presentedFrames
        displayRuns.append(M0DisplayRun(timestamp: Date(), actualThermal: thermalStateString(ProcessInfo.processInfo.thermalState),
            override: simulatedThermal, presentedFrames: count,
            presentationIntervalMS: TimingDistribution(Array(after.intervalMS.suffix(max(0, count-1)))),
            display: after, window: window))
        workMode = restore.workMode; debugViewMode = restore.debug; diagnosticAuditsEnabled = restore.diagnostics
        syncOpticalControls()
        batch3Busy = false
        lastActivity = Date()
        batch3Status = "显示节奏采样完成：\(count) 次呈现，原始区间已入报告"
        await exportBatch3()
    }

    func startBatch3Recording() async {
        if sleepStage == "light" { await wakeBatch3() }
        guard controlsMatchCapture, !isRunningAction, let renderer, let selection else { return }
        let effective = simulatedThermal == "system" ? thermalStateString(ProcessInfo.processInfo.thermalState) : simulatedThermal
        guard effective != "critical" else { batch3Status = "critical 状态下不能开始录制"; return }
        batch3Busy = true
        autoSleep = false
        defer { batch3Busy = false }
        recordingRestore = M0RecordingRestore(workMode: workMode, debug: debugViewMode, diagnostics: diagnosticAuditsEnabled)
        do {
            if recordAudio {
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    throw NSError(domain: "M0.Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "麦克风未授权；可关闭音频单独测试视频"])
                }
                try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
                try AVAudioSession.sharedInstance().setActive(true)
            }
            await camera.stop(); await renderer.drain()
            let filename = "m0_batch3_\(probeCodec)_\(selection.tier == .b ? "8bit" : "10bit")_\(UUID().uuidString).mov"
            let url = try M0ReportStore.directory().appendingPathComponent(filename)
            let probe = try M0RecordingProbe(url: url, codec: probeCodec, tenBit: selection.tier != .b,
                                             fps: selection.fps, audioEnabled: recordAudio)
            batch3Recorder = probe
            batch3MovieURL = url
            workMode = .recDualOut; debugViewMode = .normal; diagnosticAuditsEnabled = false
            syncOpticalControls()
            await renderer.setRecording(probe)
            await renderer.beginWindow()
            probe.markRecordRequest()
            _ = try await camera.start(selection: selection, audioEnabled: recordAudio)
            recordingActive = true
            streamPowerState = .recordingDualOut
            await camera.setPowerState(.recordingDualOut)
            if batch3InBackground {
                batch3Busy = false
                await stopBatch3Recording(reason: "background_during_start")
                return
            }
            batch3Status = "真实录制中：\(probeCodec) · \(selection.tier.rawValue) · 请录 5–10 秒再停止"
        } catch {
            await camera.stop(); await renderer.drain(); await renderer.setRecording(nil)
            if let probe = batch3Recorder {
                let audit: [String: String] = await withCheckedContinuation { c in probe.finish { c.resume(returning: $0) } }
                recordingEvidence.append(M0RecordingEvidence(timestamp: Date(), selection: selection,
                    stopReason: "start_failed", audit: audit.merging(["error": error.localizedDescription]) { _,new in new },
                    movieInspection: [:], renderWindow: await renderer.endWindow()))
            } else {
                recordingEvidence.append(M0RecordingEvidence(timestamp: Date(), selection: selection,
                    stopReason: "prepare_failed", audit: ["codecRequested":probeCodec,"error":error.localizedDescription],
                    movieInspection: [:], renderWindow: nil))
            }
            batch3Recorder = nil; batch3MovieURL = nil
            restoreBatch3Controls()
            await resumeCaptureAfterRecording(selection)
            batch3Status = "录制探针失败：\(error.localizedDescription)；不会静默降级"
        }
    }

    func stopBatch3Recording(reason: String = "user") async {
        guard recordingActive, !batch3Busy, let renderer, let probe = batch3Recorder, let selection else { return }
        batch3Busy = true
        recordingActive = false
        batch3Status = "停止提交，排空 GPU/编码器并完成 MOV…"
        await camera.stop(); await renderer.drain(); await renderer.setRecording(nil)
        let measuredWindow = await renderer.endWindow()
        // Step4 consumes separate performance/audit windows before stopping.
        // Do not present a synthetic empty window as a measurement of the MOV.
        let window: WindowTelemetry? = measuredWindow.windowId == 0 ? nil : measuredWindow
        let audit: [String: String] = await withCheckedContinuation { c in probe.finish { c.resume(returning: $0) } }
        let inspection = if let url = batch3MovieURL { await M0MovieInspector.inspect(url) } else { ["result":"NO_FILE"] }
        recordingEvidence.append(M0RecordingEvidence(timestamp: Date(), selection: selection,
            stopReason: reason, audit: audit, movieInspection: inspection, renderWindow: window))
        batch3Recorder = nil; batch3MovieURL = nil
        restoreBatch3Controls()
        await resumeCaptureAfterRecording(selection)
        batch3Busy = false
        lastActivity = Date()
        batch3Status = "MOV 已结束：\(audit["result"] ?? "unknown") · 首帧解码 \(inspection["firstFrameDecoded"] ?? "未知")"
        await exportBatch3()
    }

    private func resumeCaptureAfterRecording(_ selection: CaptureSelection) async {
        guard !batch3InBackground else { ready = false; return }
        do {
            _ = try await camera.start(selection: selection)
            if batch3InBackground { await camera.stop(); ready = false }
            else { ready = true; streamPowerState = .activeIdle }
        } catch {
            ready = false
            sleepStage = "deep"
            batch3Status = "采集恢复失败：\(error.localizedDescription)"
        }
    }

    private func restoreBatch3Controls() {
        if let restore = recordingRestore {
            workMode = restore.workMode; debugViewMode = restore.debug; diagnosticAuditsEnabled = restore.diagnostics
            syncOpticalControls()
        }
        recordingRestore = nil
    }

    func batch3Background() async {
        hardwareControls.setEnabled(false)
        camera.setCameraControlsEnabled(false)
        idleTimer.update(activePreview: false, recording: false, background: true, deepSleep: true)
        if m4QuickRunning { m4QuickWasBackgrounded = true; m4QuickCancel = true }
        m3Recorder?.requestStop(reason: "background")
        m3Step2Session?.block()
        m3Step3Session?.block()
        batch3InBackground = true
        wakeLoopCancelled = true
        autoSleep = false
        motion.stop()
        wakeMaskOpacity = 1
        let task = UIApplication.shared.beginBackgroundTask(withName: "M0 Finish MOV")
        if recordingActive { await stopBatch3Recording(reason: "background") }
        // Startup/wake operations check the flag before exposing a live session.
        await camera.suspendForDeepSleep(); await renderer?.setSleeping(true); await renderer?.drain()
        ready = false; sleepStage = "deep"
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
    }

    func exportBatch3() async {
        guard !recordingActive, let renderer else { return }
        let report = M0Batch3Report(gitCommit: gitCommit,
            buildConfig: BuildConfigurationAudit(cxxOptimizationLevel: cxxOptimizationLevel, ltoMode: ltoMode),
            deviceModel: hardwareModel(), iOSVersion: UIDevice.current.systemVersion,
            sleepStage: sleepStage, autoSleep: autoSleep, wakeEvidence: wakeEvidence, sleepEvidence: sleepEvidence,
            thermalPolicies: policyEvidence, display: await renderer.displaySnapshot(),
            recordings: recordingEvidence, displayRuns: displayRuns, proResCapability: capability?.proResHardware ?? [],
            currentRender: await renderer.snapshot())
        do {
            _ = try M0ReportStore.write(report, name: "m0_batch3_report.json")
            let deep = wakeEvidence.filter { $0.kind == "deep" }
            let success = deep.filter { $0.error == nil && $0.gpuErrorDelta == 0 && $0.validPresentedFrames >= 2 &&
                $0.captureAudit["automaticControlsRestored"] == "true" &&
                $0.captureAudit["configurationUnchangedAcrossWake"] == "true" }.count
            let step2 = M2Step2Report(gitCommit: gitCommit, deviceModel: hardwareModel(),
                iOSVersion: UIDevice.current.systemVersion, powerState: streamPowerState, motionAvailable: motion.available,
                captureAudit: await camera.powerAudit(), sleepEvidence: sleepEvidence, wakeEvidence: wakeEvidence,
                successfulDeepWakes: success, failedDeepWakes: deep.count - success,
                fiftyDeepCyclesPassed: success >= 50 && success == deep.count, render: await renderer.snapshot())
            _ = try M0ReportStore.write(step2, name: "m2_step2_report.json")
        }
        catch { batch3Status = "报告导出失败：\(error.localizedDescription)" }
    }
}
