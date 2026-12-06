import AVFoundation
import UIKit

private struct M4BuildBReport: Encodable {
    let runID: UUID
    let gitCommit: String
    let device: String
    let system: String
    let startedAt: Date
    let regressionConfiguration = ["poolCapacity": "6", "ledgerCapacity": "6", "initialSpeed": "unset",
        "dataRateLimits": "unset", "frameTrace": "disabled", "sixSlotRetest": "true"]
    var finishedAt: Date?
    var state = "RUNNING"
    var checks: [M4QuickCheck] = []
    var recordings: [VideoRecorderCoordinator.Result] = []
    var renderAudits: [M4BuildBRenderAudit] = []
    var phases: [M4BuildBPhase] = []
    var hardwareCapabilities: [String: String] = [:]
    var files: [String] = []
    var error: String?
    let physicalAcceptance = "PENDING"
    let physicalFollowUps = ["真实音量键/Camera Control按键与系统音量释放需实按；自动循环标记为合成入口",
        "真实拿起机身、触觉、0黑闪、OLED功耗需观察；运动注入不能替代传感器实测",
        "真实热态与注入值分别记录；自动测试不会把手机加热至critical",
        "Step1–3的实景光照、ND和镜头标定沿用Build A证据，缺失时不自动通过"]
}

private struct M4BuildBPhase: Encodable {
    let name: String
    let fps: Int
    let policy: EffectivePreviewPowerPolicy
    let display: M0DisplayAudit
}

private struct M4BuildBRenderAudit: Encodable {
    let recordingID: UUID
    let fps: Int
    let before: RenderTelemetry
    let after: RenderTelemetry
    let scope = "录制激活后快照至封包后快照，累计计数差"
}

