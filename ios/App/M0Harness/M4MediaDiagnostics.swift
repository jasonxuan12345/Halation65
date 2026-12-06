import AVFoundation
import UIKit

private struct M4MediaCaseSummary: Encodable {
    let configuration: MediaDiagnosticConfiguration
    var state = "RUNNING"
    var error: String?
    var resultFile: String?
    var movie: String?
    var averageFPS: Double?
    var preEncodeDrops: UInt64?
    var checks: [M4QuickCheck] = []
    var checkpoints: [MediaDiagnosticCheckpoint] = []
    var thermalStart = 0
    var thermalEnd = 0
    var capture: [String: String] = [:]
    var audio: [String: String] = [:]
    var renderBefore: RenderTelemetry?
    var renderAfter: RenderTelemetry?
    var displayBefore: M0DisplayAudit?
    var displayAfter: M0DisplayAudit?
}

private struct M4MediaDiagnosticReport: Encodable {
    let runID: UUID
    let gitCommit: String
    let device: String
    let system: String
    let startedAt: Date
    var finishedAt: Date?
    var state = "RUNNING"
    var activeCase: String?
    var cases: [M4MediaCaseSummary] = []
    var error: String?
    var csv: String?
    let plan = MediaDiagnosticConfiguration.plan
    let notes = ["每组仅改变配置表列出的因素，组合组仅用于参考，不单独归因。",
        "所有组使用同一主摄4K60输入；8-bit组仅改变输出位深。",
        "各组从真实nominal热态开始；真实热态变化会标记对照受污染并保留数据。",
        "GPU/VT时间戳是本进程单调时钟；rendererRelease是渲染回调释放标记，不是驱动最终释放的证明。",
        "traceFrames=false组专门评估埋点开销，不生成逐帧轨迹。",
        "使用VT源池不等于已通过Instruments零内部转换核验。",
        "吞吐FAIL仍继续后续组；取消/后台/真实critical会停止并保存已采集资料。"]
}

