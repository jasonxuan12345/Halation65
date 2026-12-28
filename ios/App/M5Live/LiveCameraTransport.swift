import AVFoundation
import CoreImage
import Photos
import Observation
import UIKit

private enum LutStillGrab: @unchecked Sendable {
    case s9(S9StillPhotoPendingExport)
    case preview(StillPhotoPendingExport)
}

@Observable @MainActor
final class LiveCameraTransport: CameraUITransport {
    let isDemo = false
    var renderer: M0ProbeRenderer?
    var status = "正在准备相机…"
    var previewIsLandscape = false
    var isPhotoMode = false
    var isNativePhotoPreview = false
    var preparing = true
    var permissionDenied = false
    var launchPlaceholderImage: UIImage?
    var hasRenderedFirstFrame = false
    var modalityTransitionSnapshot: UIImage?
    var isTransitioningModality = false
    @ObservationIgnored var onEvent: ((CameraUIEvent) -> Void)?
    @ObservationIgnored var requestShutter: (() -> Void)?
    @ObservationIgnored var lutResolver: (() -> (entries: [LUTEntry], directory: URL))?
    @ObservationIgnored let camera = CameraSessionManager()
    @ObservationIgnored let hardware = HardwareControlCoordinator()
    @ObservationIgnored private let idleTimer = IdleTimerCoordinator()
    @ObservationIgnored private lazy var power = CameraPowerController(queue: camera.exposureAE.controlQueue)
    @ObservationIgnored private var worker: M0LutStressRunner?
    @ObservationIgnored var recorder: VideoRecorderCoordinator?
    @ObservationIgnored private var recovery: PendingRecordingRecovery?
    @ObservationIgnored private var capability: CapabilityReport?
    @ObservationIgnored var selection: CaptureSelection?
    @ObservationIgnored private var sessionNegotiation: CameraTierNegotiation?
    @ObservationIgnored var preferences = CameraPreferences()
    @ObservationIgnored var grade = GradeSettings()
    @ObservationIgnored var exposure = ExposureSettings()
    @ObservationIgnored private var acceptedPreferences = CameraPreferences()
    @ObservationIgnored private var acceptedGrade = GradeSettings()
    @ObservationIgnored private var loadedLUTPair = ""
    @ObservationIgnored private var lastGradeError: String?
    @ObservationIgnored private var currentOptical = OpticalControlParams.defaults(for: .s)
    @ObservationIgnored var desiredLens = FocalLengthOption.demoWide
    @ObservationIgnored private var desiredBackLens = FocalLengthOption.demoWide
    @ObservationIgnored var acceptedLens = FocalLengthOption.demoWide
    @ObservationIgnored private var cameraPosition = CameraPosition.back
    @ObservationIgnored private var configurationRevision = 0
    @ObservationIgnored private var pendingReconfigure = false
    @ObservationIgnored private var previewOrientation = RecordingOrientation.portrait
    @ObservationIgnored var captureOrientation = RecordingOrientation.portrait
    @ObservationIgnored var active = true
    @ObservationIgnored var viewing = true
    @ObservationIgnored private var previewStreamSuspended = false
    @ObservationIgnored var ready = false
    @ObservationIgnored private var bootstrapped = false
    @ObservationIgnored var starting = false
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var comparing = false
    @ObservationIgnored private var dimSuppressed = false
    @ObservationIgnored private var recordingID: UUID?
    @ObservationIgnored private var handledIDs = Set<UUID>()
    @ObservationIgnored private var currentPolicy = EffectivePreviewPowerPolicy()
    @ObservationIgnored private var viewfinderRevision = 0
    @ObservationIgnored private var viewfinderTask: Task<Void, Never>?
    @ObservationIgnored var configurationTask: Task<Void, Never>?
    @ObservationIgnored private var modalityTask: Task<Void, Never>?
    @ObservationIgnored var gradeTask: Task<Void, Never>?
    @ObservationIgnored var exposureTask: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored var stopTask: Task<Void, Never>?
    @ObservationIgnored private var telemetryTask: Task<Void, Never>?
    @ObservationIgnored private var gradeRevision = 0
    @ObservationIgnored private var gradeWorkScheduled = false
    @ObservationIgnored private var lastHistogramTime = 0.0
    @ObservationIgnored private var lastThermal: MonitorThermalState?
    @ObservationIgnored private var lastDimmed = false
    @ObservationIgnored private var lastHardwarePoll = 0.0
    @ObservationIgnored private let livePhoto = LivePhotoRecorder()
    @ObservationIgnored private var stillPhotoPipeline: StillPhotoMetalPipeline?
    @ObservationIgnored private var captureCurrentWhiteBalance = false
    @ObservationIgnored var captureMode = CaptureMode.video
    @ObservationIgnored private var burstCaptureTask: Task<Void, Never>?
    @ObservationIgnored private var heavySubsystemsTask: Task<Void, Never>?
    @ObservationIgnored private var latestPhotoGeneration: UInt64 = 0
    @ObservationIgnored private var burstExportGeneration: UInt64 = 0
    @ObservationIgnored private var stillExportInFlight = 0
    private let stillExportLimit = 2
    @ObservationIgnored private var stillExportTask: Task<Void, Never>?
    @ObservationIgnored private var startupMonotonicT0: CFTimeInterval?
    @ObservationIgnored private var startupProbeSeconds: CFTimeInterval?
    @ObservationIgnored private var loggedStartupTiming = false
    @ObservationIgnored let exposureDiagnosticRunner = ExposureDiagnosticRunner()
    @ObservationIgnored var exposureDiagnosticRunning = false

