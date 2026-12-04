import AVFoundation
import UIKit

// Native implementation serializes encoder/writer mutations and retains immutable pool configuration.
extension M0RecordingProbe: @unchecked Sendable {}

struct M0DisplayAudit: Codable {
    var presentedFrames = 0
    var suppressedFrames = 0
    var drawableUnavailable = 0
    var requestedIntervalSeconds = 0.0
    var displayClamp: Float = 2
    var intervalMS: [Double] = []
    // The current surface is SDR. A clamp-policy ramp is not HDR/EDR certification.
    var extendedDynamicRangeEnabled = false
}

struct M0SleepEvidence: Codable {
    let timestamp: Date
    let kind: String
    let trigger: String
    let idleSeconds: Double
    let captureStopped: Bool
}

struct M0WakeEvidence: Codable {
    let timestamp: Date
    let kind: String
    let wakeMS: Double
    let firstGPUFrameSeen: Bool
    let firstPresentedFrameSeen: Bool
    let gpuErrorDelta: Int
    let error: String?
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
    let sleepPolicy = "8s light: keep camera running, suspend GPU. 45s deep: stop capture and drain GPU. 100-cycle test alternates accelerated light/deep transitions; it does not replace real idle-threshold checks."
    let limits = "SDR layer; thermal overrides are simulations. No power measurements, final HLG calibration, long-duration A/V sync or production interruption recovery certification. Inspect exported MOV colr/tkhd using verify_batch3_movie.py and external players."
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
    func touchBatch3() { lastActivity = Date() }

    func batch3Tick() async {
        guard !batch3InBackground else { return }
        let actual = thermalStateString(ProcessInfo.processInfo.thermalState)
        let effective = simulatedThermal == "system" ? actual : simulatedThermal
        let limited = ["fair", "serious", "critical"].contains(effective)
        let serious = ["serious", "critical"].contains(effective)
        renderer?.setDisplayPolicy(interval: limited ? 0.032 : 0, clampToSDR: limited)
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
        guard autoSleep, !busy, !sweeping, !benchmarking, !batch3Busy, !recordingActive else { return }
        let idle = Date().timeIntervalSince(lastActivity)
        if idle >= 45, sleepStage != "deep" { await sleepBatch3(deep: true, trigger: "automatic") }
        else if idle >= 8, sleepStage == "awake" { await sleepBatch3(deep: false, trigger: "automatic") }
    }

    func sleepBatch3(deep: Bool, trigger: String = "manual") async {
        guard !batch3Busy, !recordingActive, !busy, !sweeping, !benchmarking else { return }
        batch3Busy = true
        await enterProbeSleep(deep: deep, trigger: trigger)
        batch3Busy = false
    }

    private func enterProbeSleep(deep: Bool, trigger: String = "manual") async {
        guard let renderer else { return }
        ready = false
        await renderer.setSleeping(true)
        if deep { await camera.stop() }
        await renderer.drain()
        sleepStage = deep ? "deep" : "light"
        sleepEvidence.append(M0SleepEvidence(timestamp: Date(), kind: sleepStage, trigger: trigger,
            idleSeconds: Date().timeIntervalSince(lastActivity), captureStopped: deep))
        batch3Status = deep ? "深睡眠：相机已停止，GPU 已排空" : "轻睡眠：保留采集，GPU 已暂停"
    }

    func wakeBatch3() async {
        guard !batch3Busy, !recordingActive else { return }
        batch3Busy = true
        await performProbeWake()
        batch3Busy = false
    }

    private func performProbeWake() async {
        guard let renderer, let selection, !batch3InBackground else { return }
        let kind = sleepStage
        let baseline = await renderer.snapshot()
        let displayBefore = await renderer.displaySnapshot()
        let start = Date()
        var failure: String?
        do {
            await renderer.setSleeping(false)
            if kind == "deep" { _ = try await camera.start(selection: selection) }
        } catch { failure = error.localizedDescription }
        var frame = false
        var presented = false
        while failure == nil && Date().timeIntervalSince(start) < 5 && !batch3InBackground {
            frame = await renderer.snapshot().rendered > baseline.rendered
            presented = await renderer.displaySnapshot().presentedFrames > displayBefore.presentedFrames
            if frame && presented { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        if batch3InBackground {
            await camera.stop(); await renderer.setSleeping(true)
            failure = "Background interrupted wake"
        }
        let end = await renderer.snapshot()
        wakeEvidence.append(M0WakeEvidence(timestamp: Date(), kind: kind,
            wakeMS: Date().timeIntervalSince(start)*1000, firstGPUFrameSeen: frame,
            firstPresentedFrameSeen: presented, gpuErrorDelta: end.gpuErrors-baseline.gpuErrors, error: failure))
        ready = frame && presented && failure == nil
        sleepStage = ready ? "awake" : "deep"
        if !ready { await camera.stop(); await renderer.setSleeping(true); await renderer.drain() }
        lastActivity = Date()
        batch3Status = ready ? "唤醒成功（GPU 完成且显示首帧），已记录 \(wakeEvidence.count) 次" : "唤醒失败，保留证据后可重试"
    }

    func runWakeCycles() async {
        guard controlsMatchCapture, !isRunningAction else { return }
        autoSleep = false
        batch3Busy = true
        wakeLoopCancelled = false
        for index in 0..<100 {
            if wakeLoopCancelled || batch3InBackground { break }
            await enterProbeSleep(deep: index % 2 == 1, trigger: "accelerated_cycle")
            try? await Task.sleep(for: .milliseconds(150))
            if wakeLoopCancelled || batch3InBackground { break }
            await performProbeWake()
            if !ready { break }
            batch3Status = "100 次快速唤醒：\(index + 1)/100"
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
        let window = await renderer.endWindow()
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
            else { ready = true }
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
        batch3InBackground = true
        wakeLoopCancelled = true
        autoSleep = false
        let task = UIApplication.shared.beginBackgroundTask(withName: "M0 Finish MOV")
        if recordingActive { await stopBatch3Recording(reason: "background") }
        // Startup/wake operations check the flag before exposing a live session.
        await camera.stop(); await renderer?.setSleeping(true); await renderer?.drain()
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
        do { _ = try M0ReportStore.write(report, name: "m0_batch3_report.json") }
        catch { batch3Status = "报告导出失败：\(error.localizedDescription)" }
    }
}
