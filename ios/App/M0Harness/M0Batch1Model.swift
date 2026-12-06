import AVFoundation
import SwiftUI

@MainActor
final class M0Batch1Model: ObservableObject {
    @Published var capability: CapabilityReport?
    @Published var lensID = ""
    @Published var fps = 30
    @Published var tier: CaptureTier = .s
    @Published var forceTierBMock = false
    @Published var workMode: PipelineWorkMode = .idle1080p
    @Published var debugViewMode: DebugViewMode = .normal
    @Published var diagnosticAuditsEnabled = true
    @Published var displaySurfaceMode: DisplaySurfaceMode = .sdr
    @Published var cinemaMonitor = false
    @Published var monitorAspect = "full"
    @Published var monitorRotation: UInt32 = 1
    @Published var opticalParams = OpticalControlParams.defaults(for: .s)
    @Published var strength: Float = 0
    @Published var m4Recording = false
    @Published var m4QuickRunning = false
    @Published var m4DiagnosticsRunning = false
    @Published var m4QuickStatus = "4K60 专项诊断：保持竖屏并让场景尽量不变，点一次自动完成24组对照和全部资料打包。约20分钟，遇到升温会自动等待降温；无需设置。"
    @Published var m4QuickProgress = 0.0
    @Published var m4QuickCancel = false
    var m4QuickWasBackgrounded = false
    @Published var m4QuickArchiveURL: URL?
    @Published var m4QuickPresentShare = false
    @Published var m4QuickSaveStatus = "结束后自动保存并生成一个结果包，不用手动应用设置或保存。"
    @Published var m4Busy = false
    @Published var m4Status = "Build A：先验证预览 AE / 暖光门控，再录制核对锁参。"
    @Published var m4ExportName = ""
    @Published var m4OpticalStatus = "等待镜头读数"
    @Published var m4Scenario = "window"
    @Published var m4NearScale: Float = 1
    @Published var m4MainsHz = 50
    @Published var m4Professional50Hz = false
    @Published var m4ExposureBias = 0.0
    var m4WasIdleDisabled = false
    @Published var ndCompensationStops = 0
    @Published var preserveAmbientWarmth = false
    @Published var baseLutOpacity: Float = 1
    @Published var lookLutOpacity: Float = 1
    @Published var whiteBalanceGM: Float = 0
    @Published var busy = false
    @Published var sweeping = false
    @Published var benchmarking = false
    @Published var ready = false
    @Published var audioCaptureMode = "尚未准备音频"
    @Published var status = "正在准备硬件探测…"
    @Published var telemetry = RenderTelemetry()
    @Published var lastStress: StressTelemetry?
    @Published var lastBenchmark: GpuBenchmarkRun?
    var step3Synthetic: M2Step3Validation.Result?
    var step3LiveRuns: [GpuBenchmarkRun] = []
    var step4Synthetic: M2Step4Validation.Result?
    var step4LiveRuns: [GpuBenchmarkRun] = []
    var step5LiveRuns: [M2Step5LiveRun] = []
    @Published var shortDisplayDiagnosticRunning = false
    @Published var step6Running = false
    var m3BackgroundPoolProbe: M3BackgroundPoolProbe?
    var m3Step2Session: M3VideoRenderHandoff?
    var m3Step3Session: M3VideoRenderHandoff?
    var m3RecordingRecovery: PendingRecordingRecovery?
    var m3Recorder: VideoRecorderCoordinator?
    @Published var m3Step5Running = false
    var m3Step5StopRequested = false
    @Published var m3Step4Running = false
    @Published var m3Step4CrashReady = false
    var m3Step4StopRequested = false
    @Published var m3Step3Running = false
    var m3Step3StopRequested = false
    @Published var m3Step2Running = false
    @Published var m3Step2UseLeft = false
    var m3Step2CancelRequested = false
    var step6CancelRequested = false
    var step6Report: M2Step6Report?
    @Published var renderer: M0ProbeRenderer?
    @Published var thermalState = thermalStateString(ProcessInfo.processInfo.thermalState)