    nonisolated private static var launchPlaceholderURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("live_launch_placeholder.jpg")
    }

    private static func loadLaunchPlaceholder() -> UIImage? {
        guard let data = try? Data(contentsOf: launchPlaceholderURL) else { return nil }
        return UIImage(data: data)
    }

    nonisolated private static func saveLaunchPlaceholder(_ image: UIImage) {
        guard let data = image.jpegData(compressionQuality: 0.7) else { return }
        try? data.write(to: launchPlaceholderURL, options: .atomic)
    }

    nonisolated private static func photoLibraryCanImport() -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    private static func stillSaveMessage(imported: Bool, savedLive: Bool) -> String {
        switch (imported, savedLive) {
        case (true, true): return L10n.tr("实况已保存到相册")
        case (true, false): return L10n.tr("已保存到相册")
        case (false, true): return L10n.tr("实况已保存到本机")
        case (false, false): return L10n.tr("已保存到本机")
        }
    }

    private var movies: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Movies", isDirectory: true)
    }
    var recording: Bool { recorder.map { $0.state != .idle } ?? false }

    func initialize() async {
        guard !bootstrapped else { return }
        bootstrapped = true
        onEvent?(.availability(false, "正在请求相机权限…"))
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            preparing = false; permissionDenied = true
            status = "请允许相机访问后，返回应用重试。"
            onEvent?(.availability(false, status)); return
        }
        launchPlaceholderImage = Self.loadLaunchPlaceholder()
        hasRenderedFirstFrame = false
        loggedStartupTiming = false
        startupProbeSeconds = nil
        startupMonotonicT0 = CACurrentMediaTime()
        do {
            status = "正在准备相机…"
            async let capabilityTask = camera.probe(useCache: true)
            let render = try M0ProbeRenderer(enableValidationHarness: false)
            render.exposureAE = camera.exposureAE
            render.opticalSync = camera.opticalSync
            render.m4Telemetry = camera.m4Telemetry
            render.retainedWarmMiredProvider = { [weak camera] in camera?.retainedWarmMired ?? 0.0 }
            camera.onRetainedWarmMiredChanged = { [weak render] warm in
                render?.currentRetainedWarmMired = Float(warm)
            }
            render.onFirstFrameRendered = { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.hasRenderedFirstFrame = true
                    self.logStartupTimingIfReady()
                    render.warmUpS9BurstPipelinesIfNeeded()
                }
            }
            worker = M0LutStressRunner(ring: render.ring)
            worker?.onBakedExposureMeta = { [exposureAE = camera.exposureAE] meta in
                exposureAE.setLutMeta(meta)
            }
            let controller = camera.colorController
            let producer = worker
            controller.onBakeRequest = { [weak producer, weak controller] request in
                guard let controller else { return }
                producer?.bakeM4(request, controller: controller)
            }
            render.onAwbGridSample = { [weak camera] grid, pts in camera?.submitAwbGrid(grid, pts: pts) }
            camera.onFrame = { [weak render] in render?.receive($0) }
            camera.onDrop = { [weak render] in render?.dropped($0) }
            let live = livePhoto
            camera.onAudio = { [weak render] sample in
                render?.receiveAudio(sample)
                live.appendAudio(sample)
            }
            camera.onSystemControlsOverlay = { [weak self] active in
                Task { @MainActor in self?.onEvent?(.systemOverlay(active)) }
            }
            camera.onExposureBiasChanged = { [weak self] value in
                Task { @MainActor in
                    guard let self, value.isFinite else { return }
                    self.exposure.bias = GradeSettings.clamp(value, to: -3...3, fallback: self.exposure.bias)
                    self.onEvent?(.exposureBiasChanged(self.exposure.bias))
                }
            }
            camera.onChromaTnrResetRequested = { [weak render] reason in
                render?.requestChromaTnrReset(reason: reason)
            }
            camera.onActiveStabilizationModeChanged = { [weak self] mode in
                Task { @MainActor in
                    self?.onEvent?(.activeStabilizationChanged(Self.stabilizationOption(from: mode)))
                }
            }
            camera.exposureAE.onNDRecommendation = { [weak self] needed in
                if needed { Task { @MainActor in self?.onEvent?(.message("高光较亮，建议使用外置 ND")) } }
            }
            render.installUIHistogramHandler { [weak self] counts in
                Task { @MainActor in
                    guard let self, ProcessInfo.processInfo.systemUptime - self.lastHistogramTime >= 0.25 else { return }
                    self.lastHistogramTime = ProcessInfo.processInfo.systemUptime
                    let maximum = max(1, counts.max() ?? 1)
                    self.onEvent?(.histogram(counts.map { Double($0) / Double(maximum) }))
                }
            }
            render.livePhotoSink = livePhoto
            renderer = render
            bootstrapHeavySubsystems(renderer: render)
            Task {
                if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
                    _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                }
            }
            hardware.onShutter = { [weak self] _ in self?.requestShutter?() }
            hardware.onWake = { [weak self] in self?.submit(.wake) }
            let report = await capabilityTask
            if let t0 = startupMonotonicT0 {
                startupProbeSeconds = CACurrentMediaTime() - t0
            }
            logStartupTimingIfReady()
            guard report.meetsProductionTierBaseline, LiveProductionHardwareGate.meetsMinimumMetalGPU else {
                preparing = false
                status = "需要 iPhone 13 (A15) 或更新机型才能使用 Halation65 相机。"
                onEvent?(.availability(false, status))
                onEvent?(.failure(status))
                return
            }
            capability = report
            preparing = false
            let motion = MotionTelemetryService.shared
            captureOrientation = motion.currentPhysicalOrientation
            onEvent?(.deviceOrientation(DevicePhysicalOrientation(recording: captureOrientation)))
            motion.onPhysicalOrientationChanged = { [weak self] value in
                Task { @MainActor in self?.physicalCaptureOrientationChanged(value) }
            }
            enqueueConfiguration()
            telemetryTask = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.tick()
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
            }
        } catch {
            preparing = false; status = error.localizedDescription
            onEvent?(.availability(false, status)); onEvent?(.failure(status))
        }
    }

    func submit(_ command: CameraUICommand) {
        switch command {
        case .configure(let value):
            guard !recording, !starting else { return }
            var previous = preferences
            if previous.awbWarmMode != value.awbWarmMode {
                camera.setCinemaAWBWarmProfile(cinemaAWBProfile(from: value.awbWarmMode))
            }
            if previous.stabilizationMode != value.stabilizationMode {
                camera.setStabilizationTier(Self.s9Tier(from: value.stabilizationMode))
            }
            preferences = value
            previous.livePhoto = false
            var incoming = value
            incoming.livePhoto = false
            var previousForSession = previous
            let incomingForSession = incoming
            previousForSession.awbWarmMode = incomingForSession.awbWarmMode
            previousForSession.stabilizationMode = incomingForSession.stabilizationMode
            previousForSession.grid = incomingForSession.grid
            previousForSession.histogram = incomingForSession.histogram
            previousForSession.exposureOverlay = incomingForSession.exposureOverlay
            previousForSession.haptics = incomingForSession.haptics
            previousForSession.tripodDimming = incomingForSession.tripodDimming
            previousForSession.frontCameraMirror = incomingForSession.frontCameraMirror
            previousForSession.zebra = incomingForSession.zebra
            previousForSession.focusPeaking = incomingForSession.focusPeaking
            previousForSession.appIcon = incomingForSession.appIcon
            previousForSession.aspect = incomingForSession.aspect
            if previousForSession != incomingForSession {
                if capability != nil { enqueueConfiguration() }
            } else {
                syncLivePhotoState()
            }
        case .applyGrade(let value):
            guard !recording, !starting else { return }
            let previous = grade
            if value.autoWhiteBalance { captureCurrentWhiteBalance = false }
            else if !value.autoWhiteBalance,
                    value.temperature != previous.temperature || value.tint != previous.tint {
                captureCurrentWhiteBalance = false
            }
            let wasStandard = LiveCapturePolicy.isStandardNaturalColor(grade: grade)
            let gradeCoreMatches = previous.baseID == value.baseID && previous.lookID == value.lookID
                && previous.baseStrength == value.baseStrength && previous.lookStrength == value.lookStrength
                && previous.temperature == value.temperature && previous.tint == value.tint
                && previous.autoWhiteBalance == value.autoWhiteBalance
            let opticalOnly = gradeCoreMatches && (
                previous.deSharpen != value.deSharpen || previous.microContrast != value.microContrast
                || previous.vignette != value.vignette || previous.halation != value.halation
                || previous.mist != value.mist || previous.grain != value.grain
                || previous.diffusionType != value.diffusionType
                || previous.diffusionGrade != value.diffusionGrade
                || previous.legacyMistOverride != value.legacyMistOverride
                || previous.gndEV != value.gndEV
                || previous.gndCenterX != value.gndCenterX
                || previous.gndCenterY != value.gndCenterY
                || previous.gndAngleDeg != value.gndAngleDeg
                || previous.gndWidth != value.gndWidth
                || previous.gndFlipped != value.gndFlipped
                || previous.lensID != value.lensID
                || previous.lensStrength != value.lensStrength)
            if ready && active && opticalOnly, let selection {
                grade = value
                let optical = opticalParams(for: value, tier: captureMode == .photo ? .s : selection.tier)
                currentOptical = optical
                renderer?.updateControlState(workMode: .idle1080p, debugViewMode: .normal,
                                             diagnosticAuditsEnabled: false, opticalParams: optical)
                return
            }
            grade = value
            if wasStandard != LiveCapturePolicy.isStandardNaturalColor(grade: value), capability != nil { enqueueConfiguration() }
            enqueueGrade()
        case .lockWhiteBalance(let value):
            guard !recording, !starting else { return }
            captureCurrentWhiteBalance = true
            grade = value
            enqueueGrade()
        case .setExposure(let value):
            guard !recording, !starting else { return }
            exposure = value
            enqueueExposure()
        case .selectLens(let value):
            guard !recording, !starting else { return }
            if cameraPosition == .back { desiredBackLens = value }
            desiredLens = value; enqueueConfiguration()
        case .setCameraPosition(let position):
            guard !recording, !starting else { return }
            guard position != cameraPosition else { return }
            if position == .back {
                cameraPosition = .back
                desiredLens = desiredBackLens
            } else {
                if desiredLens.kind != .front { desiredBackLens = desiredLens }
                cameraPosition = .front
                desiredLens = .demoFront
            }
            enqueueConfiguration()
        case .focus(let point):
            guard ready, viewing, !starting else { return }
            power.touch()
            let isFront = cameraPosition == .front
            let effective = LiveCapturePolicy.effectiveOrientation(previewOrientation, isFront: isFront)
            let naturalAspect: Double? = captureMode == .photo
                ? (previewIsLandscape
                    ? (isNativePhotoPreview ? 4.0 / 3 : 3.0 / 2)
                    : (isNativePhotoPreview ? 3.0 / 4 : 2.0 / 3))
                : nil
            let mapped: FocusPoint
            if preferences.aspect == .xpan, !previewIsLandscape,
               captureOrientation == .landscapeLeft || captureOrientation == .landscapeRight {
                let crop = 2.39 * (naturalAspect ?? 9.0 / 16.0)
                let adjusted = FocusPoint(x: 0.5 + (point.x - 0.5) / crop, y: point.y)
                mapped = LiveCapturePolicy.focusPoint(
                    adjusted, orientation: effective, xpan: false,
                    mirrored: isFront, naturalAspect: naturalAspect)
            } else {
                mapped = LiveCapturePolicy.focusPoint(
                    point, orientation: effective, xpan: preferences.aspect == .xpan,
                    mirrored: isFront, naturalAspect: naturalAspect)
            }
            Task { do { try await camera.focusUI(mapped) } catch { onEvent?(.failure(error.localizedDescription)) } }
        case .startRecording: start()
        case .stopRecording: stop(reason: "user")
        case .setComparing(let value):
            guard !recording, !starting else { return }
            comparing = value; enqueueGrade()
        case .setViewfinderActive(let value, let pauseCaptureStream):
            viewing = value
            hardware.setEnabled(value && ready && active)
            camera.setCameraControlsEnabled(value && ready && active && !recording)
            guard !recording, !starting else { break }
            viewfinderRevision += 1
            let revision = viewfinderRevision
            viewfinderTask?.cancel()
            if value {
                power.touch()
                guard ready, active else { break }
                viewfinderTask = Task { [weak self] in
                    guard let self else { return }
                    guard revision == self.viewfinderRevision, !Task.isCancelled else { return }
                    await self.camera.setPreviewDeliverySuspended(false)
                    guard revision == self.viewfinderRevision, !Task.isCancelled else { return }
                    self.previewStreamSuspended = false
                    await self.renderer?.setSleeping(false)
                }
            } else if ready, active {
                viewfinderTask = Task { [weak self] in
                    guard let self else { return }
                    guard revision == self.viewfinderRevision, !Task.isCancelled else { return }
                    await self.renderer?.setSleeping(true)
                    guard revision == self.viewfinderRevision, !Task.isCancelled else { return }
                    if pauseCaptureStream, self.camera.session.isRunning {
                        await self.camera.setPreviewDeliverySuspended(true)
                        guard revision == self.viewfinderRevision, !Task.isCancelled else {
                            if self.viewing {
                                await self.camera.setPreviewDeliverySuspended(false)
                                self.previewStreamSuspended = false
                                await self.renderer?.setSleeping(false)
                            }
                            return
                        }
                        self.previewStreamSuspended = true
                    }
                }
            }
            syncLivePhotoState()
        case .sceneActive(let value): sceneChanged(value)
        case .wake:
            power.touch(); hardware.dimmed = false
            onEvent?(.dimmed(false))
        case .suppressDimming:
            dimSuppressed = true; power.touch(); hardware.dimmed = false
            onEvent?(.dimmed(false))
        case .capturePhoto(let generation):
            captureStill(generation: generation)
        case .beginBurstCapture:
            Task {
                do {
                    try await camera.beginBurstCaptureLock()
                    startBurstCaptureLoop()
                } catch {
                    onEvent?(.failure(error.localizedDescription))
                }
            }
        case .endBurstCapture:
            burstCaptureTask?.cancel()
            burstCaptureTask = nil
            Task { await camera.endBurstCaptureLock() }
        case .startExposureDiagnostic:
            guard exposureDiagnosticCanStart(), !exposureDiagnosticRunning else { return }
            exposureDiagnosticRunning = true
            exposureDiagnosticRunner.bind(self)
            exposureDiagnosticRunner.start()
        case .cancelExposureDiagnostic:
            exposureDiagnosticRunner.cancel()
        case .setCaptureMode(let mode):
            guard !recording, !starting else { return }
            let previousMode = captureMode
            captureMode = mode
            isPhotoMode = mode == .photo
            isNativePhotoPreview = mode == .photo && usesNativePhotoOutput()
            syncLivePhotoState()
            guard capability != nil else { return }
            if let selection, let (route, _) = try? selectedRoute(),
               route == selection,
               camera.systemVideoHDREnabled == (sessionNegotiation?.enableSystemVideoHDR == true) {
                Task { await self.syncCaptureModality() }
                return
            }
            if previousMode != mode, selection != nil {
                modalityTransitionSnapshot = renderer?.captureLightweightSnapshot()
                isTransitioningModality = modalityTransitionSnapshot != nil
            }
            enqueueConfiguration()
        }
    }

    func retryConfiguration() {
        if capability != nil { enqueueConfiguration() }
        else { bootstrapped = false; Task { await initialize() } }
    }

    func orientationChanged(_ value: UIInterfaceOrientation) {
        let next: RecordingOrientation
        switch value {
        case .landscapeLeft: next = .landscapeLeft
        case .landscapeRight: next = .landscapeRight
        case .portraitUpsideDown: next = .portraitUpsideDown
        default: next = .portrait
        }
        previewIsLandscape = value.isLandscape
        guard next != previewOrientation else { return }
        previewOrientation = next
        if !recording && !starting { updateMonitor(); syncLivePhotoState() }
    }

    private func physicalCaptureOrientationChanged(_ value: RecordingOrientation) {
        onEvent?(.deviceOrientation(DevicePhysicalOrientation(recording: value)))
        guard value != captureOrientation else { return }
        captureOrientation = value
        if !recording && !starting { syncLivePhotoState() }
    }

    private func tierRequest(resolution: CaptureResolution, fps: Int) -> CameraTierRequest {
        CameraTierRequest(
            isStandardNaturalColor: LiveCapturePolicy.isStandardNaturalColor(grade: grade),
            proAppleLogEnabled: preferences.captureColor == .appleLog,
            resolution: resolution, fps: fps, forceTierBMock: false)
    }

    private func usesNativePhotoOutput() -> Bool {
        LiveCapturePolicy.isStandardNaturalColor(grade: grade)
    }

    private func resolveNegotiatedRoute(_ route: CaptureSelection, fps: Int, resolution: CaptureResolution) -> (route: CaptureSelection, negotiation: CameraTierNegotiation?) {
        guard let lens = capability?.lenses.first(where: { $0.id == route.deviceID }) else { return (route, nil) }
        let request = tierRequest(resolution: resolution, fps: fps)
        let negotiation = CameraTierNegotiator.negotiate(lens: lens, request: request)
        let adopts = request.isStandardNaturalColor || request.proAppleLogEnabled || preferences.captureColor != .standard
        if adopts, let negotiation { return (negotiation.selection, negotiation) }
        return (route, nil)
    }

    private func captureTierNeedsSessionUpdate() -> Bool {
        guard let selection, let lens = capability?.lenses.first(where: { $0.id == selection.deviceID }) else { return false }
        let request = tierRequest(resolution: selection.resolution, fps: selection.fps)
        let next = CameraTierNegotiator.negotiate(lens: lens, request: request)
        let adopts = request.isStandardNaturalColor || request.proAppleLogEnabled || preferences.captureColor != .standard
        let nextHDR = adopts && next?.enableSystemVideoHDR == true
        let nextBypass = adopts && next?.bypassLUT == true
        if nextHDR != camera.systemVideoHDREnabled { return true }
        if nextBypass != (sessionNegotiation?.bypassLUT == true) { return true }
        if adopts, let picked = next?.selection, picked != selection { return true }
        let target = LiveCapturePolicy.streamTarget(captureMode: captureMode, grade: grade, preferences: preferences)
        if selection.fps != target.fps || selection.resolution != target.resolution { return true }
        return false
    }

    private func selectedRoute() throws -> (route: CaptureSelection, lens: FocalLengthOption) {
        guard let capability else { throw UIDataError.invalid("相机尚未准备完成。") }
        let tier = LiveCapturePolicy.requestedCaptureTier(preferences: preferences)
        let requests = LiveCapturePolicy.captureRouteAttempts(captureMode: captureMode, grade: grade,
                                                              preferences: preferences, requestedTier: tier,
                                                              front: cameraPosition == .front)
        if cameraPosition == .front {
            for (fps, res, requested) in requests {
                guard let route = LiveFocalLengthPolicy.route(kind: .front, lenses: capability.lenses,
                    fps: fps, tier: requested, resolution: res) else { continue }
                let resolved = resolveNegotiatedRoute(route, fps: fps, resolution: res)
                let effective = resolved.route
                let options = LiveFocalLengthPolicy.options(lenses: capability.lenses, fps: effective.fps,
                    tier: effective.tier, resolution: effective.resolution, position: "front")
                if let selected = options.first {
                    sessionNegotiation = resolved.negotiation
                    return (effective, selected)
                }
            }
            throw UIDataError.invalid("前置摄像头没有可用的拍摄档位。")
        }
        let kinds: [LensKind] = desiredLens.kind == .wide ? [.wide] : [desiredLens.kind, .wide]
        for (fps, res, requested) in requests {
            for kind in kinds {
                guard let route = LiveFocalLengthPolicy.route(kind: kind, lenses: capability.lenses,
                    fps: fps, tier: requested, resolution: res) else { continue }
                let resolved = resolveNegotiatedRoute(route, fps: fps, resolution: res)
                let effective = resolved.route
                let options = LiveFocalLengthPolicy.options(lenses: capability.lenses, fps: effective.fps,
                                                            tier: effective.tier, resolution: effective.resolution)
                let selected = options.first { $0.id == desiredLens.id && $0.kind == kind }
                    ?? options.first { $0.kind == kind && $0.zoomFactor == 1 }
                if let selected {
                    sessionNegotiation = resolved.negotiation
                    return (effective, selected)
                }
            }
        }
        throw UIDataError.invalid("该镜头没有可用的拍摄档位。")
    }

    func enqueueConfiguration() {
        guard capability != nil else { return }
        guard !recording, !starting, stopTask == nil else {
            pendingReconfigure = true
            return
        }
        pendingReconfigure = false
        configurationRevision += 1
        ready = false; preparing = true; status = "正在配置相机…"; onEvent?(.availability(false, status))
        syncLivePhotoState()
        let previous = configurationTask
        configurationTask = Task { [weak self] in
            await previous?.value
            guard let self, self.active else { return }
            await self.configure()
        }
    }

    private func flushPendingConfiguration() {
        guard pendingReconfigure, active, !recording, !starting, stopTask == nil else { return }
        enqueueConfiguration()
    }

    private func cinemaAWBProfile(from mode: AWBWarmMode) -> CinemaAWBWarmProfile {
        switch mode {
        case .standard: return .standard
        case .warm: return .warm
        case .cool: return .cool
        }
    }

    private static func s9Tier(from option: VideoStabilizationModeOption) -> S9StabilizationTier {
        switch option {
        case .off: return .off
        case .standard: return .standard
        case .active: return .active
        }
    }

    private static func stabilizationOption(from mode: AVCaptureVideoStabilizationMode) -> VideoStabilizationModeOption {
        switch mode {
        case .off: return .off
        case .standard: return .standard
        default: return .active
        }
    }

    private func configure() async {
        guard let renderer, let worker, active else { return }
        let revision = configurationRevision
        do {
            camera.setStandardNaturalColor(LiveCapturePolicy.isStandardNaturalColor(grade: grade))
            camera.setCinemaAWBWarmProfile(cinemaAWBProfile(from: preferences.awbWarmMode))
            camera.setCinemaAWBEnabled(preferences.cinemaAWB)
            camera.setStabilizationTier(Self.s9Tier(from: preferences.stabilizationMode))
            camera.exposureAE.setFacePriorityEnabled(preferences.facePriorityAE)
            camera.exposureAE.setMainsFrequency(preferences.mainsFrequency == 50 ? .hz50 : .hz60)
            let (route, selectedLens) = try selectedRoute()
            let enableSystemVideoHDR = sessionNegotiation?.enableSystemVideoHDR == true
            let changed = route != selection
            if changed {
                await renderer.setSleeping(true)
                await camera.stop()
                await renderer.drain()
                _ = await worker.bake(tier: route.tier, strength: 0)
                await renderer.configure(tier: route.tier, captureFPS: route.fps, workMode: .idle1080p,
                                         debugViewMode: .normal, diagnosticAuditsEnabled: false,
                                         opticalParams: .defaults(for: route.tier))
            }
            guard active else { return }
            if changed || !camera.session.isRunning {
                _ = try await camera.start(selection: route,
                    audioEnabled: preferences.microphone != "静音" && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                    enableSystemVideoHDR: enableSystemVideoHDR)
            } else if enableSystemVideoHDR != camera.systemVideoHDREnabled {
                try await camera.setSystemVideoHDREnabled(enableSystemVideoHDR)
            } else {
                try await camera.configureAudioCapture(enabled:
                    preferences.microphone != "静音" && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
            }
            let useNativePhoto = usesNativePhotoOutput()
            let photoModality = captureMode == .photo
            renderer.setS9BurstCaptureEnabled(photoModality && !useNativePhoto)
            if captureMode == .photo {
                if !changed { await renderer.setSleeping(true) }
                try await camera.switchCaptureModality(.photo, useNativePhotoOutput: useNativePhoto)
                renderer.setPhotoPreviewP3(useNativePhoto)
            } else if camera.captureModality != .video {
                if !changed { await renderer.setSleeping(true) }
                try await camera.switchCaptureModality(.video)
                renderer.setPhotoPreviewP3(false)
            }
            if selectedLens != acceptedLens { try await camera.resetUIFocus() }
            try await camera.zoomUI(selectedLens.zoomFactor)
            selection = route
            acceptedLens = selectedLens
            guard revision == configurationRevision else { return }
            desiredLens = selectedLens
            if cameraPosition == .back, captureMode != .photo {
                preferences.frameRate = route.fps
                preferences.captureColor = route.tier == .s ? .appleLog : route.tier == .a ? .hlg : .standard
                if preferences.codec == .proRes { preferences.codec = .hevc10 }
                if !["内置立体声", "内置单声道", "静音"].contains(preferences.microphone) { preferences.microphone = "内置立体声" }
                preferences.zebra = false; preferences.focusPeaking = false
                desiredBackLens = selectedLens
            }
            acceptedPreferences = preferences
            isPhotoMode = captureMode == .photo
            isNativePhotoPreview = captureMode == .photo && useNativePhoto
            updateMonitor()
            let modalityFrameBaseline = isTransitioningModality
                ? await renderer.displaySnapshot().presentedFrames : 0
            await renderer.setSleeping(false)
            try await camera.configureUIExposure(exposure)
            ready = true; preparing = false; status = "相机已就绪"
            if isTransitioningModality {
                await finishModalityTransition(since: modalityFrameBaseline)
            }
            publishCapabilities(route)
            onEvent?(.preferencesApplied(preferences, lens: selectedLens))
            onEvent?(.availability(true, status))
            syncLivePhotoState()
            enqueueGrade()
        } catch {
            guard revision == configurationRevision else { return }
            if selection != nil { preferences = acceptedPreferences }
            desiredLens = acceptedLens
            onEvent?(.preferencesApplied(preferences, lens: acceptedLens))
            isTransitioningModality = false; modalityTransitionSnapshot = nil
            status = error.localizedDescription; preparing = false
            ready = false; onEvent?(.availability(false, status)); onEvent?(.failure(status))
            syncLivePhotoState()
        }
    }

    private func publishCapabilities(_ route: CaptureSelection) {
        guard let capability, let lens = capability.lenses.first(where: { $0.id == route.deviceID }) else { return }
        var values = CameraUICapabilities()
        values.resolutions = []
        for res in CaptureResolution.allCases {
            let available = [24, 30, 60].contains { DeviceTierPolicy.select(lens: lens, fps: $0, resolution: res) != nil }
            if available { values.resolutions.append(res.rawValue) }
        }
        values.frameRates = [24, 30, 60].filter { DeviceTierPolicy.select(lens: lens, fps: $0, resolution: route.resolution) != nil }
        values.captureColors = [CaptureTier.s, .a].compactMap { tier in
            guard DeviceTierPolicy.select(lens: lens, fps: route.fps, requested: tier, resolution: route.resolution) != nil else { return nil }
            return tier == .s ? .appleLog : .hlg
        }
        values.supportsFrontCamera = capability.lenses.contains { $0.position == "front" && !$0.isVirtual }
        values.lenses = LiveFocalLengthPolicy.options(lenses: capability.lenses, fps: route.fps,
                                                     tier: route.tier, resolution: route.resolution,
                                                     position: cameraPosition.rawValue)
        values.codecs = [.hevc10]
        values.microphones = ["内置立体声", "静音"]
        values.advancedMonitoring = false
        onEvent?(.capabilities(values))
    }

    func enqueueGrade() {
        gradeRevision += 1
        guard !gradeWorkScheduled else { return }
        gradeWorkScheduled = true
        gradeTask = Task { [weak self] in
            guard let self else { return }
            defer { self.gradeWorkScheduled = false }
            while self.ready && !self.recording && self.active {
                let revision = self.gradeRevision
                await self.applyGrade(revision: revision)
                if revision == self.gradeRevision { break }
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
        }
    }

    private func opticalParams(for value: GradeSettings, tier: CaptureTier) -> OpticalControlParams {
        var optical = OpticalControlParams.defaults(for: tier)
        optical.desharpStrength = comparing ? 0 : Float(value.deSharpen)
        optical.invLtmStrength = comparing ? 0 : Float(value.microContrast)
        optical.vignetteStrength = comparing ? 0 : Float(value.vignette)
        optical.halationStrength = comparing ? 0 : Float(value.halation)
        optical.mistStrength = comparing ? 0 : Float(value.mist)
        optical.halationDampRate = 4.2
        optical.grainSigma = comparing ? 0 : Float(value.grain * 0.060)
        optical.seriousThermal1Tap = currentPolicy.serious1Tap
        optical.opticalFilter = comparing ? .off : opticalFilterState(for: value)
        optical.lensOptics = comparing ? .off : lensOpticsState(for: value)
        return optical
    }

    private func lensOpticsState(for value: GradeSettings) -> LensOpticsState {
        let profile = OpticalLensProfile.resolved(value.lensID)
        let kind: OpticalLensKind
        switch profile {
        case .none: return .off
        case .noct50: kind = .noct50
        case .classic35: kind = .classic35
        case .anamorphic40: kind = .anamorphic40
        case .helios58: kind = .helios58
        }
        return LensOpticsState(
            kind: kind,
            strength: Float(value.lensStrength),
            apertureFStop: Float(profile.apertureFStop(for: value.lensStrength)))
    }

    private func opticalFilterState(for value: GradeSettings) -> OpticalFilterState {
        let kind: OpticalDiffusionKind
        switch value.diffusionType {
        case .off: kind = .off
        case .blackMist: kind = .blackMist
        case .whiteMist: kind = .whiteMist
        case .pearlescent: kind = .pearlescent
        }
        return OpticalFilterState(
            diffusionKind: kind,
            diffusionStrength: Float(value.resolvedDiffusionStrength),
            gndStops: Float(value.gndEV),
            gndCenterX: Float(value.gndCenterX),
            gndCenterY: Float(value.gndCenterY),
            gndAngleDeg: Float(value.gndAngleDeg),
            gndWidth: Float(value.gndWidth),
            gndFlipped: value.gndFlipped)
    }

    private func applyGrade(revision: Int) async {
        guard let worker, let selection, let library = lutResolver?() else { return }
        if captureTierNeedsSessionUpdate() {
            enqueueConfiguration()
            return
        }
        let wanted = grade
        do {
            let baseEnabled = wanted.baseID != LUTEntry.noneID
            let lookEnabled = wanted.lookID != LUTEntry.noneID
            guard let base = baseEnabled
                    ? library.entries.first(where: { $0.id == wanted.baseID })
                    : LUTEntry.builtIns.first(where: { $0.id == "lumix-standard" }),
                  let look = lookEnabled
                    ? library.entries.first(where: { $0.id == wanted.lookID })
                    : LUTEntry.builtIns.first(where: { $0.id == "lumix-standard" }) else {
                throw UIDataError.invalid("找不到预设使用的 LUT，请重新选择。")
            }
            let pair = base.id + "/" + look.id
            if pair != loadedLUTPair {
                camera.colorController.setAutomaticSuspended(true)
                let result = await worker.loadUILUTs(base: base, look: look, directory: library.directory)
                camera.colorController.setAutomaticSuspended(false)
                guard result == 0 else { throw UIDataError.invalid("LUT 无法载入色彩引擎（\(result)），已保留上一次有效设置。") }
                loadedLUTPair = pair
            }
            guard revision == gradeRevision, !Task.isCancelled else { return }
            let isStandard = LiveCapturePolicy.isStandardNaturalColor(grade: wanted)
            camera.setStandardNaturalColor(isStandard)
            isNativePhotoPreview = captureMode == .photo && isStandard
            let captureWB = captureCurrentWhiteBalance
            captureCurrentWhiteBalance = false
            let applied = try await camera.configureUIWhiteBalance(wanted, captureCurrent: captureWB)
            // A newer texture edit may arrive during the hardware await. Merge
            // only WB fields, and never replace a newer user WB edit or AWB toggle.
            if !grade.autoWhiteBalance {
                // Merge each unchanged axis independently: a temperature edit
                // during lock still needs the captured hardware tint, and vice versa.
                if grade.temperature == wanted.temperature { grade.temperature = applied.temperature }
                if grade.tint == wanted.tint { grade.tint = applied.tint }
                onEvent?(.whiteBalanceLocked(temperature: grade.temperature, tint: grade.tint))
            }
            guard revision == gradeRevision, !Task.isCancelled else { return }
            let bypassLUT = sessionNegotiation?.bypassLUT == true || isStandard
            let s9LutActive = !comparing && !bypassLUT && (baseEnabled || lookEnabled)
            var controls = CameraColorControls()
            controls.baseOpacity = comparing || bypassLUT || !baseEnabled ? 0 : Float(wanted.baseStrength)
            controls.lookOpacity = comparing || bypassLUT || !lookEnabled ? 0 : Float(wanted.lookStrength)
            controls.neutralRec709 = comparing
            controls.naturalSDR = !comparing && (bypassLUT || controls.baseOpacity <= 0 && controls.lookOpacity <= 0)
            controls.standardDisplayHLG = !comparing && isStandard
            controls.pureLutOnly = !comparing
            controls.freezeIlluminant = !wanted.autoWhiteBalance
            if s9LutActive { controls.preserveAmbientWarmth = true }
            camera.colorController.setStaticReadOnlyLut(s9LutActive)
            camera.colorController.setControls(controls)
            camera.exposureAE.setLutMounted(s9LutActive && (wanted.baseStrength > 0 || wanted.lookStrength > 0))
            let optical = opticalParams(for: wanted, tier: captureMode == .photo ? .s : selection.tier)
            currentOptical = optical
            renderer?.setS9RealtimeVLogLutEnabled(s9LutActive)
            renderer?.updateControlState(workMode: .idle1080p, debugViewMode: .normal,
                                         diagnosticAuditsEnabled: false, opticalParams: optical)
            guard await worker.awaitUIPublication(controller: camera.colorController, controlQueue: camera.exposureAE.controlQueue) else {
                throw UIDataError.invalid("调色纹理尚未就绪，请重新选择预设后重试。")
            }
            guard revision == gradeRevision, !Task.isCancelled else { return }
            acceptedGrade = applied; lastGradeError = nil
        } catch {
            guard revision == gradeRevision, !Task.isCancelled else { return }
            lastGradeError = error.localizedDescription
            grade = acceptedGrade
            onEvent?(.gradeRestored(acceptedGrade)); onEvent?(.failure(error.localizedDescription))
        }
    }

    func enqueueExposure() {
        let previous = exposureTask
        previous?.cancel()
        exposureTask = Task { [weak self] in
            await previous?.value
            do { try await Task.sleep(for: .milliseconds(70)); try Task.checkCancellation() } catch { return }
            // A start awaits this task before locking controls. Let an edit
            // already queued before shutter press finish its debounce/apply.
            guard let self, self.ready, !self.recording else { return }
            do { try await self.camera.configureUIExposure(self.exposure) }
            catch { self.onEvent?(.failure(error.localizedDescription)) }
        }
    }

    private func updateMonitor() {
        let isFront = cameraPosition == .front
        let pass0Crop: SIMD4<Float> = preferences.aspect == .xpan
            ? S9CameraAspect.xpan65x24.cropRectUV
            : SIMD4<Float>(0, 0, 1, 1)
        renderer?.setPass0CropRectUV(pass0Crop)
        renderer?.setMonitorControls(
            cinema: false,
            rotation: LiveCapturePolicy.orientationRotation(previewOrientation, isFront: isFront, mirrored: isFront),
            aspect: nil)
    }

    private func syncLivePhotoState() {
        let isFront = cameraPosition == .front
        let effective = LiveCapturePolicy.effectiveOrientation(captureOrientation, isFront: isFront)
        let captureMirrored = isFront && preferences.frontCameraMirror
        let on = captureMode == .photo && preferences.livePhoto && ready && active && viewing && !recording && !starting
        livePhoto.setActive(on, fps: selection?.fps ?? 24, audioEnabled: preferences.microphone != "静音",
                            xpan: preferences.aspect == .xpan, orientation: effective, mirrored: captureMirrored,
                            photo4x3: captureMode == .photo)
        renderer?.setLivePhotoEnabled(on)
    }

    private func syncCaptureModality() async {
        let previous = modalityTask
        modalityTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await self.configurationTask?.value
            let photo = self.captureMode == .photo
            let useNativePhoto = self.usesNativePhotoOutput()
            self.isPhotoMode = photo
            self.isNativePhotoPreview = photo && useNativePhoto
            self.modalityTransitionSnapshot = self.renderer?.captureLightweightSnapshot()
            self.isTransitioningModality = true
            await self.renderer?.setSleeping(true)
            do {
                try await self.camera.switchCaptureModality(photo ? .photo : .video,
                                                            useNativePhotoOutput: photo && useNativePhoto)
                self.renderer?.setPhotoPreviewP3(photo && useNativePhoto)
                self.renderer?.setS9BurstCaptureEnabled(photo && !useNativePhoto)
                self.updateMonitor()
                self.syncLivePhotoState()
                self.enqueueGrade()
            } catch {
                let actualPhoto = self.camera.captureModality == .photo
                self.captureMode = actualPhoto ? .photo : .video
                self.isPhotoMode = actualPhoto
                self.isNativePhotoPreview = actualPhoto && self.usesNativePhotoOutput()
                self.renderer?.setPhotoPreviewP3(actualPhoto && self.usesNativePhotoOutput())
                self.syncLivePhotoState()
                self.onEvent?(.failure(error.localizedDescription))
            }
            let modalityFrameBaseline = await self.renderer?.displaySnapshot().presentedFrames ?? 0
            await self.renderer?.setSleeping(false)
            await self.finishModalityTransition(since: modalityFrameBaseline)
        }
        await modalityTask?.value
    }

    private func finishModalityTransition(since baseline: Int) async {
        let deadline = CACurrentMediaTime() + 0.9
        while CACurrentMediaTime() < deadline {
            let frames = await renderer?.displaySnapshot().presentedFrames ?? (baseline + 1)
            if frames > baseline { break }
            do { try await Task.sleep(for: .milliseconds(16)) } catch { break }
        }
        isTransitioningModality = false
        do { try await Task.sleep(for: .milliseconds(120)) } catch { }
        modalityTransitionSnapshot = nil
    }

    private func logStartupTimingIfReady() {
        guard !loggedStartupTiming,
              hasRenderedFirstFrame,
              let t0 = startupMonotonicT0,
              let probe = startupProbeSeconds else { return }
        loggedStartupTiming = true
        let firstFrame = CACurrentMediaTime() - t0
        print("H65 startup probe=\(String(format: "%.3f", probe))s firstFrame=\(String(format: "%.3f", firstFrame))s")
    }

    private func bootstrapHeavySubsystems(renderer: M0ProbeRenderer) {
        guard heavySubsystemsTask == nil else { return }
        let device = renderer.device
        let movies = movies
        let camera = camera
        heavySubsystemsTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
                let pipeline = try StillPhotoMetalPipeline(device: device)
                let recovery = try PendingRecordingRecovery(exportDirectory: movies)
                let recorder = VideoRecorderCoordinator(camera: camera, renderer: renderer, recovery: recovery)
                await MainActor.run {
                    self.stillPhotoPipeline = pipeline
                    self.recovery = recovery
                    self.recorder = recorder
                }
                _ = await recovery.scan()
            } catch {
                await MainActor.run { self.onEvent?(.failure(error.localizedDescription)) }
            }
        }
    }

    private func awaitHeavySubsystemsIfNeeded() async {
        if recorder != nil { return }
        if let renderer {
            bootstrapHeavySubsystems(renderer: renderer)
        }
        await heavySubsystemsTask?.value
    }

    private func makeLivePairTask(
        live: Bool, assetID: String?, shutterPTS: CMTime,
        effective: RecordingOrientation, photos: URL, mirrored: Bool
    ) -> Task<URL?, Error>? {
        guard live, let assetID else { return nil }
        return Task {
            try await livePhoto.capturePairedMovie(
                assetIdentifier: assetID, shutterPTS: shutterPTS,
                orientation: effective, directory: photos, mirrored: mirrored)
        }
    }

    nonisolated private static func exportLutStillGrab(_ grab: LutStillGrab) throws -> URL {
        switch grab {
        case .s9(let pending):
            return try S9StillPhotoExporter.exportToFile(
                from: pending.texture, directory: pending.directory, format: pending.format,
                metadata: pending.metadata, assetIdentifier: pending.assetIdentifier)
        case .preview(let pending):
            return try StillPhotoEncoder.encodeAndSave(
                texture: pending.texture, orientation: pending.orientation, xpan: pending.xpan,
                directory: pending.directory, assetIdentifier: pending.assetIdentifier, mirrored: pending.mirrored)
        }
    }

    private func completeStillExportJob() {
        let previous = stillExportInFlight
        stillExportInFlight = max(0, stillExportInFlight - 1)
        if previous == stillExportLimit && stillExportInFlight == stillExportLimit - 1 {
            onEvent?(.photoExportBackpressureCleared)
        }
    }

    private func enqueueStillFinish(
        generation: UInt64, live: Bool, livePairTask: Task<URL?, Error>?,
        grabSeconds: Double,
        export: @escaping @Sendable () throws -> URL
    ) {
        let previous = stillExportTask
        stillExportTask = Task.detached(priority: .userInitiated) { [weak self] in
            await previous?.value
            let exportStart = CACurrentMediaTime()
            do {
                let url = try export()
                var movieURL: URL?
                if let livePairTask { movieURL = try await livePairTask.value }
                var imported = false
                if Self.photoLibraryCanImport() {
                    imported = await withCheckedContinuation { continuation in
                        PHPhotoLibrary.shared().performChanges({
                            let request = PHAssetCreationRequest.forAsset()
                            request.addResource(with: .photo, fileURL: url, options: nil)
                            if let movieURL {
                                request.addResource(with: .pairedVideo, fileURL: movieURL, options: nil)
                            }
                        }, completionHandler: { ok, _ in continuation.resume(returning: ok) })
                    }
                }
                let savedLive = live && movieURL != nil
                let exportSeconds = CACurrentMediaTime() - exportStart
                let grabTiming = grabSeconds
                let exportTiming = exportSeconds
                await MainActor.run { [weak self, imported] in
                    guard let self else { return }
                    let message = Self.stillSaveMessage(imported: imported, savedLive: savedLive)
                    print("H65 still capture gen=\(generation) grab=\(String(format: "%.3f", grabTiming))s export=\(String(format: "%.3f", exportTiming))s")
                    self.onEvent?(.photoCaptured(generation, url, message: message))
                    self.completeStillExportJob()
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.onEvent?(.photoExportFailed(generation, error.localizedDescription))
                    self.completeStillExportJob()
                }
            }
        }
    }

    private func scheduleStillExport(
        generation: UInt64, live: Bool, livePairTask: Task<URL?, Error>?,
        grabSeconds: Double,
        export: @escaping @Sendable () throws -> URL
    ) {
        stillExportInFlight += 1
        let hold = stillExportInFlight > 1
        onEvent?(.photoShutterReleased(generation, holdForExportBacklog: hold))
        enqueueStillFinish(
            generation: generation, live: live, livePairTask: livePairTask,
            grabSeconds: grabSeconds, export: export)
    }

    private func reportStillCaptureFailure(generation: UInt64, released: Bool, error: Error) {
        if released || generation != latestPhotoGeneration {
            onEvent?(.photoExportFailed(generation, error.localizedDescription))
        } else {
            onEvent?(.failure(error.localizedDescription))
        }
    }

    private func captureStill(generation: UInt64) {
        guard ready, active, viewing, !recording, !starting, let renderer else {
            onEvent?(.failure("相机仍在准备，请稍后重试。")); return
        }
        guard stillExportInFlight < stillExportLimit else {
            reportStillCaptureFailure(
                generation: generation, released: false,
                error: UIDataError.invalid("后台仍在出片，请稍候再拍。"))
            return
        }
        latestPhotoGeneration = generation
        let pendingModality = modalityTask
        let isFront = cameraPosition == .front
        let effective = LiveCapturePolicy.effectiveOrientation(captureOrientation, isFront: isFront)
        let captureMirrored = isFront && preferences.frontCameraMirror
        let xpan = preferences.aspect == .xpan
        let live = preferences.livePhoto
        let opticalSnapshot = currentOptical
        if captureMode == .photo, usesNativePhotoOutput() {
            let ring = renderer.ring
            Task {
                await pendingModality?.value
                await self.awaitHeavySubsystemsIfNeeded()
                guard let pipeline = self.stillPhotoPipeline else {
                    self.reportStillCaptureFailure(
                        generation: generation, released: false,
                        error: UIDataError.invalid("相机仍在准备，请稍后重试。"))
                    return
                }
                var released = false
                do {
                    let grabStart = CACurrentMediaTime()
                    let rawPayload = try await camera.captureHighQualityPhoto(
                        mirrored: captureMirrored, orientation: effective)
                    let photos = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("Photos", isDirectory: true)
                    try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
                    let assetID = live ? UUID().uuidString : nil
                    let livePairTask = self.makeLivePairTask(
                        live: live, assetID: assetID, shutterPTS: rawPayload.captureTimestamp,
                        effective: effective, photos: photos, mirrored: captureMirrored)
                    let grabSeconds = CACurrentMediaTime() - grabStart
                    guard let lease = ring.acquire() else {
                        throw UIDataError.invalid("LUT 槽不可用")
                    }
                    let lutRing = ring
                    let stillPipeline = pipeline
                    let heicData = rawPayload.heicFileData
                    let liveAssetID = assetID
                    released = true
                    self.scheduleStillExport(
                        generation: generation, live: live, livePairTask: livePairTask,
                        grabSeconds: grabSeconds
                    ) {
                        defer { lutRing.release(lease) }
                        let pkg = try IsoHdrHeicEncoder.decodeCapturedPackage(from: heicData)
                        let rendered = try stillPipeline.render(
                            primaryCGImage: pkg.orientedPrimaryCGImage,
                            inputGainMap: pkg.orientedGainMapCGImage,
                            inGainMinLog2: pkg.inGainMinLog2,
                            inGainMaxLog2: pkg.inGainMaxLog2,
                            inGamma: pkg.inGamma,
                            lutTexture: lease.texture,
                            xpan: xpan,
                            hdrEnabled: true,
                            opticalParams: opticalSnapshot)
                        let encoded = try IsoHdrHeicEncoder.encodeFilmHdrHeic(
                            gradedBaseBuffer: rendered.sdr,
                            filmGainMapBuffer: rendered.gainMap,
                            filmMaxHeadroomLog2: log2f(2.45),
                            sourceMetadata: pkg.sanitizedMetadata,
                            livePhotoAssetID: liveAssetID)
                        return try StillPhotoEncoder.saveHeicData(encoded, directory: photos)
                    }
                } catch {
                    self.reportStillCaptureFailure(generation: generation, released: released, error: error)
                }
            }
            return
        }
        Task {
            await pendingModality?.value
            await self.awaitHeavySubsystemsIfNeeded()
            var released = false
            do {
                let grabStart = CACurrentMediaTime()
                let photos = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Photos", isDirectory: true)
                try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
                let assetID = live ? UUID().uuidString : nil
                let grabbed = try await self.captureLutStillOrBurst(
                    renderer: renderer, photos: photos, effective: effective, xpan: xpan,
                    mirrored: captureMirrored, assetID: assetID, optical: opticalSnapshot)
                let livePairTask = self.makeLivePairTask(
                    live: live, assetID: assetID, shutterPTS: grabbed.pts,
                    effective: effective, photos: photos, mirrored: captureMirrored)
                let grabSeconds = CACurrentMediaTime() - grabStart
                released = true
                let grab = grabbed.grab
                self.scheduleStillExport(
                    generation: generation, live: live, livePairTask: livePairTask,
                    grabSeconds: grabSeconds
                ) {
                    try Self.exportLutStillGrab(grab)
                }
            } catch {
                self.reportStillCaptureFailure(generation: generation, released: released, error: error)
            }
        }
    }

    private func s9Aspect() -> S9CameraAspect {
        preferences.aspect == .xpan ? .xpan65x24 : .threeTwo
    }

    private func s9StillMetadata(
        orientation: RecordingOrientation, xpan: Bool, mirrored: Bool
    ) -> S9StillCaptureMetadata {
        let exposureSnap = camera.exposureAE.currentExposureSnapshot()
        let aspectLabel = xpan ? "65:24" : "3:2"
        let lutLabel: String? = grade.baseID == LUTEntry.noneID && grade.lookID == LUTEntry.noneID
            ? nil : "\(grade.baseID)+\(grade.lookID)"
        return S9StillCaptureMetadata(
            iso: exposureSnap.iso,
            exposureTimeSeconds: exposureSnap.seconds,
            fNumber: 1.8,
            focalLengthMm: Double(acceptedLens.focalLengthMM),
            equivalent35mmFocalLength: acceptedLens.focalLengthMM,
            aspectRatioLabel: aspectLabel,
            lutName: lutLabel,
            orientation: orientation,
            mirrored: mirrored)
    }

    private func captureLutStillOrBurst(
        renderer: M0ProbeRenderer,
        photos: URL,
        effective: RecordingOrientation,
        xpan: Bool,
        mirrored: Bool,
        assetID: String?,
        optical: OpticalControlParams
    ) async throws -> (grab: LutStillGrab, pts: CMTime) {
        let aspect = s9Aspect()
        let meta = s9StillMetadata(orientation: effective, xpan: xpan, mirrored: mirrored)
        do {
            let pending = try await renderer.captureS9StillBurst(
                aspect: aspect,
                metadata: meta,
                directory: photos,
                grainStrength: optical.grainSigma,
                halationStrength: optical.halationStrength,
                mistStrength: optical.mistStrength,
                microContrastAmount: optical.invLtmStrength,
                assetIdentifier: assetID,
                opticalFilter: optical.resolvedOpticalFilter,
                mirrored: mirrored,
                orientation: effective)
            return (.s9(pending), pending.pts)
        } catch S9DualPathError.noBurstFramesAvailable {
            let pending = try await renderer.captureStillPhoto(
                orientation: effective, xpan: xpan, directory: photos, assetIdentifier: assetID,
                mirrored: mirrored)
            return (.preview(pending), pending.pts)
        }
    }

    private func startBurstCaptureLoop() {
        burstCaptureTask?.cancel()
        burstCaptureTask = Task { [weak self] in
            guard let self else { return }
            var lastStart = ContinuousClock.Instant.now - .milliseconds(200)
            while !Task.isCancelled {
                let elapsed = ContinuousClock.Instant.now - lastStart
                if elapsed < .milliseconds(160) {
                    try? await Task.sleep(for: .milliseconds(160) - elapsed)
                }
                guard !Task.isCancelled else { break }
                await self.captureBurstStillFrame()
                lastStart = ContinuousClock.Instant.now
            }
        }
    }

    private func captureBurstStillFrame() async {
        guard ready, active, viewing, !recording, !starting, let renderer else { return }
        guard stillExportInFlight < stillExportLimit else { return }
        await modalityTask?.value
        let isFront = cameraPosition == .front
        let effective = LiveCapturePolicy.effectiveOrientation(captureOrientation, isFront: isFront)
        let captureMirrored = isFront && preferences.frontCameraMirror
        let xpan = preferences.aspect == .xpan
        let opticalSnapshot = currentOptical
        do {
            let photos = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Photos", isDirectory: true)
            try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
            let captured = try await captureLutStillOrBurst(
                renderer: renderer, photos: photos, effective: effective, xpan: xpan,
                mirrored: captureMirrored, assetID: nil, optical: opticalSnapshot)
            burstExportGeneration &+= 1
            let generation = burstExportGeneration
            let grab = captured.grab
            stillExportInFlight += 1
            enqueueStillFinish(generation: generation, live: false, livePairTask: nil, grabSeconds: 0) {
                try Self.exportLutStillGrab(grab)
            }
        } catch {
            onEvent?(.failure(error.localizedDescription))
        }
    }

    private func start() {
        guard ready, active, viewing, !starting, !recording, stopTask == nil else {
            onEvent?(.failure("相机仍在准备，请稍后重试。")); return
        }
        starting = true; stopRequested = false; dimSuppressed = false
        let heavyBootstrap = Task { [weak self] in await self?.awaitHeavySubsystemsIfNeeded() }
        let isFront = cameraPosition == .front
        let effective = LiveCapturePolicy.effectiveOrientation(captureOrientation, isFront: isFront)
        let captureMirrored = isFront && preferences.frontCameraMirror
        syncLivePhotoState()
        let pendingGrade = gradeTask, pendingExposure = exposureTask
        startTask = Task { [weak self] in
            guard let self, let renderer = self.renderer, let selection = self.selection else { return }
            do {
                await heavyBootstrap.value
                guard let recorder = self.recorder else { return }
                await pendingGrade?.value; await pendingExposure?.value
                await self.modalityTask?.value
                try Task.checkCancellation()
                if let error = self.lastGradeError { throw UIDataError.invalid(error) }
                let audioGranted: Bool
                if self.preferences.microphone == "静音" { audioGranted = false }
                else { audioGranted = await AVCaptureDevice.requestAccess(for: .audio) }
                try Task.checkCancellation()
                guard self.active, !self.stopRequested else { throw CancellationError() }
                let initial = await self.camera.warmupObservation(previewFrames: await renderer.completedPreviewFrames())
                if initial.running {
                    try await self.camera.configureAudioCapture(enabled: audioGranted)
                } else {
                    _ = try await self.camera.start(selection: selection, audioEnabled: audioGranted,
                        enableSystemVideoHDR: self.sessionNegotiation?.enableSystemVideoHDR == true)
                    try await self.camera.configureUIExposure(self.exposure)
                    try await self.camera.configureUIWhiteBalance(self.grade)
                }
                // Recording needs live frames, not settled AE/AWB. A running
                // preview passes on the first check; a restarted session must
                // produce new capture and preview frames beyond its old totals.
                let deadline = ProcessInfo.processInfo.systemUptime + 3
                var flowing = false
                repeat {
                    try Task.checkCancellation()
                    let observation = await self.camera.warmupObservation(previewFrames: await renderer.completedPreviewFrames())
                    if observation.running,
                       observation.captureFrames > (initial.running ? 0 : initial.captureFrames),
                       observation.previewFrames > (initial.running ? 0 : initial.previewFrames) {
                        flowing = true; break
                    }
                    guard ProcessInfo.processInfo.systemUptime < deadline else { break }
                    try await Task.sleep(for: .milliseconds(50))
                } while true
                guard flowing else { throw UIDataError.invalid("相机未能输出有效画面，无法开始录制，请重试。") }
                try Task.checkCancellation()
                guard self.active, !self.stopRequested else { throw CancellationError() }
                self.updateMonitor()
                let outputRes: CaptureResolution = self.preferences.resolution == "1080p" ? .fhd1080p : selection.resolution
                let profile: VideoEncodingProfile = self.preferences.codec == .hevc8
                    ? .hevc8BitSDR_1_1_1(width: Int(outputRes.width), height: Int(outputRes.height), fps: selection.fps)
                    : .hevc10BitSDR_1_1_1(width: Int(outputRes.width), height: Int(outputRes.height), fps: selection.fps)
                let audioAudit = await self.camera.audioAudit()
                let withAudio = audioGranted && audioAudit["audioMode"] == "pureCinema"
                try Task.checkCancellation()
                guard self.active, !self.stopRequested else { throw CancellationError() }
                let id = try await recorder.start(profile: profile, orientation: effective,
                                                   withAudio: withAudio, mirrored: captureMirrored,
                                                   exportDirectory: self.movies)
                self.recordingID = id
                var began = false
                for _ in 0..<100 {
                    try Task.checkCancellation()
                    if recorder.state == .recording || recorder.state == .waitingNextIDR { began = true; break }
                    if recorder.state == .idle || recorder.state == .finalizing { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard began else { throw UIDataError.invalid("未收到有效视频首帧，录制未开始。") }
                try Task.checkCancellation()
                guard self.active, !self.stopRequested else { throw CancellationError() }
                self.starting = false
                self.onEvent?(.recordingStarted(Date()))
                if !withAudio { self.onEvent?(.message("当前为静音录制")) }
            } catch {
                var result: VideoRecorderCoordinator.Result?
                if let recorder = self.recorder, recorder.state != .idle {
                    result = await recorder.stop(reason: error is CancellationError ? "cancelled" : "startFailed")
                }
                self.starting = false
                // Preflight can finish with no transport and no result. Always
                // restore preview controls and release the renderer sleep fence.
                await self.finish(result)
                if error is CancellationError {
                    if result == nil { self.onEvent?(.recordingStopped(message: "录制已取消")) }
                } else {
                    let message = (error as NSError).domain == "M3.StoragePreflight"
                        ? "可用存储空间不足（需至少 2 GB），无法开始录制"
                        : error.localizedDescription
                    self.onEvent?(.failure(message))
                }
            }
        }
    }

    private func stop(reason: String) {
        stopRequested = true; startTask?.cancel()
        recorder?.requestStop(reason: reason)
        guard stopTask == nil else { return }
        stopTask = Task { [weak self] in
            guard let self else { return }
            await self.startTask?.value
            if let recorder = self.recorder {
                let result = await recorder.stop(reason: reason)
                await self.finish(result)
            }
            self.starting = false; self.stopTask = nil
            self.flushPendingConfiguration()
        }
    }

    private func finish(_ result: VideoRecorderCoordinator.Result?) async {
        if active {
            renderer?.updateControlState(workMode: .idle1080p, debugViewMode: .normal,
                                         diagnosticAuditsEnabled: false, opticalParams: currentOptical)
            await renderer?.setSleeping(false)
            updateMonitor()
            syncLivePhotoState()
        }
        defer { flushPendingConfiguration() }
        guard let result, !handledIDs.contains(result.id) else { return }
        handledIDs.insert(result.id); recordingID = nil
        if result.hasVideo {
            let file = movies.appendingPathComponent(result.clip.movie)
            for _ in 0..<60 {
                if FileManager.default.fileExists(atPath: file.path) { break }
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(50)) { continuation.resume() }
                }
            }
            if FileManager.default.fileExists(atPath: file.path) { onEvent?(.movieAvailable(file)) }
            let imported = recovery?.audit().contains { $0.file == result.clip.movie && $0.result == "imported" } ?? false
            onEvent?(.recordingStopped(message: imported
                ? L10n.tr("录像已保存") : L10n.tr("录像已保存到本机")))
        } else { onEvent?(.recordingStopped(message: "本次没有有效视频，未生成录像")) }
    }

    private func sceneChanged(_ value: Bool) {
        active = value
        viewfinderRevision += 1
        viewfinderTask?.cancel()
        viewfinderTask = nil
        syncLivePhotoState()
        hardware.setEnabled(value && viewing && ready)
        if !value {
            stop(reason: "background")
            ready = false; onEvent?(.availability(false, "已暂停相机"))
            syncLivePhotoState()
            let snapshotRenderer = renderer
            Task.detached(priority: .utility) {
                guard let image = snapshotRenderer?.captureLightweightSnapshot() else { return }
                LiveCameraTransport.saveLaunchPlaceholder(image)
            }
            let previous = configurationTask
            configurationTask = Task { [weak self] in
                await previous?.value
                guard let self else { return }
                await self.stopTask?.value
                await self.renderer?.setSleeping(true)
                await self.camera.stop()
                self.previewStreamSuspended = false
            }
        } else if capability != nil {
            // enqueueConfiguration retains this request while a start/stop is
            // unwinding, including a preflight failure with a nil result.
            enqueueConfiguration()
        } else if permissionDenied, AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
            permissionDenied = false; bootstrapped = false
            Task { await initialize() }
        }
    }

    private func tick() async {
        guard let selection else { return }
        let isRecording = recording
        let nativePreviewFPS = await camera.nativePreviewFrameRate()
        let thermalFPS = nativePreviewFPS > 0 ? nativePreviewFPS : selection.fps
        let state = await power.tick(fps: thermalFPS, recording: isRecording, active: active && ready)
        let dimmed = state.tripod && preferences.tripodDimming && !dimSuppressed
        let policy = PreviewPowerPolicyResolver.resolve(fps: thermalFPS, thermal: state.thermal, tripod: dimmed)
        currentPolicy = policy
        renderer?.setEffectivePreviewPowerPolicy(policy)
        hardware.dimmed = dimmed
        let foreground = active && UIApplication.shared.applicationState == .active
        hardware.setEnabled(foreground && viewing && ready)
        camera.setCameraControlsEnabled(foreground && viewing && ready && !isRecording && !starting)
        idleTimer.update(activePreview: foreground && ready, recording: isRecording,
                         background: !foreground, deepSleep: false)
        let thermal: MonitorThermalState = state.thermal == .nominal ? .nominal : state.thermal == .fair ? .fair : state.thermal == .serious ? .serious : .critical
        if thermal != lastThermal { lastThermal = thermal; onEvent?(.thermal(thermal)) }
        if dimmed != lastDimmed { lastDimmed = dimmed; onEvent?(.dimmed(dimmed)) }
        if state.thermal == .critical, isRecording { stop(reason: "thermalCritical") }
        if let recorder, let result = recorder.result, recorder.state == .idle, !starting, !handledIDs.contains(result.id) {
            await finish(result)
        }
        if ProcessInfo.processInfo.systemUptime - lastHardwarePoll >= 0.5, foreground {
            lastHardwarePoll = ProcessInfo.processInfo.systemUptime
            if let actual = await camera.readUIHardware() {
                onEvent?(.hardwareReadout(shutter: actual.shutter, iso: actual.iso, temperature: actual.temperature))
            }
            let audio = await camera.audioAudit()
            let peak = Double(audio["peakDBFS"] ?? "") ?? -.infinity
            let linear = peak.isFinite ? min(1, pow(10, peak / 20)) : 0
            onEvent?(.audioLevels(left: linear, right: linear))
        }
    }
}
