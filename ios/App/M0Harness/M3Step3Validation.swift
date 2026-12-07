import AVFoundation
import UIKit

struct M3Step3Report: Encodable {
    let schemaVersion = 1
    let timestamp = Date()
    let gitCommit: String
    let device = hardwareModel()
    let test: String
    var state = "RUNNING"
    var error: String?
    var synthetic: M3Step3AudioValidation.Report?
    var pipelineLifecycleCycles = 0
    var pipelineLiveOwnerDelta: Int64?
    var permission = "unknown"
    var before: [String: String] = [:]
    var after: [String: String] = [:]
    var settings: [String: String] = [:]
    var clip: M3VideoRenderHandoff.Snapshot?
    var inspection: [String: String] = [:]
    var stopReason = "duration"
    var automatedChecksPassed = false
    let scope = "Step3 audio validation: native PCM -> limiter -> owned 32x32KiB pool -> bounded queue -> ceil trim at first actual video IDR -> AAC-LC. 4K30 HEVC8 diagnostic MOV. No injected Step2 writer stall. Production fragments, interruption background budget and crash recovery belong to Step4."
    let pending = ["quiet/loud listening for AGC/clipping", "AirPods input route and continuous audio review", "real permission denial + cold launch", "Instruments Leaks/UAF 50 lifecycle cycles", "Step2 VTPixelTransferSession Instruments gate remains open", "Step4 fragmented production recorder"]
}

extension M0Batch1Model {
    func prepareM3Step3Audio() async {
        guard ready, !isRunningAction else { return }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        await applyControls()
        let audit = await camera.audioAudit()
        status = audit["audioMode"] == "pureCinema" ? "Step3 已准备内置单麦预览；可以录制标准/PAD。" :
            "Step3 静音录制（videoOnly）；不影响视频。原因：\(audit["audioSetupError"] ?? "麦克风未授权")"
    }

