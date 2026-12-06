import AVFoundation
import UIKit

private struct M4QuickPhase: Codable {
    let id: String
    let configuration: [String: String]
    let seconds: Double
    let status: String
}
private struct M4QuickRunReport: Encodable {
    let runID: UUID
    let gitCommit: String
    let startedAt: Date
    var finishedAt: Date?
    var state = "RUNNING"
    var phases: [M4QuickPhase] = []
    var checks: [M4QuickCheck] = []
    var files: [String] = []
    var error: String?
    let physicalAcceptance = "PENDING"
    let followUps = ["自动切换50/60Hz设置不证明真实灯光无频闪", "当前现场未必包含夜景、霓虹或真实外置ND，不能自动判为已验证",
        "1.04倍率是临时测试表，不是设备实测标定", "录中锁参仅做4Hz采样检查，不代替逐帧零漂移结论", "完整热控/暗场/物理按键仍属于后续阶段"]
}

extension M0Batch1Model {
    func cancelM4QuickValidation() {
        m4QuickCancel = true
        m3Recorder?.requestStop(reason: "user")
        m4QuickStatus = "正在停止并保存已完成的资料…"
    }
    private func m4QuickGuard() throws {
        if m4QuickCancel || batch3InBackground || Task.isCancelled { throw CancellationError() }
        if ProcessInfo.processInfo.thermalState == .critical { throw M4QuickCSVReview.failure("手机温度过高，已停止测试并保留资料") }
    }
    private func m4QuickWait(_ seconds: Double, message: String, recording: Bool = false) async throws {
        let start = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - start < seconds {
            try m4QuickGuard()
            if recording, m3Recorder?.state == .idle { throw M4QuickCSVReview.failure("录像提前结束；原因已保留到报告") }
            let remaining = Int(ceil(seconds - (ProcessInfo.processInfo.systemUptime - start)))
            m4QuickStatus = "\(message)\n约剩 \(max(1, remaining)) 秒；无需点击设置或保存。"
            try await Task.sleep(for: .milliseconds(250))
        }
    }
    private func m4QuickWarmup() async throws {
        var gate = CaptureWarmupGate()
        for _ in 0..<160 {
            try m4QuickGuard()
            guard let renderer else { throw M4QuickCSVReview.failure("预览不可用") }
            let previewFrames = await renderer.completedPreviewFrames()
            let observation = await camera.warmupObservation(previewFrames: previewFrames)
            if gate.observe(observation) { return }
            m4QuickStatus = "正在自动等待画面稳定，请暂时拿稳手机…"
            try await Task.sleep(for: .milliseconds(100))
        }
        throw M4QuickCSVReview.failure("画面一直未稳定，本轮未强行开录；请保持光线和手机稳定后重试")
    }
    func m4QuickResetControls() {
        m4MainsHz = 50; m4Professional50Hz = false; setM4Mains()
        m4ExposureBias = 0; camera.exposureAE.setUserExposureBiasEV(0)
        preserveAmbientWarmth = false; ndCompensationStops = 0
        baseLutOpacity = 1; lookLutOpacity = 1; strength = 0; whiteBalanceGM = 0
        updateM4ColorControls()
    }
    func runM4QuickValidation() async {
        guard !m4QuickRunning else { return }
        guard ready, !isRunningAction, let capability, renderer != nil, let recorder = m3Recorder,
              let primary = capability.lenses.first(where: { $0.position == "back" && $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue }),
              let main = DeviceTierPolicy.select(lens: primary, fps: 30) else {
            m4QuickStatus = "相机尚未准备好，请等预览出现后再点开始。"; return
        }
        m4QuickRunning = true; m4QuickCancel = false; m4QuickWasBackgrounded = false; m4QuickProgress = 0
        m4QuickArchiveURL = nil; m4QuickSaveStatus = "正在自动保存本轮资料…"
        let previousIdle = IdleTimerCoordinator.validationIdleDisabled
        IdleTimerCoordinator.validationIdleDisabled = true
        let budget = UIApplication.shared.beginBackgroundTask(withName: "M4 one-click results", expirationHandler: nil)
        autoSleep = false; motion.stop(); simulatedThermal = "system"
        let id = UUID()
        var report = M4QuickRunReport(runID: id, gitCommit: gitCommit, startedAt: Date())
        var folder: URL?
        var movieStarted = false
        var recordingResult: VideoRecorderCoordinator.Result?
        let lenses = capability.lenses.filter { $0.position == "back" && !$0.isVirtual && DeviceTierPolicy.select(lens: $0, fps: 30) != nil }
        let expectedPhases = Double(18 + lenses.count * 3)
        defer {
            m4QuickRunning = false
            IdleTimerCoordinator.validationIdleDisabled = previousIdle
            if budget != .invalid { UIApplication.shared.endBackgroundTask(budget) }
        }
        @MainActor func save() async throws {
            guard let folder else { return }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
            try await M4QuickFiles.write(encoder.encode(report), to: folder.appendingPathComponent("report.json"))
        }
        @MainActor func phase(_ name: String, seconds: Double, message: String,
                   action: @MainActor () async throws -> Void) async throws {
            try m4QuickGuard()
            let start = ProcessInfo.processInfo.systemUptime
            m4Scenario = "oneclick_\(id.uuidString)/\(name)"
            camera.m4Telemetry.update(["scenario": m4Scenario]); camera.m4Telemetry.event("phaseStart")
            m4QuickStatus = message
            try await action()
            try await m4QuickWait(seconds, message: message)
            report.phases.append(M4QuickPhase(id: name, configuration: ["deviceID": selection?.deviceID ?? "", "fps": String(selection?.fps ?? 0),
                "tier": selection?.tier.rawValue ?? "", "mainsHz": String(m4MainsHz), "professional50Hz": String(m4Professional50Hz)],
                seconds: ProcessInfo.processInfo.systemUptime - start, status: "CAPTURED"))
            m4QuickProgress = min(0.90, Double(report.phases.count) / expectedPhases)
            try await save()
        }
        do {
            let root = try M0ReportStore.directory()
            let target = root.appendingPathComponent("M4_一键验证_\(id.uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true); folder = target
            try await save()
            if recordAudio, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            }
            try await camera.m4Telemetry.beginScope(id: id)
            m4QuickResetControls()
            workMode = .idle1080p; debugViewMode = .normal; diagnosticAuditsEnabled = false
            try await applyM4QuickSelection(main)
            // A known creative LUT makes manual changes visible. It remains labelled as a fixture.
            guard await prepareStep6Recipes() == 0 else { throw M4QuickCSVReview.failure("测试配方载入失败") }
            updateM4ColorControls()
            try await phase("baseline", seconds: 6, message: "1/5：请竖着拿稳，对准同时有亮处和暗处的场景。") {}
            for bias in [1.0, -1.0, 0.0] {
                try await phase("bias_\(bias)", seconds: 3, message: "1/5：正在自动检查曝光变化，画面变亮变暗是正常现象。") {
                    m4ExposureBias = bias; camera.exposureAE.setUserExposureBiasEV(bias)
                }
            }
            for fps in [24, 30, 60] {
                guard let route = DeviceTierPolicy.select(lens: primary, fps: fps) else {
                    report.checks.append(M4QuickCheck(name: "\(fps)fps采集", status: "UNSUPPORTED", detail: "设备能力探测不支持该组合")); continue
                }
                for hz in [50, 60] {
                    try await phase("cadence_\(fps)_\(hz)", seconds: 3, message: "2/5：正在自动切换拍摄速度和灯光设置，请保持手机稳定。") {
                        m4MainsHz = hz; setM4Mains(); try await applyM4QuickSelection(route)
                    }
                }
            }
            try await phase("professional_shutter", seconds: 3, message: "2/5：正在检查另一组灯光设置。") {
                m4MainsHz = 50; m4Professional50Hz = true; setM4Mains(); try await applyM4QuickSelection(main)
            }
            m4Professional50Hz = false; setM4Mains()
            for index in 0..<6 {
                try await phase("manual_color_\(index)", seconds: 2, message: "3/5：正在自动切换暖光和画面效果，颜色变化是正常现象。") {
                    switch index {
                    case 0: preserveAmbientWarmth = true
                    case 1: preserveAmbientWarmth = false
                    case 2: ndCompensationStops = 2
                    case 3: ndCompensationStops = 6
                    case 4: baseLutOpacity = 0.6; lookLutOpacity = 0.6; strength = 0.2; whiteBalanceGM = -0.2
                    default: m4QuickResetControls()
                    }
                    updateM4ColorControls()
                }
            }
            for (index, lens) in lenses.enumerated() {
                guard let route = DeviceTierPolicy.select(lens: lens, fps: 30) else { continue }
                try await phase("lens_\(index)_near", seconds: 2, message: "4/5：正在自动检查第\(index+1)个镜头，保持竖屏即可。") {
                    try await applyM4QuickSelection(route)
                    await camera.useBreathingValidationProfile(true)
                    try await camera.setFocusPositionForValidation(0)
                }
                try await phase("lens_\(index)_far", seconds: 2, message: "4/5：正在检查远端对焦和防抖回读。") { try await camera.setFocusPositionForValidation(1) }
                try await phase("lens_\(index)_restore", seconds: 1, message: "4/5：正在恢复镜头原来的标定参数。") {
                    try await camera.setFocusPositionForValidation(nil); await camera.useBreathingValidationProfile(false)
                }
            }
            try await applyM4QuickSelection(main)
            m4QuickResetControls(); await camera.useBreathingValidationProfile(false)
            try await camera.setFocusPositionForValidation(nil)
            try await m4QuickWarmup()
            try m4QuickGuard()
            m4Scenario = "oneclick_\(id.uuidString)/record_lock"
            camera.m4Telemetry.update(["scenario": m4Scenario])
            let audio = await camera.audioAudit()
            let profile: VideoEncodingProfile = main.tier == .b ? .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: 30)
                : .hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: 30)
            _ = try await recorder.start(profile: profile, orientation: .portrait, withAudio: recordAudio && audio["audioMode"] == "pureCinema", exportDirectory: target)
            movieStarted = true; workMode = .recDualOut; streamPowerState = .recordingDualOut; syncOpticalControls()
            try await m4QuickWait(10, message: "5/5：正在自动录像。请缓慢从较亮处转向较暗处，随后会自动停止和保存。", recording: true)
            recordingResult = await recorder.stop(reason: "user")
            movieStarted = false
            report.state = "COMPLETED_WITH_PHYSICAL_FOLLOWUPS"
        } catch {
            report.state = error is CancellationError ? "INTERRUPTED" : "FAILED"
            report.error = "\(m4Scenario): \(error.localizedDescription)"
        }
        // Always finalize and save, including interruption, preparation failure and cancellation.
        if movieStarted || recorder.state != .idle { recordingResult = await recorder.stop(reason: m4QuickCancel ? "user" : "validationInterrupted") }
        if let result = recordingResult {
            report.checks.append(.measured("实际录像封包", result.hasVideo && result.clip.passed && result.reason == "user", "\(result.reason), \(result.clip.appended)帧, stopToIdle=\(result.stopToIdleMS)ms"))
            if result.hasVideo { report.files.append(result.clip.movie) }
        }
        await camera.useBreathingValidationProfile(false)
        m4QuickResetControls()
        if !batch3InBackground, !m4QuickWasBackgrounded {
            do { try await camera.setFocusPositionForValidation(nil) } catch { /* Retain the original run failure. */ }
        }
        workMode = .idle1080p; syncOpticalControls()
        if !batch3InBackground, !m4QuickCancel, !m4QuickWasBackgrounded {
            do { try await applyM4QuickSelection(main) }
            catch { report.checks.append(.measured("预览恢复", false, error.localizedDescription)) }
        }
        streamPowerState = batch3InBackground || m4QuickWasBackgrounded ? .deepSleepStopped : .activeIdle
        if m4QuickWasBackgrounded { report.state = "INTERRUPTED" }
        report.finishedAt = Date()
        guard let folder else { m4QuickStatus = "无法创建结果目录：\(report.error ?? "未知错误")"; return }
        m4QuickStatus = "测试已结束，正在自动整理、检查和打包，请稍候…"; m4QuickProgress = 0.93
        do {
            camera.m4Telemetry.event("oneClickFinished", flush: true)
            let csv = try await camera.m4Telemetry.export(to: folder)
            report.files.append(csv.lastPathComponent)
            report.checks += try await M4QuickFiles.reviewCSV(at: csv)
            // M3 exports a diagnostic clone asynchronously before Photos import.
            for movie in report.files.filter({ $0.hasSuffix(".mov") }) {
                let path = folder.appendingPathComponent(movie)
                for _ in 0..<80 {
                    if FileManager.default.fileExists(atPath: path.path) { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                report.checks.append(.measured("录像已进入结果包", FileManager.default.fileExists(atPath: path.path), movie))
            }
            if report.state == "COMPLETED_WITH_PHYSICAL_FOLLOWUPS", report.checks.contains(where: { $0.status == "FAIL" }) { report.state = "COMPLETED_WITH_FAILURES" }
            try await save()
            let zip = folder.deletingLastPathComponent().appendingPathComponent("M4_结果包_\(id.uuidString).zip")
            m4QuickArchiveURL = try await M4QuickFiles.archive(directory: folder, to: zip)
            m4QuickProgress = 1
            m4QuickSaveStatus = "已自动保存：\(zip.lastPathComponent)\n本轮报告和采集资料已打包，不用再点保存。"
            m4QuickStatus = report.state == "COMPLETED_WITH_PHYSICAL_FOLLOWUPS" ? "自动测试完成，结果已保存。实景项目会由报告继续复核。" : "资料已保存，报告中有中断或需复核项目。"
            if !batch3InBackground { m4QuickPresentShare = true }
        } catch {
            report.state = "EXPORT_FAILED"
            report.error = [report.error, error.localizedDescription].compactMap { $0 }.joined(separator: "; ")
            try? await save()
            m4QuickStatus = "打包未完成，原始报告和资料已保留。"
            m4QuickSaveStatus = "M0Reports/\(folder.lastPathComponent)\n\(error.localizedDescription)"
        }
    }
}