extension M0Batch1Model {
    func runM4BuildBValidation() async {
        guard !isRunningAction, ready, let recorder = m3Recorder, let renderer, let capability,
              let lens = capability.lenses.first(where: { $0.position == "back" && $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue }),
              let base = DeviceTierPolicy.select(lens: lens, fps: 30) else { return }
        guard M4DebugOverrides.available else { m4QuickStatus = "当前不是 Build B 验证包"; return }
        let id = UUID()
        m4QuickRunning = true; m4QuickCancel = false; m4QuickWasBackgrounded = false
        m4QuickArchiveURL = nil; m4QuickProgress = 0; m4BuildBResults = []
        m4QuickSaveStatus = "正在自动记录 CSV、录像、逐项判定和设备能力…"
        autoSleep = false; motion.stop(); simulatedThermal = "system"
        m4QuickResetControls(); cinemaMonitor = false; monitorAspect = "full"; monitorRotation = 1
        syncMonitorControls()
        let budget = UIApplication.shared.beginBackgroundTask(withName: "M4 Build B", expirationHandler: nil)
        var report = M4BuildBReport(runID: id, gitCommit: gitCommit, device: hardwareModel(),
            system: UIDevice.current.systemVersion, startedAt: Date())
        var folder: URL?
        var renderStart: RenderTelemetry?
        defer {
            setM4Validation(false); cameraPower.touch()
            m4QuickRunning = false
            if budget != .invalid { UIApplication.shared.endBackgroundTask(budget) }
        }
        func guardRun() throws {
            if m4QuickCancel || batch3InBackground || m4QuickWasBackgrounded || Task.isCancelled { throw CancellationError() }
            if ProcessInfo.processInfo.thermalState == .critical { throw M4QuickCSVReview.failure("真实温度 critical，已安全终止") }
        }
        func save() async throws {
            guard let folder else { return }
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
            try await M4QuickFiles.write(e.encode(report), to: folder.appendingPathComponent("report.json"))
        }
        func wait(_ seconds: Double, _ message: String) async throws {
            m4QuickStatus = message
            let start = ProcessInfo.processInfo.systemUptime
            while ProcessInfo.processInfo.systemUptime - start < seconds {
                try guardRun(); try await Task.sleep(for: .milliseconds(100))
            }
        }
        func phase(_ name: String, thermal: CameraThermalState, motion: Double = 0.06, seconds: Double = 2) async throws {
            try guardRun()
            m4Scenario = "buildB/\(id.uuidString)/\(selection?.fps ?? 0)/\(name)"
            camera.m4Telemetry.update(["scenario": m4Scenario, "hardwareSource": "automaticInjection"])
            camera.m4Telemetry.event("phaseStart", flush: true)
            setM4Validation(true, thermal: thermal, motion: motion)
            try await wait(seconds, "自动验证：\(name) · \(selection?.fps ?? 0)fps\n画面明暗和帧率变化是测试过程，无需设置。")
            await m4PowerTick()
            report.phases.append(M4BuildBPhase(name: name, fps: selection?.fps ?? 0,
                policy: effectivePreviewPolicy, display: await renderer.displaySnapshot()))
            report.checks.append(.measured("\(selection?.fps ?? 0)/\(name)/持续录制", recorder.state != .idle, "state=\(recorder.state.rawValue)"))
            try await save()
        }
        func collect(_ result: VideoRecorderCoordinator.Result?, expected: String) async throws {
            guard let result else { throw M4QuickCSVReview.failure("录像收尾没有返回结果") }
            report.recordings.append(result); m4BuildBResults.append(result)
            if let renderStart {
                report.renderAudits.append(M4BuildBRenderAudit(recordingID: result.id, fps: selection?.fps ?? 30,
                    before: renderStart, after: await renderer.snapshot()))
            }
            report.checks.append(.measured("录像完整封包 \(report.recordings.count)", result.hasVideo && result.clip.passed && result.reason == expected,
                "\(result.reason), frames=\(result.clip.appended), stopToIdle=\(result.stopToIdleMS)ms"))
            let fps = selection?.fps ?? 30
            let timing = result.clip.timing
            let average = timing.flatMap { $0.videoSpanSeconds > 0 ? Double(result.clip.appended) / $0.videoSpanSeconds : nil }
            let drops = result.clip.preEncodeDroppedFrames, late = result.clip.encoderAdmissionDroppedFrames ?? 0
            report.checks.append(.measured("母片零丢帧 \(report.recordings.count)", drops == 0 && late == 0,
                "preDrops=\(drops),lateDrops=\(late),分类=\(String(describing: result.clip.mediaDiagnostic?.drops))"))
            report.checks.append(.measured("母片实际帧率 \(report.recordings.count)", average.map {
                $0.isFinite && abs($0 - Double(fps)) <= max(0.5, Double(fps) * 0.01)
            } ?? false, "actual=\(average ?? 0),target=\(fps)"))
            report.checks.append(.measured("母片最大帧间隔 \(report.recordings.count)", timing.map {
                $0.maxVideoGapSeconds.isFinite && $0.maxVideoGapSeconds > 0 && $0.maxVideoGapSeconds <= 1.5 / Double(fps)
            } ?? false, "maxGapMS=\((timing?.maxVideoGapSeconds ?? 0)*1000),limitMS=\(1500/Double(fps))"))
            report.checks.append(.measured("母片吞吐与零丢帧 \(report.recordings.count)", timing.map {
                MediaThroughputGate.passed(frames: result.clip.appended, span: $0.videoSpanSeconds,
                    fps: fps, maxGap: $0.maxVideoGapSeconds, preDrops: drops, lateDrops: late)
            } ?? false, "缺失时序证据也判为FAIL"))
            let audit = result.clip.mediaDiagnostic
            report.checks.append(.measured("分类丢帧计数闭合 \(report.recordings.count)", audit.map {
                UInt64($0.drops.values.reduce(0,+)) == drops
            } ?? false, "gate+ledgerFull+poolExhausted+lateEncoderAdmission"))
            report.checks.append(.measured("默认无逐帧大日志 \(report.recordings.count)", audit.map {
                !$0.frameTracingEnabled && $0.frames.isEmpty
            } ?? false, "保留分类汇总与会话参数"))
            if expected == "thermalCritical" {
                report.checks.append(.measured("critical封包<400ms", result.stopToIdleMS < 400, "\(result.stopToIdleMS)ms"))
            }
            if result.hasVideo { report.files.append(result.clip.movie) }
            workMode = .idle1080p; streamPowerState = .activeIdle; syncOpticalControls()
            try await save()
        }
        func start(_ route: CaptureSelection) async throws {
            try guardRun()
            let profile: VideoEncodingProfile = route.tier == .b
                ? .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: route.fps)
                : .hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: route.fps)
            let audio = await camera.audioAudit()
            _ = try await recorder.start(profile: profile, orientation: .portrait,
                withAudio: audio["audioMode"] == "pureCinema", exportDirectory: folder)
            workMode = .recDualOut; streamPowerState = .recordingDualOut; syncOpticalControls()
            renderStart = await renderer.snapshot()
        }
        do {
            let target = try M0ReportStore.directory().appendingPathComponent("M4_BuildB_\(id.uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true); folder = target
            try await save(); try await camera.m4Telemetry.beginScope(id: id)
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
            workMode = .idle1080p; debugViewMode = .normal; diagnosticAuditsEnabled = false
            for (index, fps) in [60, 30, 24].enumerated() {
                guard let route = DeviceTierPolicy.select(lens: lens, fps: fps) else {
                    report.checks.append(M4QuickCheck(name: "4K\(fps)", status: "UNSUPPORTED", detail: "实际设备不支持")); continue
                }
                setM4Validation(true, thermal: .nominal, motion: 0.06)
                try await applyM4QuickSelection(route)
                try await wait(4, "自动准备 4K\(fps)，等待恢复滞回…")
                await m4PowerTick()
                report.hardwareCapabilities = await camera.hardwareControlAudit()
                guard effectivePreviewPolicy.recordingAllowed else { throw M4QuickCSVReview.failure("热保护仍在禁止录制") }
                try await start(route)
                try await phase("nominal", thermal: .nominal)
                let locked = await camera.hardwareControlAudit()
                if locked["sliderSupported"] == "true" {
                    report.checks.append(.measured("\(fps)Camera Control录中锁定", locked["sliderEnabled"] == "false", "sessionQueue实际回读"))
                } else {
                    report.checks.append(M4QuickCheck(name: "\(fps)Camera Control滑块", status: "UNSUPPORTED", detail: "设备/系统未提供此能力"))
                }
                try await phase("fair", thermal: .fair)
                report.checks.append(.measured("\(fps)fair整数分频", effectivePreviewPolicy.divisor == (fps == 60 ? 2 : 1), "divisor=\(effectivePreviewPolicy.divisor)"))
                cameraPower.touch()
                try await phase("tripod_dark", thermal: .fair, motion: 0, seconds: 4)
                report.checks.append(.measured("\(fps)三脚架暗场", tripodDimmed && effectivePreviewPolicy.dim == 0.30, "dim=\(effectivePreviewPolicy.dim)"))
                try await phase("serious_and_dark", thermal: .serious, motion: 0)
                // A touch uses the same wake path as the full-screen first-touch shield.
                wakeM4Tripod()
                try await phase("touch_wake_serious", thermal: .serious, seconds: 0.6)
                report.checks.append(.measured("\(fps)唤醒保留serious", !tripodDimmed && effectivePreviewPolicy.dim == 0.75 && effectivePreviewPolicy.serious1Tap, "divisor=\(effectivePreviewPolicy.divisor)"))
                try await phase("tripod_redim", thermal: .serious, motion: 0, seconds: 4)
                let wakeDecision = hardwareControls.ended(at: ProcessInfo.processInfo.systemUptime)
                report.checks.append(.measured("\(fps)物理首按门控（合成事件）", wakeDecision == .wake, "实体事件路径待真机实按"))
                try await phase("hardware_wake_serious", thermal: .serious, seconds: 0.6)
                try await phase("tripod_motion_prepare", thermal: .serious, motion: 0, seconds: 4)
                try await phase("pickup_wake", thermal: .serious, motion: 0.2, seconds: 0.8)
                report.checks.append(.measured("\(fps)两次运动唤醒（注入）", !tripodDimmed, "真实rotationRate仍保存在CSV"))
                try await phase("nominal_hysteresis", thermal: .nominal, seconds: 4)
                let actual = CameraThermalState(rawValue: ProcessInfo.processInfo.thermalState.rawValue) ?? .critical
                report.checks.append(.measured("\(fps)恢复受真实热态保护", effectivePreviewPolicy.serious1Tap == (actual >= .serious), "actual=\(actual.rawValue)"))
                setM4Validation(true, thermal: .critical)
                await m4PowerTick() // production requestStop + forced telemetry flush
                try await collect(await recorder.stop(reason: "thermalCritical"), expected: "thermalCritical")
                await m4PowerTick()
                report.checks.append(.measured("\(fps)待机critical禁录", !effectivePreviewPolicy.recordingAllowed, "recordingAllowed=\(effectivePreviewPolicy.recordingAllowed)"))
                m4QuickProgress = Double(index + 1) * 0.20
            }
            setM4Validation(true, thermal: .nominal, motion: 0.06)
            try await applyM4QuickSelection(base); try await wait(4, "自动恢复并执行20次交替启停入口…")
            await m4PowerTick()
            guard effectivePreviewPolicy.recordingAllowed else { throw M4QuickCSVReview.failure("热保护尚未解除") }
            for cycle in 0..<10 {
                camera.m4Telemetry.update(["scenario": "buildB/\(id.uuidString)/toggle_\(cycle)", "hardwareSource": cycle % 2 == 0 ? "screenSynthetic" : "hardwareSynthetic"])
                try await start(base); try await wait(1.2, "自动启停循环 \(cycle+1)/10，无需操作…")
                try await collect(await recorder.stop(reason: "user"), expected: "user")
                m4QuickProgress = 0.60 + Double(cycle + 1) * 0.025
            }
            report.state = "COMPLETED_WITH_PHYSICAL_FOLLOWUPS"
        } catch {
            report.state = error is CancellationError ? "INTERRUPTED" : "FAILED"
            report.error = "\(m4Scenario): \(error.localizedDescription)"
        }
        if recorder.state != .idle {
            if let result = await recorder.stop(reason: "validationInterrupted") {
                report.recordings.append(result); if result.hasVideo { report.files.append(result.clip.movie) }
            }
        }
        setM4Validation(false); cameraPower.touch()
        workMode = .idle1080p; streamPowerState = batch3InBackground ? .deepSleepStopped : .activeIdle; syncOpticalControls()
        report.finishedAt = Date()
        guard let folder else { m4QuickStatus = "结果目录创建失败：\(report.error ?? "未知错误")"; return }
        do {
            m4QuickStatus = "正在自动收集 CSV、录像和报告并生成 ZIP…"; m4QuickProgress = 0.9
            camera.m4Telemetry.event("buildBFinished", flush: true)
            let csv = try await camera.m4Telemetry.export(to: folder); report.files.append(csv.lastPathComponent)
            for movie in report.files.filter({ $0.hasSuffix(".mov") }) {
                let path = folder.appendingPathComponent(movie)
                for _ in 0..<100 {
                    if FileManager.default.fileExists(atPath: path.path) { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                report.checks.append(.measured("录像进入结果包", FileManager.default.fileExists(atPath: path.path), movie))
            }
            let display = await renderer.displaySnapshot()
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try await M4QuickFiles.write(encoder.encode(display), to: folder.appendingPathComponent("display.json"))
            report.files.append("display.json")
            if report.state == "COMPLETED_WITH_PHYSICAL_FOLLOWUPS", report.checks.contains(where: { $0.status == "FAIL" }) { report.state = "COMPLETED_WITH_FAILURES" }
            try await save()
            let zip = folder.deletingLastPathComponent().appendingPathComponent("M4_BuildB_结果_\(id.uuidString).zip")
            m4QuickArchiveURL = try await M4QuickFiles.archive(directory: folder, to: zip, moveSnapshot: true)
            m4QuickProgress = 1
            m4QuickSaveStatus = "已自动保存：\(zip.lastPathComponent)\n包含本轮报告、CSV、录像和渲染计数。"
            m4QuickStatus = "\(report.state) · 自动采集完成，实按硬件与屏幕观感待真机确认。"
            if !batch3InBackground { m4QuickPresentShare = true }
        } catch {
            report.state = "EXPORT_FAILED"; report.error = [report.error, error.localizedDescription].compactMap { $0 }.joined(separator: "; ")
            try? await save(); m4QuickStatus = "ZIP 未完成，原始报告和资料已保留：\(error.localizedDescription)"
        }
    }
}