    let camera = CameraSessionManager()
    lazy var cameraPower = CameraPowerController(queue: camera.exposureAE.controlQueue)
    let idleTimer = IdleTimerCoordinator()
    let hardwareControls = HardwareControlCoordinator()
    @Published var effectivePreviewPolicy = EffectivePreviewPowerPolicy()
    @Published var tripodDimmed = false
    @Published var isSystemControlsOverlayActive = false
    @Published var hardwareToast = ""
    @Published var thermalAlert = false
    var didAlertCritical = false
    var hardwareToastUntil = 0.0
    var lastPowerRecording = false
    var lastEncodingSerious = false
    var powerPolicyKey = ""
    var hudTransitionSeconds = 1.5
    var hardwareActionBusy = false
    var m4BuildBResults: [VideoRecorderCoordinator.Result] = []
    let gitCommit = Bundle.main.object(forInfoDictionaryKey: "GitCommitHash") as? String ?? "unknown"
    let cxxOptimizationLevel = Bundle.main.object(forInfoDictionaryKey: "CxxOptimizationLevel") as? String ?? "unknown"
    let ltoMode = Bundle.main.object(forInfoDictionaryKey: "LtoMode") as? String ?? "unknown"

    private var worker: M0LutStressRunner?
    private(set) var selection: CaptureSelection?
    private var configuration: [String: String] = [:]
    private var history: [RouteEvidence] = []
    private var stressRuns: [StressTelemetry] = []
    private var gpuBenchmarks: [GpuBenchmarkRun] = []
    private var screenshots: [ScreenshotEvidence] = []
    private var initialized = false

    var selectedLens: LensCapability? { capability?.lenses.first { $0.id == lensID } }
    var candidate: CaptureSelection? {
        selectedLens.flatMap { DeviceTierPolicy.select(lens: $0, fps: fps, requested: tier,
                                                       forceTierBMock: forceTierBMock) }
    }
    var controlsMatchCapture: Bool { selection == candidate && ready }
    var colorControlsAvailable: Bool { ready && !busy && !sweeping && !benchmarking && !batch3Busy && !step6Running && sleepStage == "awake" }
    var isRunningAction: Bool { busy || sweeping || benchmarking || batch3Busy || recordingActive || m4Recording || m4Busy || m4QuickRunning || sleepStage != "awake" }

    @Published var batch3Busy = false
    @Published var recordingActive = false
    @Published var streamPowerState: StreamPowerState = .activeIdle
    var sleepStage: String {
        get {
            switch streamPowerState {
            case .lightSleep30Hz: "light"
            case .deepSleepStopped: "deep"
            default: "awake"
            }
        }
        set {
            switch newValue {
            case "light": streamPowerState = .lightSleep30Hz
            case "deep": streamPowerState = .deepSleepStopped
            default: streamPowerState = recordingActive ? .recordingDualOut : .activeIdle
            }
        }
    }
    @Published var wakeMaskOpacity = 0.0
    let motion = StreamMotionMonitor()
    @Published var exposureNDRecommended = false
    var lastActivityUptime = ProcessInfo.processInfo.systemUptime
    var touchActive = false
    var sleepRestoreMode: PipelineWorkMode?
    @Published var autoSleep = false
    @Published var probeCodec = "HEVC"
    @Published var recordAudio = true
    @Published var simulatedThermal = "system"
    @Published var batch3Status = "Batch 3 待真机验证"
    @Published var wakeEvidence: [M0WakeEvidence] = []
    @Published var sleepEvidence: [M0SleepEvidence] = []
    @Published var recordingEvidence: [M0RecordingEvidence] = []
    @Published var policyEvidence: [M0PolicyEvidence] = []
    @Published var displayRuns: [M0DisplayRun] = []
    var batch3Recorder: M0RecordingProbe?
    var batch3MovieURL: URL?
    var lastActivity = Date()
    var batch3InBackground = false
    var wakeLoopCancelled = false
    var lastPolicy = ""
    var recordingRestore: M0RecordingRestore?

