import AVFoundation
import UIKit

struct M3Step5Report: Encodable {
    struct Sample: Encodable {
        let elapsedSeconds: Double
        let footprintBytes: UInt64
        let availableBytes: Int64?
        let thermal: String
        let timing: MediaTimingAudit?
    }
    struct Injection: Encodable {
        let startSeconds: Double
        var endSeconds: Double?
    }
    struct Warmup: Encodable {
        let bitDepth: Int
        var ready = false
        var observations: [CaptureWarmupObservation] = []
    }
    let schemaVersion = 1
    let runID = UUID()
    let timestamp = Date()
    let gitCommit: String
    let device = hardwareModel()
    let iOSVersion = UIDevice.current.systemVersion
    let test: String
    let captureFPS = 60
    let startupReadinessVersion = 1
    var state = "RUNNING"
    var phase = "preparing"
    var error: String?
    var withAudio = false
    var sdrLayer709 = false
    var orientation: RecordingOrientation?
    var captureTier: String?
    var crossDepthPacking: [M3Step2GPUValidation.Case] = []
    var warmups: [Warmup] = []
    var before: [String: String] = [:]
    var after: [String: String] = [:]
    var activeFile: String?
    var initialAvailableBytes: Int64?
    var importEvents: [PendingRecordingRecovery.Event] = []
    var samples: [Sample] = []
    var injections: [Injection] = []
    var clips: [VideoRecorderCoordinator.Result] = []
    var automatedChecksPassed = false
    let relativePhaseDrift = "NOT_MEASURED: independent light/beep source at 00:05 and 19:55 required"
    let absoluteInitialPhase = "NOT_MEASURED: external source/replay review required"
    let instrumentsZeroCopyAndLeaks = "NOT_MEASURED"
    let scope = "Production Step4 coordinator, native 4K60, same capture tier for 10/8-bit comparison, locked physical tkhd. Long run requires >=1200s media PTS, injects pre-encode VFR only; no post-encode test drops. Bounded timing summaries and 10s progress checkpoints. Speed property is changed on the LIVE encoder then restored. PTS/sample consistency does not certify acoustic/optical drift or leak freedom. Prior Step4 user acceptance is preserved separately."
}

extension M0Batch1Model {
    private func m3PhysicalOrientation() -> RecordingOrientation? {
        switch UIDevice.current.orientation {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        default: nil
        }
    }

