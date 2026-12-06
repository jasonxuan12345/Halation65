import AVFoundation
import UIKit

extension M0Batch1Model {
    func setM4NearScale(_ scale: Float) { m4NearScale = scale; camera.setBreathingNearScale(scale) }
    func setM4Focus(_ position: Float?) async {
        do { try await camera.setFocusPositionForValidation(position) }
        catch { m4Status = error.localizedDescription }
    }
    func setM4Mains() { camera.exposureAE.setMainsFrequency(m4MainsHz == 50 ? .hz50 : .hz60, professional50Hz: m4Professional50Hz) }
    func loadM4TestLUTs() async {
        guard ready, !isRunningAction else { return }
        let result = await prepareStep6Recipes()
        if result == 0 { updateM4ColorControls(); m4Status = "已加载合成对照双 LUT；这不是实拍标定或成片风格。" }
        else { m4Status = "加载测试 LUT 失败：\(result)" }
    }
    func startM4Recording() async {
        guard ready, !isRunningAction, effectivePreviewPolicy.recordingAllowed, let selection, let renderer, let recorder = m3Recorder else { return }
        m4Busy = true
        defer { m4Busy = false }
        autoSleep = false; motion.stop()
        workMode = .idle1080p; debugViewMode = .normal; diagnosticAuditsEnabled = false; syncOpticalControls()
        do {
            if recordAudio, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            }
            _ = try await camera.start(selection: selection)
            var gate = CaptureWarmupGate(), prepared = false
            // Keep the complete official recording timeline; wait in preview.
            for _ in 0..<160 {
                guard !batch3InBackground, !Task.isCancelled else { throw CancellationError() }
                let frames = await renderer.completedPreviewFrames()
                if gate.observe(await camera.warmupObservation(previewFrames: frames)) { prepared = true; break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard prepared else { throw NSError(domain: "M4.Warmup", code: 1, userInfo: [NSLocalizedDescriptionKey: "曝光/白平衡尚未稳定；请保持场景静止后重试。"] ) }
            let profile: VideoEncodingProfile = selection.tier == .b
                ? .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: selection.fps)
                : .hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: selection.fps)
            let origin = ProcessInfo.processInfo.systemUptime
            camera.m4Telemetry.event("screenRecordStart")
            let audioAudit = await camera.audioAudit()
            let withAudio = recordAudio && audioAudit["audioMode"] == "pureCinema"
            _ = try await recorder.start(profile: profile, orientation: .portrait, withAudio: withAudio,
                exportDirectory: try M0ReportStore.directory())
            m4WasIdleDisabled = IdleTimerCoordinator.validationIdleDisabled
            IdleTimerCoordinator.validationIdleDisabled = true
            m4Recording = recorder.state != .idle
            if !m4Recording { await finishM4Recording(result: recorder.result); return }
            workMode = .recDualOut; streamPowerState = .recordingDualOut; syncOpticalControls()
            camera.m4Telemetry.update(["screenStartLatencyMs": String((ProcessInfo.processInfo.systemUptime - origin) * 1000)])
            m4Status = "录制中：保持竖屏；改变光照/转向暖灯核对锁参，完成后点停止。"
        } catch { m4Status = "未开始录制：\(error.localizedDescription)" }
    }
    func stopM4Recording() async {
        guard m4Recording, !m4Busy, let recorder = m3Recorder else { return }
        m4Busy = true
        let result = await recorder.stop(reason: "user")
        await finishM4Recording(result: result)
        m4Busy = false
    }
    func pollM4Recording() async {
        let snapshot = camera.opticalSync.snapshot
        m4OpticalStatus = "\(snapshot.autofocusSupported ? "AF" : "定焦") · lens \(String(format: "%.3f", snapshot.lensPosition)) · scale \(String(format: "%.4f", snapshot.focalScale)) · EIS \(snapshot.activeStabilizationMode) · \(snapshot.profileSource)"
        m4NearScale = snapshot.nearScale
        if m4Recording, !m4Busy, m3Recorder?.state == .idle {
            m4Busy = true; await finishM4Recording(result: m3Recorder?.result); m4Busy = false
        }
    }
    private func finishM4Recording(result: VideoRecorderCoordinator.Result?) async {
        m4Recording = false
        IdleTimerCoordinator.validationIdleDisabled = m4WasIdleDisabled
        workMode = .idle1080p; syncOpticalControls()
        streamPowerState = batch3InBackground ? .deepSleepStopped : .activeIdle
        if !batch3InBackground { await renderer?.setSleeping(false) }
        camera.m4Telemetry.event("recordingFinished", flush: true)
        m4Status = "录像结束：\(result?.reason ?? "unknown") · \(result?.hasVideo == true ? "已封包" : "无有效视频")；CSV仍持续记录预览。"
        await exportM4CSV()
    }
    func exportM4CSV() async {
        do {
            let url = try await camera.m4Telemetry.export(to: M0ReportStore.directory())
            m4ExportName = url.lastPathComponent
        } catch { m4Status = "CSV导出失败：\(error.localizedDescription)" }
    }
}