    func runM3Step3(test: String) async {
        guard ready, !isRunningAction, !m3Step3Running, let renderer else { return }
        let oldLens = lensID, oldTier = tier, oldFPS = fps, oldMock = forceTierBMock, oldSurface = displaySurfaceMode
        let oldMode = workMode, oldDebug = debugViewMode, oldAudits = diagnosticAuditsEnabled, oldOptics = opticalParams
        let oldSleep = autoSleep, oldIdle = IdleTimerCoordinator.validationIdleDisabled
        var report = M3Step3Report(gitCommit: gitCommit, test: test)
        var reportName = "m3_step3_\(test)_report.json"
        m3Step3Running = true; m3Step3StopRequested = false; busy = true
        autoSleep = false; motion.stop(); IdleTimerCoordinator.validationIdleDisabled = true
        do {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: report.permission = "authorized"
            case .denied: report.permission = "denied"
            case .restricted: report.permission = "restricted"
            case .notDetermined: report.permission = "notDetermined"
            @unknown default: report.permission = "unknown"
            }
            reportName = "m3_step3_\(test)_\(report.permission)_report.json"
            status = "Step3：检查真实 CoreMedia 所有权、ceil 裁剪与50次生命周期…"
            await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
            report.synthetic = try await withCheckedThrowingContinuation { c in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { c.resume(returning: try M3Step3AudioValidation.run()) }
                    catch { c.resume(throwing: error) }
                }
            }
            guard report.synthetic?.passed == true else { throw NSError(domain: "M3.Step3.Synthetic", code: 1) }
            let lifecycle: (Int, Int64) = try await withCheckedThrowingContinuation { c in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let before = H65AudioLimiterLiveCount()
                        for _ in 0..<50 { try autoreleasepool {
                            let pipeline = try PureCinemaAudioPipeline(); pipeline.shutdownForValidation()
                        } }
                        c.resume(returning: (50, Int64(H65AudioLimiterLiveCount()) - Int64(before)))
                    } catch { c.resume(throwing: error) }
                }
            }
            report.pipelineLifecycleCycles = lifecycle.0; report.pipelineLiveOwnerDelta = lifecycle.1
            await camera.setForceVideoOnly(test == "videoOnly")
            if let wide = capability?.lenses.first(where: { $0.position == "back" && $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue }) { lensID = wide.id }
            tier = .b; forceTierBMock = true; fps = 30; displaySurfaceMode = .sdr
            workMode = .idle1080p; debugViewMode = .normal; diagnosticAuditsEnabled = false
            guard candidate != nil else { throw MediaEncoderError.invalidProfile }
            busy = false; await applyControls(); busy = true
            guard ready, selection?.tier == .b else { throw MediaEncoderError.invalidProfile }
            // Preview stays running while VT prewarms. No camera transaction at
            // shutter: only render admission and audio heartbeat are switched.
            try await Task.sleep(for: .seconds(1))
            report.before = await camera.audioAudit()
            let withAudio = report.before["audioMode"] == "pureCinema"
            if test != "videoOnly", report.permission == "authorized", !withAudio {
                throw NSError(domain: "M3.Step3.AudioSetup", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    report.before["audioSetupError"] ?? "已授权但音频管线不可用"])
            }
            if test == "stall", !withAudio { throw NSError(domain: "M3.Step3.RequiresAudioPermission", code: 1) }
            let audioSettings = withAudio ? camera.audioPipeline?.outputSettings() : nil
            report.settings = audioSettings?.mapValues { String(describing: $0) } ?? [:]
            let url = try M0ReportStore.directory().appendingPathComponent("m3_step3_\(test)_\(UUID().uuidString).mov")
            let session: M3VideoRenderHandoff = try await withCheckedThrowingContinuation { c in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        c.resume(returning: try M3VideoRenderHandoff(profile: .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: 30),
                            chroma: .center, url: url, orientation: .portrait, audioSettings: audioSettings))
                    } catch { c.resume(throwing: error) }
                }
            }
            m3Step3Session = session
            await renderer.setSleeping(true); await renderer.drain(); await renderer.setMediaRecording(session)
            if withAudio {
                camera.audioPipeline?.beginRecording(pad: test == "pad", onPCM: { [weak session] in session?.receiveAudio($0) },
                    onFailure: { [weak session] _ in session?.block() })
            }
            workMode = .recDualOut; syncOpticalControls()
            await camera.setPowerState(.recordingDualOut); await renderer.setSleeping(false)
            for tick in 0..<300 {
                if batch3InBackground { report.stopReason = "background"; break }
                if m3Step3StopRequested || Task.isCancelled { report.stopReason = "user"; break }
                if let reason = withAudio ? camera.audioPipeline?.stopReason() : nil { report.stopReason = reason; break }
                if test == "stall", tick == 60 { camera.audioPipeline?.setSimulateStall(true) }
                if tick % 10 == 0 {
                    status = "Step3 \(test) · \(withAudio ? "内置麦" : "静音录制") \(tick/10)/30秒；可戴摘 AirPods，保持镜头有运动。"
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            session.block(); await camera.stop(); camera.audioPipeline?.endRecording()
            report.after = await camera.audioAudit()
            await renderer.setSleeping(true); await renderer.drain(); await renderer.setMediaRecording(nil)
            report.clip = await session.finish(); m3Step3Session = nil
            report.inspection = await M0MovieInspector.inspect(url)
            let audioOK = !withAudio || ((report.clip?.audio?.appendedFrames ?? 0) > 0 &&
                report.after["actualChannels"] == "1" && report.after["mode"] == AVAudioSession.Mode.measurement.rawValue &&
                report.after["inputPorts"] == AVAudioSession.Port.builtInMic.rawValue &&
                !(report.after["selectedDataSource"] ?? "orientationUnavailable").hasPrefix("orientationUnavailable"))
            let watchdogOK = test == "stall" ? report.stopReason == "audioHeartbeat1.5s" : ["duration", "user"].contains(report.stopReason)
            report.automatedChecksPassed = report.synthetic?.passed == true && lifecycle.1 == 0 &&
                report.clip?.passed == true && audioOK && watchdogOK &&
                report.before["configurationCount"] == report.after["configurationCount"] &&
                report.after["automaticallyConfiguresApplicationAudioSession"] == "false" &&
                report.inspection["firstFrameDecoded"] == "true"
            report.state = "COMPLETED"
        } catch { report.state = "FAILED"; report.error = String(describing: error) }
        if let session = m3Step3Session {
            session.block(); await camera.stop(); camera.audioPipeline?.endRecording()
            await renderer.setSleeping(true); await renderer.drain(); await renderer.setMediaRecording(nil)
            report.clip = await session.finish(); m3Step3Session = nil
        }
        await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
        await camera.setForceVideoOnly(false)
        lensID = oldLens; tier = oldTier; fps = oldFPS; forceTierBMock = oldMock; displaySurfaceMode = oldSurface
        workMode = oldMode; debugViewMode = oldDebug; diagnosticAuditsEnabled = oldAudits
        busy = false
        if !batch3InBackground { sleepStage = "awake"; await applyControls(); opticalParams = oldOptics; syncOpticalControls() }
        autoSleep = oldSleep; IdleTimerCoordinator.validationIdleDisabled = oldIdle; m3Step3Running = false
        do {
            _ = try M0ReportStore.write(report, name: reportName)
            status = "Step3 \(test) \(report.state)，自动检查\(report.automatedChecksPassed ? "通过" : "未通过")；导出 \(reportName) 和对应 MOV。听感、AirPods及 Instruments 待复核。\(report.error ?? "")"
        } catch { status = "Step3 报告保存失败：\(error.localizedDescription)" }
        lastActivity = Date(); lastActivityUptime = ProcessInfo.processInfo.systemUptime
    }
}