    func runM3Step5(test: String) async {
        guard ["orientation", "long", "m4", "storage", "move"].contains(test), ready, !isRunningAction,
              !m3Step5Running, let renderer, let recorder = m3Recorder else { return }
        let oldLens = lensID, oldTier = tier, oldFPS = fps, oldMock = forceTierBMock, oldSurface = displaySurfaceMode
        let oldMode = workMode, oldDebug = debugViewMode, oldAudits = diagnosticAuditsEnabled, oldOptics = opticalParams
        let oldSleep = autoSleep, oldIdle = IdleTimerCoordinator.validationIdleDisabled
        var report = M3Step5Report(gitCommit: gitCommit, test: test)
        let reportName = "m3_step5_\(test)_\(report.runID.uuidString)_report.json"
        m3Step5Running = true; m3Step5StopRequested = false; busy = true
        autoSleep = false; motion.stop(); IdleTimerCoordinator.validationIdleDisabled = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        func save(_ phase: String) throws {
            report.phase = phase; report.activeFile = recorder.activeFileName
            _ = try M0ReportStore.write(report, name: reportName)
        }
        do {
            try save("preparing")
            // Allow the physical orientation sensor to publish a fresh value.
            try await Task.sleep(for: .milliseconds(300))
            guard let physical = m3PhysicalOrientation() else {
                throw NSError(domain: "M3.Step5", code: 1, userInfo: [NSLocalizedDescriptionKey: "请竖直或横向持机后重试；平放无法核验物理方向。"])
            }
            report.orientation = physical
            if let wide = capability?.lenses.first(where: { $0.position == "back" && $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue }) { lensID = wide.id }
            fps = 60; forceTierBMock = false; displaySurfaceMode = .sdr
            guard let lens = selectedLens, let route = DeviceTierPolicy.select(lens: lens, fps: 60), route.tier != .b else {
                throw MediaEncoderError.invalidProfile
            }
            tier = route.tier; report.captureTier = tier.rawValue
            workMode = .idle1080p; debugViewMode = .normal; diagnosticAuditsEnabled = false
            if test == "orientation" {
                await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
                let device = renderer.device
                report.crossDepthPacking = try await withCheckedThrowingContinuation { c in
                    DispatchQueue.global(qos: .userInitiated).async {
                        do { c.resume(returning: try M3Step2GPUValidation.run(device: device, crossDepth: true)) }
                        catch { c.resume(throwing: error) }
                    }
                }
                guard report.crossDepthPacking.count == 4, report.crossDepthPacking.allSatisfy(\.passed) else { throw MediaEncoderError.invalidFrame }
            }
            busy = false; await applyControls(); busy = true
            guard ready, selection == candidate, selection?.fps == 60 else { throw MediaEncoderError.invalidProfile }
            report.before = await camera.audioAudit()
            report.withAudio = report.before["audioMode"] == "pureCinema"
            if test == "long", !report.withAudio {
                throw NSError(domain: "M3.Step5", code: 2, userInfo: [NSLocalizedDescriptionKey: "20分钟同步测试需要先授权麦克风。"])
            }
            report.sdrLayer709 = await renderer.isSDRLayer709()
            let folder = try M0ReportStore.directory()
            report.initialAvailableBytes = LocalStorageWatchdog.actualAvailableBytes(at: folder)
            // 90Mbps*1.35 peak budget + 2GB watchdog reserve; diagnostic export is
            // APFS clone. No disk fill/delete operation is part of this test.
            if test == "long", (LocalStorageWatchdog.actualAvailableBytes(at: folder) ?? 0) < 21_000_000_000 {
                throw NSError(domain: "M3.Step5", code: 3, userInfo: [NSLocalizedDescriptionKey: "长录前需至少21GB即时可用空间。"])
            }
            if test == "storage", !(2_000_000_000...2_600_000_000).contains(report.initialAvailableBytes ?? 0) {
                throw NSError(domain: "M3.Step5", code: 9, userInfo: [NSLocalizedDescriptionKey: "真实低空间测试需先将即时可用空间准备到2.0–2.6GB；App不会自动填盘。"])
            }
            if test == "move", !(3_500_000_000...4_000_000_000).contains(report.initialAvailableBytes ?? 0) {
                throw NSError(domain: "M3.Step5", code: 10, userInfo: [NSLocalizedDescriptionKey: "1.2GB移动入库测试需3.5–4.0GB即时空间，为录像及2GB看门狗保留余量。"])
            }
            for bits in test == "orientation" ? [10, 8] : [10] {
                guard !m3Step5StopRequested, !batch3InBackground, !Task.isCancelled else { throw CancellationError() }
                if test == "orientation", m3PhysicalOrientation() != physical {
                    throw NSError(domain: "M3.Step5.OrientationChanged", code: 4)
                }
                let profile: VideoEncodingProfile = bits == 10 ? .hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: 60) :
                    .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: 60)
                // applyControls restarts capture when changing to AppleLog/60.
                // startRunning returning does not mean its first source frames
                // have settled. Warm the real preview before arming recording.
                workMode = .idle1080p; syncOpticalControls(); await renderer.setSleeping(false)
                var gate = CaptureWarmupGate()
                report.warmups.append(.init(bitDepth: bits))
                let warmupIndex = report.warmups.count - 1
                try save("preparing preview \(bits)bit")
                for _ in 0..<80 {
                    guard !m3Step5StopRequested, !batch3InBackground, !Task.isCancelled,
                          UIApplication.shared.applicationState == .active else { throw CancellationError() }
                    let rendered = await renderer.completedPreviewFrames()
                    let observation = await camera.warmupObservation(previewFrames: rendered)
                    report.warmups[warmupIndex].observations.append(observation)
                    if gate.observe(observation) { report.warmups[warmupIndex].ready = true; break }
                    status = "Step5：正在准备录像，请保持取景稳定…"
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard report.warmups[warmupIndex].ready else {
                    throw NSError(domain: "M3.Step5.PreviewNotReady", code: 12,
                        userInfo: [NSLocalizedDescriptionKey: "预览帧或曝光/白平衡尚未稳定，请保持取景后重试。"])
                }
                let id = try await recorder.start(profile: profile, orientation: physical,
                    withAudio: report.withAudio, exportDirectory: folder)
                workMode = .recDualOut
                try save("recording \(bits)bit \(physical.rawValue)")
                let start = ProcessInfo.processInfo.systemUptime
                let target = test == "long" ? 1200.0 : (["storage", "move"].contains(test) ? 600.0 : (test == "m4" ? 25.0 : 6.0))
                var nextCheckpoint = 0.0, nextInjection = 30.0
                var pressureUntil: Double?, speedEnabled = false, speedRestored = false
                while true {
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    if m3Step5StopRequested || batch3InBackground || Task.isCancelled || recorder.state == .idle || recorder.state == .finalizing { break }
                    if test == "orientation", m3PhysicalOrientation() != physical {
                        throw NSError(domain: "M3.Step5.OrientationChanged", code: 4)
                    }
                    if test == "long", elapsed >= nextInjection, nextInjection < 1180, pressureUntil == nil {
                        recorder.simulateWriterPending(8); pressureUntil = elapsed + 0.25
                        report.injections.append(.init(startSeconds: elapsed)); nextInjection += 30
                    }
                    if let until = pressureUntil, elapsed >= until {
                        recorder.simulateWriterPending(-1); pressureUntil = nil
                        report.injections[report.injections.count - 1].endSeconds = elapsed
                    }
                    if test == "m4", elapsed >= 5, !speedEnabled {
                        guard recorder.state == .recording, await recorder.probeEncodingSpeed(true) != nil else {
                            throw NSError(domain: "M3.Step5.NoLiveEncoder", code: 5)
                        }
                        speedEnabled = true
                    }
                    if test == "m4", elapsed >= 15, !speedRestored {
                        guard await recorder.probeEncodingSpeed(false) != nil else { throw NSError(domain: "M3.Step5.NoLiveEncoder", code: 6) }
                        speedRestored = true
                    }
                    if elapsed >= nextCheckpoint {
                        let timing = await recorder.timingSnapshot()
                        // At most 124 entries for long, 4 for the short modes.
                        if report.samples.count < 124 {
                            report.samples.append(.init(elapsedSeconds: elapsed, footprintBytes: LutEngineBridge.physicalFootprintBytes(),
                                availableBytes: LocalStorageWatchdog.actualAvailableBytes(at: folder),
                                thermal: thermalStateString(ProcessInfo.processInfo.thermalState), timing: timing))
                        }
                        status = "Step5 \(test) · \(bits)bit · \(physical.rawValue) · \(Int(elapsed))/\(Int(target))秒"
                        try save("recording \(bits)bit \(Int(elapsed))s")
                        nextCheckpoint = elapsed + 10
                    }
                    if elapsed >= target, test != "long" { break }
                    if test == "move", (recorder.activeFileBytes ?? 0) >= 1_200_000_000 { break }
                    if test == "long", elapsed >= target, let t = await recorder.timingSnapshot(), t.videoSpanSeconds >= 1200 { break }
                    if elapsed > target + 20 { throw NSError(domain: "M3.Step5.MediaDurationTimeout", code: 7) }
                    try await Task.sleep(for: .milliseconds(100))
                }
                recorder.simulateWriterPending(-1)
                let result = await recorder.stop(reason: m3Step5StopRequested || Task.isCancelled ? "user" : "duration")
                guard let result, result.id == id else { throw NSError(domain: "M3.Step5.MissingResult", code: 8) }
                report.clips.append(result); try save("finalized \(bits)bit")
                if result.reason != (test == "storage" ? "insufficientStorage" : "duration") {
                    let interrupted = ["user", "background", "didEnterBackground", "interruptionBegan"].contains(result.reason) ||
                        result.reason.contains("ResignActive") || result.reason.contains("WasInterrupted")
                    if interrupted { throw CancellationError() }
                    throw NSError(domain: "M3.Step5.RecordingFailed", code: 11,
                        userInfo: [NSLocalizedDescriptionKey: "\(result.reason): \(result.clip.errors.joined(separator: ", "))"])
                }
            }
            report.after = await camera.audioAudit()
            report.automatedChecksPassed = report.sdrLayer709 && report.clips.count == (test == "orientation" ? 2 : 1) && report.clips.allSatisfy { r in
                guard let t = r.clip.timing else { return false }
                return r.clip.passed && r.clip.gopDiscarded == 0 && r.gpuDrainedWithin100MS && r.stopToIdleMS < 400 &&
                    t.videoNonMonotonic == 0 && t.invalidTiming == 0 && (!report.withAudio ||
                        t.audioFrames > 0 && t.audioDiscontinuities == 0 && abs(t.audioSampleClockErrorSeconds ?? 1) < 0.002 &&
                        (r.clip.audio?.firstAudioOffsetSeconds ?? -1) >= 0 &&
                        (test != "long" || (r.clip.audio?.firstAudioOffsetSeconds ?? 1) < 0.001))
            }
            if test == "long", let clip = report.clips.first?.clip {
                report.automatedChecksPassed = report.automatedChecksPassed && (clip.timing?.videoSpanSeconds ?? 0) >= 1200 &&
                    clip.preEncodeDroppedFrames > 0 && report.injections.count == 39 && report.injections.allSatisfy { $0.endSeconds != nil }
            }
            if test == "m4" {
                let probes = report.clips.first?.clip.speedProbes ?? []
                report.automatedChecksPassed = report.automatedChecksPassed && probes.count == 2 && probes.allSatisfy(\.passed) &&
                    probes[0].enabled && !probes[1].enabled && probes[0].generation == probes[1].generation &&
                    (probes[0].encodedFrames ?? 0) > 0 && (probes[1].encodedFrames ?? 0) > (probes[0].encodedFrames ?? 0) &&
                    (report.clips.first?.clip.encoded ?? 0) > (probes[1].encodedFrames ?? 0)
            }
            if test == "move" {
                report.automatedChecksPassed = report.automatedChecksPassed && (report.clips.first?.fileBytes ?? 0) >= 1_200_000_000
            }
            report.state = "COMPLETED"
        } catch { report.state = error is CancellationError ? "INTERRUPTED" : "FAILED"; report.error = String(describing: error) }
        recorder.simulateWriterPending(-1)
        if recorder.state != .idle, let leftover = await recorder.stop(reason: "cleanup") { report.clips.append(leftover) }
        await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
        lensID = oldLens; tier = oldTier; fps = oldFPS; forceTierBMock = oldMock; displaySurfaceMode = oldSurface
        workMode = oldMode; debugViewMode = oldDebug; diagnosticAuditsEnabled = oldAudits
        opticalParams = oldOptics; syncOpticalControls(); busy = false
        if !batch3InBackground && UIApplication.shared.applicationState == .active {
            sleepStage = "awake"; await applyControls(); opticalParams = oldOptics; syncOpticalControls()
        } else { await camera.suspendForDeepSleep(); ready = false; sleepStage = "deep"; wakeMaskOpacity = 1 }
        autoSleep = oldSleep; IdleTimerCoordinator.validationIdleDisabled = oldIdle
        m3Step5Running = false; UIDevice.current.endGeneratingDeviceOrientationNotifications()
        // Photos remains asynchronous and does not delay recorder idle. A missing
        // callback is PENDING, never evidence of a successful move.
        report.importEvents = recorder.recovery.audit()
        do {
            try save("finished")
            status = "Step5 \(test) \(report.state)，自动检查\(report.automatedChecksPassed ? "通过" : "未通过")；导出\(reportName)与录像。同步相位/跨播放器观感待独立复核。\(report.error ?? "")"
        } catch { status = "Step5 报告保存失败：\(error.localizedDescription)" }
        lastActivity = Date(); lastActivityUptime = ProcessInfo.processInfo.systemUptime
    }
}