    func initialize() async {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard !initialized else { return }
        initialized = true
        hardwareControls.onWake = { [weak self] in self?.wakeM4Tripod(hardware: true) }
        hardwareControls.onShutter = { [weak self] time in
            guard let self else { return }
            Task { await self.m4Shutter(source: "physical", at: time) }
        }
        camera.onSystemControlsOverlay = { [weak self] active in
            Task { @MainActor in self?.isSystemControlsOverlayActive = active }
        }
        do {
            // Preserve a diagnostic clone even when cold-start recovery moves
            // the original into Photos before the user opens the export UI.
            let recovery = try PendingRecordingRecovery(exportDirectory: M0ReportStore.directory()); m3RecordingRecovery = recovery
            Task { _ = await recovery.scan() }
        } catch { NSLog("M3 pending recovery unavailable: %@", String(describing: error)) }
        busy = true
        defer { busy = false }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            status = "请在系统设置中允许 Halation65 M0 使用相机。"; return
        }
        do {
            let renderer = try M0ProbeRenderer()
            self.renderer = renderer
            renderer.exposureAE = camera.exposureAE
            renderer.opticalSync = camera.opticalSync
            renderer.m4Telemetry = camera.m4Telemetry
            camera.m4Telemetry.update(["scenario": m4Scenario])
            camera.exposureAE.onNDRecommendation = { [weak self] needed in
                Task { @MainActor in self?.exposureNDRecommended = needed }
            }
            if let recovery = m3RecordingRecovery { m3Recorder = VideoRecorderCoordinator(camera: camera, renderer: renderer, recovery: recovery) }
            let producer = M0LutStressRunner(ring: renderer.ring)
            worker = producer
            let controller = camera.colorController
            controller.onBakeRequest = { [weak producer, weak controller] request in
                guard let controller else { return }
                producer?.bakeM4(request, controller: controller)
            }
            camera.onFrame = { [weak renderer] in renderer?.receive($0) }
            camera.onDrop = { [weak renderer] in renderer?.dropped($0) }
            camera.onAudio = { [weak renderer] in renderer?.receiveAudio($0) }
            status = "正在逐物理镜头探测 4K24/30/60、色彩与硬编能力…"
            let report = await camera.probe()
            capability = report
            guard let lens = report.lenses.first(where: {
                $0.position == "back" && $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue
            }) ?? report.lenses.first,
            let initial = DeviceTierPolicy.select(lens: lens, fps: fps) else {
                status = "未探测到可用的物理镜头 4K30 路由。"; return
            }
            lensID = lens.id
            tier = initial.tier
            opticalParams = OpticalControlParams.defaults(for: initial.tier)
            try await apply(initial)
        } catch { status = error.localizedDescription }
    }

    func prepareStep6Recipes() async -> Int { await worker?.prepareStep6() ?? -1 }
    func clearStep6Recipes(tier: CaptureTier) async { await worker?.clearStep6(tier: tier) }
    func sweepStep6Recipes(tier: CaptureTier) async -> StressTelemetry? {
        guard let worker, let renderer else { return nil }
        return await worker.sweepStep6(tier: tier) { phase in
            var controls = H65OpticalControls()
            controls.desharp = phase; controls.inverseLTM = 1 - phase
            controls.halation = 0.2 + phase * 0.6; controls.halationDamping = 8
            controls.vignette = phase * 0.5; controls.grainSigma = phase * 0.025
            controls.previewGrainCompensation = 1.35; controls.chromaOffsetScale = 1
            let thermal = ProcessInfo.processInfo.thermalState
            controls.seriousThermal1Tap = (thermal == .serious || thermal == .critical) ? 1 : 0
            renderer.updateOpticalControls(controls)
        }
    }

    func applyControls() async {
        guard let candidate, !isRunningAction else { return }
        busy = true
        defer { busy = false }
        opticalParams = OpticalControlParams.defaults(for: candidate.tier)
        do { try await apply(candidate) } catch { status = error.localizedDescription }
    }
    // Automated validation owns the run and supplies the full capture selection.
    // This deliberately bypasses the manual UI's isRunningAction admission guard.
    func applyM4QuickSelection(_ next: CaptureSelection) async throws {
        lensID = next.deviceID; fps = next.fps; tier = next.tier; forceTierBMock = next.forceTierBMock
        opticalParams = .defaults(for: next.tier)
        try await apply(next)
    }

    private func apply(_ next: CaptureSelection) async throws {
        guard let renderer, let worker else { return }
        ready = false
        await renderer.setSleeping(true)
        await camera.stop()
        await renderer.drain()
        try await renderer.configureDisplaySurface(displaySurfaceMode)
        if let selection {
            history.append(RouteEvidence(
                selection: selection,
                configuration: configuration,
                render: await renderer.snapshot(),
                stressRuns: stressRuns,
                gpuBenchmarks: gpuBenchmarks))
        }
        stressRuns = []
        gpuBenchmarks = []
        lastStress = nil
        lastBenchmark = nil
        let result = await worker.bake(tier: next.tier, strength: strength)
        guard result.published else {
            throw NSError(domain: "Halation65.LUT", code: result.status,
                          userInfo: [NSLocalizedDescriptionKey: "初始 LUT 烘焙或槽位发布失败"])
        }
        await renderer.configure(
            tier: next.tier,
            captureFPS: next.fps,
            workMode: workMode,
            debugViewMode: debugViewMode,
            diagnosticAuditsEnabled: diagnosticAuditsEnabled,
            opticalParams: opticalParams)
        configuration = try await camera.start(selection: next)
        let audioAudit = await camera.audioAudit()
        audioCaptureMode = audioAudit["audioMode"] == "pureCinema" ? "Pure Cinema · 内置单麦" : "静音录制 · videoOnly"
        await renderer.setSleeping(false)
        selection = next
        ready = true
        updateM4ColorControls()
        status = "正在采集：\(next.tier.rawValue) · 4K\(next.fps) · \(workMode.label)"
    }

    func syncOpticalControls() {
        renderer?.updateControlState(
            workMode: workMode,
            debugViewMode: debugViewMode,
            diagnosticAuditsEnabled: diagnosticAuditsEnabled,
            opticalParams: opticalParams)
    }

    func resetOpticalDefaults() {
        let activeTier = selection?.tier ?? tier
        opticalParams = OpticalControlParams.defaults(for: activeTier)
        syncOpticalControls()
    }

    func updateStrength() async {
        guard ready, !sweeping, !benchmarking else { return }
        updateM4ColorControls()
    }
    func updateM4ColorControls() {
        var controls = CameraColorControls()
        controls.ndCompensationStops = ndCompensationStops; controls.preserveAmbientWarmth = preserveAmbientWarmth
        controls.baseOpacity = baseLutOpacity; controls.lookOpacity = lookLutOpacity
        controls.whiteBalanceAB = strength; controls.whiteBalanceGM = whiteBalanceGM
        camera.colorController.setControls(controls)
    }

    func sweep() async {
        guard ready, !isRunningAction, let selection, let worker, let renderer else { return }
        sweeping = true
        camera.colorController.setAutomaticSuspended(true)
        status = "正在运行 10 秒 / 60Hz LUT 自动扫频（窗口精确计时）…"
        await renderer.beginWindow()
        var result = await worker.sweep(tier: selection.tier)
        let window = await renderer.endWindow()
        result.window = window
        result.renderBaseline = window.baselineSnapshot
        result.renderEnd = window.endSnapshot
        stressRuns.append(result)
        lastStress = result
        sweeping = false
        camera.colorController.setAutomaticSuspended(false)
        status = "压测完成：\(result.published) 次发布 · Bake P50 \(String(format: "%.3f", result.bakeMS.p50)) / P95 \(String(format: "%.3f", result.bakeMS.p95)) ms · 窗长 \(String(format: "%.2f", window.captureWindowSeconds))s"
        await updateStrength()
    }

    func runGpuBenchmark(
        mode: PipelineWorkMode,
        diagnosticsEnabled: Bool,
        durationSeconds: Int = 10,
        label: String
    ) async {
        guard ready, !isRunningAction, let selection, let renderer else { return }
        benchmarking = true
        let prevMode = workMode
        let prevDiag = diagnosticAuditsEnabled
        let prevView = debugViewMode
        workMode = mode
        diagnosticAuditsEnabled = diagnosticsEnabled
        if !diagnosticsEnabled && debugViewMode != .normal {
            debugViewMode = .normal
        }
        syncOpticalControls()
        status = "正在运行 \(label)（\(durationSeconds)s · 诊断\(diagnosticsEnabled ? "开" : "关")）…"
        await renderer.beginWindow()
        try? await Task.sleep(for: .seconds(durationSeconds))
        let window = await renderer.endWindow()
        workMode = prevMode
        diagnosticAuditsEnabled = prevDiag
        debugViewMode = prevView
        syncOpticalControls()
        let run = GpuBenchmarkRun(
            label: label,
            selection: selection,
            workMode: mode,
            diagnosticsEnabled: diagnosticsEnabled,
            seriousThermal1Tap: opticalParams.seriousThermal1Tap,
            calibration: opticalParams,
            thermalState: thermalStateString(ProcessInfo.processInfo.thermalState),
            window: window)
        gpuBenchmarks.append(run)
        lastBenchmark = run
        benchmarking = false
        let gpu = window.gpuTimings
        status = "\(label) 完成：Total P50 \(String(format: "%.3f", gpu.totalGpuMS.p50)) / P95 \(String(format: "%.3f", gpu.totalGpuMS.p95)) ms · Pass0 \(String(format: "%.3f", gpu.pass0MS.p50)) · Pass1 \(String(format: "%.3f", gpu.pass1MS.p50)) · NaN \(window.pyramidAudit.nanCount)"
    }

    func refreshTelemetry() async {
        await pollM4Recording()
        thermalState = thermalStateString(ProcessInfo.processInfo.thermalState)
        if let renderer { telemetry = await renderer.snapshot() }
    }

    func saveScreenshot() async {
        guard ready, !isRunningAction, let renderer, let selection else { return }
        busy = true
        defer { busy = false }
        let view = debugViewMode
        let samplingNote: String
        switch view {
        case .stripes10Bit:
            samplingNote = "nearest native luma texel; no linear interpolation; fract(Y_full*64); 1080x1920 PNG"
        case .normal:
            samplingNote = "Pass 2 1-Tap linear display output; 1080x1920 PNG"
        case .pyr0A:
            samplingNote = "Pass 0A 640x360 pyramid visualization (R=muY, G=mad4/4, B=hEnergy/4); 1080x1920 PNG"
        case .pyr0CHalation:
            samplingNote = "Pass 0C 160x90 wide halation heatmap; 1080x1920 PNG"
        case .nanOverlay:
            samplingNote = "NaN/Inf/Negative red overlay across Pyr0A/0B/0C and Preview1080p; 1080x1920 PNG"
        case .mockEncodeReadback:
            samplingNote = "Mock 4K encode Y/UV buffer readback (BT.709 video-range); 1080x1920 PNG"
        }
        do {
            let url = try await renderer.saveSnapshot(viewMode: view)
            screenshots.append(ScreenshotEvidence(
                filename: url.lastPathComponent,
                selection: selection,
                viewMode: view,
                sampling: samplingNote,
                timestamp: Date()))
            status = "已保存 \(url.lastPathComponent)"
        } catch { status = error.localizedDescription }
    }

    func exportReport() async {
        guard let renderer, let capability, let selection else { return }
        let current = RouteEvidence(
            selection: selection,
            configuration: configuration,
            render: await renderer.snapshot(),
            stressRuns: stressRuns,
            gpuBenchmarks: gpuBenchmarks)
        let screen = (UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive }
            as? UIWindowScene)?.screen
        let report = M0Batch2Report(
            deviceModel: hardwareModel(),
            iOSVersion: UIDevice.current.systemVersion,
            gitCommit: gitCommit,
            buildConfig: BuildConfigurationAudit(cxxOptimizationLevel: cxxOptimizationLevel, ltoMode: ltoMode),
            metalDevice: renderer.device.name,
            gpuFamily: appleGPUFamily(renderer.device),
            thermalState: thermalStateString(ProcessInfo.processInfo.thermalState),
            quadShuffleSelfTest: renderer.quadValidation.original,
            quadValidation: renderer.quadValidation,
            capability: capability,
            routes: Dictionary(uniqueKeysWithValues: capability.lenses.map { ($0.id, $0.supportedRoutes) }),
            edr: ["potentialHeadroom": Double(screen?.potentialEDRHeadroom ?? 1),
                  "currentHeadroom": Double(screen?.currentEDRHeadroom ?? 1)],
            currentCalibration: opticalParams,
            current: current,
            history: history,
            screenshots: screenshots)
        do {
            let url = try M0ReportStore.write(report, name: "m0_batch2_report.json")
            let quadStatus = report.quadValidation.passed ? "通过" : "失败"
            status = "已保存 M0Reports/\(url.lastPathComponent) · 2×2 验证\(quadStatus)"
        } catch { status = "导出失败：\(error.localizedDescription)" }
    }

    func exportBatch0() {
        guard let renderer else { return }
        let report = M0SmokeReport(
            deviceName: UIDevice.current.name,
            deviceModel: hardwareModel(),
            iOSVersion: UIDevice.current.systemVersion,
            gitCommit: gitCommit,
            metalDeviceName: renderer.device.name,
            gpuFamily: appleGPUFamily(renderer.device),
            colorCoreBakeOK: M0CheckColorCoreBake())
        do {
            _ = try M0ReportStore.write(report, name: "m0_batch0_smoke.json")
            status = "已保存 m0_batch0_smoke.json"
        } catch { status = error.localizedDescription }
    }
}
