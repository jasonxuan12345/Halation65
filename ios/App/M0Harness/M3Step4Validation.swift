import AVFoundation
import Photos
import UIKit
import Darwin

struct M3Step4Report: Encodable {
    let schemaVersion = 1
    let gitCommit: String
    let device = hardwareModel()
    let test: String
    var phase = "starting"
    var state = "RUNNING"
    var error: String?
    var withAudio = false
    var activeFile: String?
    var clips: [VideoRecorderCoordinator.Result] = []
    var pendingFiles: [String] = []
    var importEvents: [PendingRecordingRecovery.Event] = []
    var automatedChecksPassed = false
    let scope = "Step4 real camera 4K30 HEVC8, 10s fragmented MOV, split lifecycle/writer, GPU admission fence, 30x0.3s + NO_IDR, idempotent stops, 1Hz actual storage and 2Hz audio watchdog. Diagnostic export uses APFS clone, not hard links. Photos import is independent of idle. Simulated crash is SIGABRT; native CI separately uses SIGKILL. <400ms and interruption outcomes require measured device results."
}

extension M0Batch1Model {
    func prepareM3PhotoLibrary() async {
        let result = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        status = "Step4 相册权限：\(result.rawValue)；未授权的录像仍保存在本机。"
    }
    func scanM3Pending() async {
        guard !m3Step4Running, let recovery = m3RecordingRecovery else { return }
        let events = await recovery.scan()
        var exported = 0
        do {
            let destination = try M0ReportStore.directory()
            for url in recovery.registry.pendingFiles() {
                let output = destination.appendingPathComponent(url.lastPathComponent)
                if !FileManager.default.fileExists(atPath: output.path) {
                    try PendingRecordingRecovery.cloneForExport(url, to: output)
                }
                exported += 1
            }
            struct RecoveryReport: Encodable { let events: [PendingRecordingRecovery.Event]; let pendingFiles: [String] }
            _ = try M0ReportStore.write(RecoveryReport(events: events,
                pendingFiles: recovery.registry.pendingFiles().map(\.lastPathComponent)), name: "m3_step4_recovery_report.json")
            if exported > 0 { status = "Step4 已导出\(exported)段待恢复录像，未成功入相册的原片仍保留。" }
        } catch { status = "Step4 恢复/导出错误：\(error.localizedDescription)；原片保留。" }
    }
    func crashM3Step4ForValidation() {
        guard m3Step4Running, m3Step4CrashReady else { return }
        // Explicit user-facing fault button. No stop/finalize or ARC cleanup.
        Darwin.abort()
    }
    func runM3Step4(test: String) async {
        guard ready, !isRunningAction, !m3Step4Running, let renderer, let recorder = m3Recorder else { return }
        let oldLens = lensID, oldTier = tier, oldFPS = fps, oldMock = forceTierBMock, oldSurface = displaySurfaceMode
        let oldMode = workMode, oldDebug = debugViewMode, oldAudits = diagnosticAuditsEnabled, oldOptics = opticalParams
        let oldSleep = autoSleep, oldIdle = IdleTimerCoordinator.validationIdleDisabled
        var report = M3Step4Report(gitCommit: gitCommit, test: test)
        m3Step4Running = true; m3Step4StopRequested = false; m3Step4CrashReady = false; busy = true
        autoSleep = false; motion.stop(); IdleTimerCoordinator.validationIdleDisabled = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        let reportName = test == "recovery" ? "m3_step4_crash_progress.json" : "m3_step4_\(test)_report.json"
        func save(_ phase: String) throws {
            report.phase = phase; report.activeFile = recorder.activeFileName
            _ = try M0ReportStore.write(report, name: reportName)
        }
        do {
            if let wide = capability?.lenses.first(where: { $0.position == "back" && $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue }) { lensID = wide.id }
            tier = .b; forceTierBMock = true; fps = 30; displaySurfaceMode = .sdr
            workMode = .idle1080p; debugViewMode = .normal; diagnosticAuditsEnabled = false
            busy = false; await applyControls(); busy = true
            guard ready, selection?.tier == .b else { throw MediaEncoderError.invalidProfile }
            let audio = await camera.audioAudit()
            report.withAudio = audio["audioMode"] == "pureCinema"
            if test == "stall", !report.withAudio { throw NSError(domain: "M3.Step4.MicrophoneRequired", code: 1) }
            let folder = try M0ReportStore.directory()
            let rounds = test == "rapid" ? 31 : 1
            for round in 0..<rounds {
                if batch3InBackground || m3Step4StopRequested { break }
                try save("preparing \(round+1)/\(rounds)")
                status = "Step4 \(test) · \(round+1)/\(rounds) 准备编码器…"
                let noIDR = test == "rapid" && round == 30
                let orientation: RecordingOrientation
                switch UIDevice.current.orientation {
                case .portraitUpsideDown: orientation = .portraitUpsideDown
                case .landscapeLeft: orientation = .landscapeLeft
                case .landscapeRight: orientation = .landscapeRight
                default: orientation = .portrait
                }
                let id = try await recorder.start(profile: .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: 30),
                    orientation: orientation, withAudio: report.withAudio, exportDirectory: folder, omitVideoForValidation: noIDR)
                workMode = .recDualOut
                try save(noIDR ? "waitingFirstIDR fast stop" : "recording \(round+1)/\(rounds)")
                let ticks = test == "rapid" ? 3 : (test == "recovery" ? 6000 : 250)
                for tick in 0..<ticks {
                    if m3Step4StopRequested || batch3InBackground || recorder.state == .idle || recorder.state == .finalizing { break }
                    if test == "stall", tick == 60 { camera.audioPipeline?.setSimulateStall(true) }
                    if test == "storage", tick == 60 { recorder.simulateLowStorage() }
                    if test == "recovery", tick == 250 {
                        m3Step4CrashReady = true; try save("CRASH_READY_after25s")
                    }
                    if tick % 10 == 0 {
                        status = test == "recovery" && tick >= 250 ? "已录满25秒：可点红色按钮模拟不收尾崩溃，重开后扫描恢复。" :
                            "Step4 \(test) · \(tick/10)秒 · \(report.withAudio ? "内置单麦" : "自动静音")"
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                let value: VideoRecorderCoordinator.Result?
                if test == "rapid" {
                    let stopped = await withTaskGroup(of: VideoRecorderCoordinator.Result?.self, returning: [VideoRecorderCoordinator.Result].self) { group in
                        for _ in 0..<8 { group.addTask { await recorder.stop(reason: "rapidRepeatedStop") } }
                        var results: [VideoRecorderCoordinator.Result] = []
                        for await result in group { if let result { results.append(result) } }
                        return results
                    }
                    guard stopped.count == 8, stopped.allSatisfy({ $0.id == id }) else {
                        throw NSError(domain: "M3.Step4.RepeatedStopMismatch", code: 8)
                    }
                    value = stopped.first
                } else { value = await recorder.stop(reason: m3Step4StopRequested ? "user" : "duration") }
                guard let value, value.id == id else { throw NSError(domain: "M3.Step4.MissingResult", code: 1) }
                report.clips.append(value); try save("finalized \(round+1)/\(rounds)")
                if test != "rapid" || batch3InBackground { break }
            }
            let expected = test == "rapid" ? 31 : 1
            report.automatedChecksPassed = report.clips.count == expected && report.clips.enumerated().allSatisfy { index, r in
                let empty = test == "rapid" && index == 30
                return r.gpuDrainedWithin100MS && r.stopToIdleMS < 400 && r.steps.count == 7 &&
                    (empty ? (!r.hasVideo && r.clip.writerResult == "NO_IDR" && r.clip.pendingWriter == 0 && r.clip.errors.isEmpty) : r.hasVideo && r.clip.passed && r.clip.gopDiscarded == 0)
            }
            if test == "stall" { report.automatedChecksPassed = report.automatedChecksPassed && report.clips.first?.reason == "audioHeartbeat1.5s" }
            if test == "storage" { report.automatedChecksPassed = report.automatedChecksPassed && report.clips.first?.reason == "insufficientStorage" }
            report.state = "COMPLETED"
            if test == "recovery" {
                report.state = "STOPPED_WITHOUT_CRASH"
                report.automatedChecksPassed = false
                report.error = "本次正常停止，未执行崩溃；不能作为崩溃恢复通过证据。"
            }
        } catch { report.state = "FAILED"; report.error = String(describing: error) }
        if recorder.state != .idle, let leftover = await recorder.stop(reason: "cleanup") { report.clips.append(leftover) }
        await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
        lensID = oldLens; tier = oldTier; fps = oldFPS; forceTierBMock = oldMock; displaySurfaceMode = oldSurface
        workMode = oldMode; debugViewMode = oldDebug; diagnosticAuditsEnabled = oldAudits
        opticalParams = oldOptics; syncOpticalControls()
        busy = false
        if !batch3InBackground && UIApplication.shared.applicationState == .active {
            sleepStage = "awake"; await applyControls(); opticalParams = oldOptics; syncOpticalControls()
        } else {
            // willResignActive may finish before didEnterBackground arrives.
            // Do not restart preview Metal in that inactive interval.
            await camera.suspendForDeepSleep()
            ready = false; sleepStage = "deep"; wakeMaskOpacity = 1
        }
        autoSleep = oldSleep; IdleTimerCoordinator.validationIdleDisabled = oldIdle
        m3Step4Running = false; m3Step4CrashReady = false
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        if let recovery = m3RecordingRecovery {
            report.pendingFiles = recovery.registry.pendingFiles().map(\.lastPathComponent)
            report.importEvents = recovery.audit()
        }
        do {
            try save("finished")
            status = "Step4 \(test) \(report.state)，自动检查\(report.automatedChecksPassed ? "通过" : "未通过")；导出\(reportName)与recording_*.mov。\(report.error ?? "")"
        } catch { status = "Step4 报告保存失败：\(error.localizedDescription)" }
        lastActivity = Date(); lastActivityUptime = ProcessInfo.processInfo.systemUptime
    }
}