extension M0Batch1Model {
    func runM4MediaDiagnostics() async {
        guard !isRunningAction, ready, MediaDiagnosticConfiguration.enabled,
              let recorder = m3Recorder, let renderer, let capability,
              let lens = capability.lenses.first(where: { $0.position == "back" && $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue }),
              let route = DeviceTierPolicy.select(lens: lens, fps: 60) else {
            m4QuickStatus = "相机尚未准备好，或设备没有可用4K60主摄路由。"; return
        }
        let id = UUID()
        m4QuickRunning = true; m4DiagnosticsRunning = true; m4QuickCancel = false; m4QuickWasBackgrounded = false
        m4QuickArchiveURL = nil; m4QuickProgress = 0
        autoSleep = false; motion.stop(); simulatedThermal = "system"
        m4QuickResetControls(); cinemaMonitor = false; monitorAspect = "full"; monitorRotation = 1; syncMonitorControls()
        let budget = UIApplication.shared.beginBackgroundTask(withName: "4K60 diagnostic results", expirationHandler: nil)
        var report = M4MediaDiagnosticReport(runID: id, gitCommit: gitCommit, device: hardwareModel(),
            system: UIDevice.current.systemVersion, startedAt: Date())
        var folder: URL?
        var scoped = false
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        defer {
            setM4Validation(false); cameraPower.touch()
            m4QuickRunning = false; m4DiagnosticsRunning = false
            if budget != .invalid { UIApplication.shared.endBackgroundTask(budget) }
        }
        func guardRun() throws {
            if m4QuickCancel || m4QuickWasBackgrounded || batch3InBackground || Task.isCancelled { throw CancellationError() }
            if ProcessInfo.processInfo.thermalState == .critical { throw M4QuickCSVReview.failure("真实温度达到critical，已安全停止") }
        }
        func save() async throws {
            guard let folder else { return }
            try await M4QuickFiles.write(encoder.encode(report), to: folder.appendingPathComponent("report.json"))
        }
        func writeResult(_ result: VideoRecorderCoordinator.Result, name: String) async throws {
            guard let folder else { return }
            try await M4QuickFiles.write(encoder.encode(result), to: folder.appendingPathComponent(name + ".json"))
            if let trace = result.clip.mediaDiagnostic, trace.frameTracingEnabled {
                var lines = ["token,surfaceID,pts,acquireNS,gpuCompleteNS,encodeEnterNS,encodeCallStartNS,encodeReturnNS,outputNS,rendererReleaseNS,writerEnqueueNS,writerStartNS,writerEndNS,requestedIDR,outputIDR,submitStatus,outputStatus"]
                func s<T>(_ v: T?) -> String { v.map { String(describing: $0) } ?? "" }
                for f in trace.frames {
                    let values = [String(f.token), String(f.surfaceID), s(f.pts), String(f.acquireNS), s(f.gpuCompleteNS),
                        s(f.encodeEnterNS), s(f.encodeCallStartNS), s(f.encodeReturnNS), s(f.outputNS), s(f.rendererReleaseNS),
                        s(f.writerEnqueueNS), s(f.writerStartNS), s(f.writerEndNS), s(f.requestedIDR), s(f.outputIDR), s(f.submitStatus), s(f.outputStatus)]
                    lines.append(values.joined(separator: ","))
                }
                try await M4QuickFiles.write(Data((lines.joined(separator: "\n") + "\n").utf8),
                    to: folder.appendingPathComponent(name + "_frames.csv"))
            }
        }
        do {
            let root = try M0ReportStore.directory()
            let target = root.appendingPathComponent("M4_4K60_Diagnostics_\(id.uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true); folder = target
            try await save()
            let required = MediaDiagnosticConfiguration.estimatedMovieBytes * 2 + 2_000_000_000
            guard let free = LocalStorageWatchdog.actualAvailableBytes(at: target), free >= required else {
                throw M4QuickCSVReview.failure("本轮含全部录像及ZIP，预计需要约\(Int(ceil(Double(required)/1e9)))GB即时可用空间；当前不足。")
            }
            try await camera.m4Telemetry.beginScope(id: id)
            scoped = true
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
            diagnosticAuditsEnabled = false; debugViewMode = .normal; displaySurfaceMode = .sdr
            for (index, config) in MediaDiagnosticConfiguration.plan.enumerated() {
                try guardRun()
                report.activeCase = config.id
                m4Scenario = "mediaDiagnostics/\(id.uuidString)/\(config.id)"
                camera.m4Telemetry.update(["scenario": m4Scenario]); camera.m4Telemetry.event("diagnosticCaseStart", flush: true)
                var summary = M4MediaCaseSummary(configuration: config)
                let slot = report.cases.count; report.cases.append(summary); try await save()
                var activeID: UUID?
                var result: VideoRecorderCoordinator.Result?
                do {
                    setM4Validation(true, thermal: .nominal, motion: 0.06)
                    if ProcessInfo.processInfo.thermalState != .nominal {
                        ready = false; await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
                        let coolingStart = ProcessInfo.processInfo.systemUptime
                        while ProcessInfo.processInfo.thermalState != .nominal {
                            try guardRun()
                            guard ProcessInfo.processInfo.systemUptime - coolingStart < 180 else { throw M4QuickCSVReview.failure("自动降温等待超时，本轮保留结果后结束") }
                            m4QuickStatus = "自动等待手机恢复正常温度，随后继续第\(index+1)组。无需设置或点击。"
                            try await Task.sleep(for: .seconds(1))
                        }
                    }
                    await camera.setForceVideoOnly(!config.withAudio)
                    workMode = .idle1080p
                    try await applyM4QuickSelection(route)
                    var gate = CaptureWarmupGate(), warmed = false
                    for _ in 0..<160 {
                        try guardRun()
                        if gate.observe(await camera.warmupObservation(previewFrames: await renderer.completedPreviewFrames())) { warmed = true; break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    guard warmed else { throw M4QuickCSVReview.failure("本组画面未在16秒内稳定") }
                    // Also let any preceding synthetic serious policy recover.
                    for _ in 0..<16 { try guardRun(); try await Task.sleep(for: .milliseconds(250)) }
                    setM4Validation(true, thermal: config.seriousPreview ? .serious : .nominal, motion: 0.06)
                    await m4PowerTick()
                    summary.capture = await camera.powerAudit(); summary.audio = await camera.audioAudit()
                    summary.thermalStart = ProcessInfo.processInfo.thermalState.rawValue
                    summary.renderBefore = await renderer.snapshot(); summary.displayBefore = await renderer.displaySnapshot()
                    let audioAvailable = summary.audio["audioMode"] == "pureCinema"
                    if config.withAudio && !audioAvailable { throw M4QuickCSVReview.failure("有声对照所需麦克风不可用，不能静默改成无声") }
                    let profile: VideoEncodingProfile = config.bits == 8
                        ? .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: 60)
                        : .hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: 60)
                    activeID = try await recorder.start(profile: profile, orientation: .portrait, withAudio: config.withAudio,
                        exportDirectory: target, diagnosticConfiguration: config)
                    workMode = .recDualOut; streamPowerState = .recordingDualOut; syncOpticalControls()
                    let start = ProcessInfo.processInfo.systemUptime
                    var lastCheckpoint = -Double.infinity
                    while ProcessInfo.processInfo.systemUptime - start < config.seconds {
                        try guardRun()
                        guard recorder.state != .idle else { throw M4QuickCSVReview.failure("本组录像提前结束") }
                        let elapsed = ProcessInfo.processInfo.systemUptime - start
                        m4QuickStatus = "自动对照 \(index+1)/\(MediaDiagnosticConfiguration.plan.count)：\(config.id)\n本组剩约\(max(1,Int(ceil(config.seconds-elapsed))))秒。保持场景尽量不变即可。"
                        m4QuickProgress = (Double(index) + min(1, elapsed/config.seconds)) / Double(MediaDiagnosticConfiguration.plan.count) * 0.92
                        if elapsed - lastCheckpoint >= 1 {
                            if let cp = recorder.diagnosticCheckpoint() { summary.checkpoints.append(cp) }
                            lastCheckpoint = elapsed
                            report.cases[slot] = summary; try await save()
                        }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    result = await recorder.stop(reason: "diagnosticDuration")
                } catch {
                    summary.state = error is CancellationError ? "INTERRUPTED" : "FAILED"
                    summary.error = error.localizedDescription
                    if recorder.state != .idle { result = await recorder.stop(reason: "diagnosticInterrupted") }
                    else if let activeID, recorder.result?.id == activeID { result = recorder.result }
                }
                if let result, result.id == activeID {
                    let name = String(format: "%02d_", index) + config.id
                    try await writeResult(result, name: name)
                    summary.resultFile = name + ".json"; summary.movie = result.hasVideo ? result.clip.movie : nil
                    summary.preEncodeDrops = result.clip.preEncodeDroppedFrames
                    let t = result.clip.timing
                    summary.averageFPS = t.flatMap { $0.videoSpanSeconds > 0 ? Double(result.clip.appended)/$0.videoSpanSeconds : nil }
                    summary.checks.append(.measured("完整封包", result.hasVideo && result.clip.passed && result.reason == "diagnosticDuration", result.reason))
                    summary.checks.append(.measured("母片60fps与零丢帧", t.map {
                        MediaThroughputGate.passed(frames: result.clip.appended, span: $0.videoSpanSeconds, fps: 60,
                            maxGap: $0.maxVideoGapSeconds, preDrops: result.clip.preEncodeDroppedFrames,
                            lateDrops: result.clip.encoderAdmissionDroppedFrames ?? 0)
                    } ?? false, "fps=\(summary.averageFPS ?? 0),preDrops=\(result.clip.preEncodeDroppedFrames)"))
                    summary.checks.append(.measured("录像导出", result.diagnosticExportError == nil && FileManager.default.fileExists(atPath: target.appendingPathComponent(result.clip.movie).path), result.diagnosticExportError ?? "已移动至结果目录"))
                    if config.traceFrames {
                        let diag = result.clip.mediaDiagnostic
                        summary.checks.append(.measured("拒绝计数闭合", diag.map { UInt64($0.drops.values.reduce(0,+)) == result.clip.preEncodeDroppedFrames } ?? false, "gate+ledgerFull+poolExhausted+lateEncoderAdmission"))
                        summary.checks.append(.measured("逐帧轨迹无溢出", diag?.traceOverflow == 0, "最多12000条/组"))
                    }
                    if summary.state == "RUNNING" { summary.state = summary.checks.contains(where: { $0.status == "FAIL" }) ? "CAPTURED_WITH_FAILURES" : "CAPTURED_PASS" }
                } else if summary.state == "RUNNING" { summary.state = "FAILED"; summary.error = "没有取得匹配本组的录像结果" }
                summary.thermalEnd = ProcessInfo.processInfo.thermalState.rawValue
                summary.renderAfter = await renderer.snapshot(); summary.displayAfter = await renderer.displaySnapshot()
                if summary.thermalStart != 0 || summary.thermalEnd != 0 || summary.checkpoints.contains(where: { $0.actualThermalState != 0 }) {
                    summary.checks.append(M4QuickCheck(name: "热态可比性", status: "NOT_MEASURED", detail: "真实热态发生变化，结合CSV分段分析，不能直接归因配置差异"))
                }
                report.cases[slot] = summary; try await save()
                workMode = .idle1080p; streamPowerState = .activeIdle; syncOpticalControls()
                try guardRun()
                if summary.error?.contains("降温等待超时") == true { throw M4QuickCSVReview.failure(summary.error!) }
            }
            report.state = report.cases.contains(where: { $0.state != "CAPTURED_PASS" }) ? "COMPLETED_WITH_FINDINGS" : "COMPLETED"
        } catch {
            report.state = error is CancellationError ? "INTERRUPTED" : "FAILED"
            report.error = error.localizedDescription
        }
        if recorder.state != .idle {
            if let result = await recorder.stop(reason: "diagnosticInterrupted") { try? await writeResult(result, name: "interrupted_tail") }
        }
        await camera.setForceVideoOnly(false)
        setM4Validation(false); cameraPower.touch(); workMode = .idle1080p; syncOpticalControls()
        streamPowerState = batch3InBackground ? .deepSleepStopped : .activeIdle
        report.activeCase = nil; report.finishedAt = Date()
        guard let folder else { m4QuickStatus = report.error ?? "结果目录不可用"; return }
        do {
            camera.m4Telemetry.event("mediaDiagnosticsFinished", flush: true)
            if scoped { report.csv = try await camera.m4Telemetry.export(to: folder).lastPathComponent }
            try await save()
            m4QuickStatus = "全部可执行对照已采集，正在自动生成结果ZIP，录像较多请耐心等待…"
            m4QuickProgress = 0.95
            let zip = folder.deletingLastPathComponent().appendingPathComponent("M4_4K60_Diagnostics_\(id.uuidString).zip")
            m4QuickArchiveURL = try await M4QuickFiles.archive(directory: folder, to: zip, moveSnapshot: true)
            m4QuickProgress = 1
            m4QuickSaveStatus = "已自动保存：\(zip.lastPathComponent)\n含每组实际参数、逐帧CSV、拒绝原因、延迟、录像和总报告。"
            m4QuickStatus = "\(report.state) · 本轮完成\(report.cases.count)/\(report.plan.count)组；吞吐不达标会保留FAIL，不影响其余组采集。"
            if !batch3InBackground { m4QuickPresentShare = true }
        } catch {
            report.state = "EXPORT_FAILED"; report.error = [report.error,error.localizedDescription].compactMap { $0 }.joined(separator: "; ")
            try? await save(); m4QuickStatus = "ZIP未完成，全部已采集原始资料仍保留在：\(folder.lastPathComponent)\n\(error.localizedDescription)"
        }
    }
}
