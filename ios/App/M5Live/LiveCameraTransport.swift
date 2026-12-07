import AVFoundation
import Photos
import Observation
import UIKit

@Observable @MainActor
final class LiveCameraTransport: CameraUITransport {
    let isDemo = false
    var renderer: M0ProbeRenderer?
    var status = "正在准备相机…"
    var previewIsLandscape = false
    var preparing = true
    var permissionDenied = false
    @ObservationIgnored var onEvent: ((CameraUIEvent) -> Void)?
    @ObservationIgnored var requestShutter: (() -> Void)?
    @ObservationIgnored var lutResolver: (() -> (entries: [LUTEntry], directory: URL))?
    @ObservationIgnored let camera = CameraSessionManager()
    @ObservationIgnored let hardware = HardwareControlCoordinator()
    @ObservationIgnored private let idleTimer = IdleTimerCoordinator()
    @ObservationIgnored private lazy var power = CameraPowerController(queue: camera.exposureAE.controlQueue)
    @ObservationIgnored private var worker: M0LutStressRunner?
    @ObservationIgnored private var recorder: VideoRecorderCoordinator?
    @ObservationIgnored private var recovery: PendingRecordingRecovery?
    @ObservationIgnored private var capability: CapabilityReport?
    @ObservationIgnored private var selection: CaptureSelection?
    @ObservationIgnored private var preferences = CameraPreferences()
    @ObservationIgnored private var grade = GradeSettings()
    @ObservationIgnored private var exposure = ExposureSettings()
    @ObservationIgnored private var acceptedPreferences = CameraPreferences()
    @ObservationIgnored private var acceptedGrade = GradeSettings()
    @ObservationIgnored private var loadedLUTPair = ""
    @ObservationIgnored private var lastGradeError: String?
    @ObservationIgnored private var currentOptical = OpticalControlParams.defaults(for: .s)
    @ObservationIgnored private var desiredLens = FocalLengthOption.demoWide
    @ObservationIgnored private var acceptedLens = FocalLengthOption.demoWide
    @ObservationIgnored private var configurationRevision = 0
    @ObservationIgnored private var orientation = RecordingOrientation.portrait
    @ObservationIgnored private var recordingOrientation = RecordingOrientation.portrait
    @ObservationIgnored private var active = true
    @ObservationIgnored private var viewing = true
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var bootstrapped = false
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var comparing = false
    @ObservationIgnored private var dimSuppressed = false
    @ObservationIgnored private var recordingID: UUID?
    @ObservationIgnored private var handledIDs = Set<UUID>()
    @ObservationIgnored private var currentPolicy = EffectivePreviewPowerPolicy()
    @ObservationIgnored private var configurationTask: Task<Void, Never>?
    @ObservationIgnored private var gradeTask: Task<Void, Never>?
    @ObservationIgnored private var exposureTask: Task<Void, Never>?
    @ObservationIgnored private var recordTask: Task<Void, Never>?
    @ObservationIgnored private var stopTask: Task<Void, Never>?
    @ObservationIgnored private var telemetryTask: Task<Void, Never>?
    @ObservationIgnored private var gradeRevision = 0
    @ObservationIgnored private var gradeWorkScheduled = false
    @ObservationIgnored private var lastHistogramTime = 0.0
    @ObservationIgnored private var lastThermal: MonitorThermalState?
    @ObservationIgnored private var lastDimmed = false
    @ObservationIgnored private var lastHardwarePoll = 0.0
    @ObservationIgnored private let livePhoto = LivePhotoRecorder()
    @ObservationIgnored private var captureMode = CaptureMode.video

    private var movies: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Movies", isDirectory: true)
    }
    private var recording: Bool { recorder.map { $0.state != .idle } ?? false }

    func initialize() async {
        guard !bootstrapped else { return }
        bootstrapped = true
        onEvent?(.availability(false, "正在请求相机权限…"))
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            preparing = false; permissionDenied = true
            status = "请允许相机访问后，返回应用重试。"
            onEvent?(.availability(false, status)); return
        }
        do {
            status = "正在探测镜头和拍摄格式…"
            let render = try M0ProbeRenderer()
            render.exposureAE = camera.exposureAE
            render.opticalSync = camera.opticalSync
            render.m4Telemetry = camera.m4Telemetry
            worker = M0LutStressRunner(ring: render.ring)
            let controller = camera.colorController
            let producer = worker
            controller.onBakeRequest = { [weak producer, weak controller] request in
                guard let controller else { return }
                producer?.bakeM4(request, controller: controller)
            }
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
            try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
            let recovery = try PendingRecordingRecovery(exportDirectory: movies)
            self.recovery = recovery
            recorder = VideoRecorderCoordinator(camera: camera, renderer: render, recovery: recovery)
            Task { _ = await recovery.scan() }
            hardware.onShutter = { [weak self] _ in self?.requestShutter?() }
            hardware.onWake = { [weak self] in self?.submit(.wake) }
            capability = await camera.probe()
            preparing = false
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
            preferences = value
            previous.livePhoto = false
            var incoming = value
            incoming.livePhoto = false
            if previous != incoming {
                if capability != nil { enqueueConfiguration() }
            } else {
                syncLivePhotoState()
            }
        case .applyGrade(let value):
            guard !recording, !starting else { return }
            grade = value
            enqueueGrade()
        case .setExposure(let value):
            guard !recording, !starting else { return }
            exposure = value
            enqueueExposure()
        case .selectLens(let value):
            guard !recording, !starting else { return }
            desiredLens = value; enqueueConfiguration()
        case .focus(let point):
            guard ready, viewing, !recording, !starting else { return }
            power.touch()
            let mapped = LiveCapturePolicy.focusPoint(point, orientation: orientation, xpan: preferences.aspect == .xpan)
            Task { do { try await camera.focusUI(mapped) } catch { onEvent?(.failure(error.localizedDescription)) } }
        case .startRecording: start()
        case .stopRecording: stop(reason: "user")
        case .setComparing(let value):
            guard !recording, !starting else { return }
            comparing = value; enqueueGrade()
        case .setViewfinderActive(let value):
            viewing = value
            hardware.setEnabled(value && ready && active)
            camera.setCameraControlsEnabled(value && ready && active && !recording)
            if value { power.touch() }
            syncLivePhotoState()
        case .sceneActive(let value): sceneChanged(value)
        case .wake:
            power.touch(); hardware.dimmed = false
            onEvent?(.dimmed(false))
        case .suppressDimming:
            dimSuppressed = true; power.touch(); hardware.dimmed = false
            onEvent?(.dimmed(false))
        case .capturePhoto:
            captureStill()
        case .setCaptureMode(let mode):
            captureMode = mode
            syncLivePhotoState()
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
        guard next != orientation else { return }
        orientation = next
        if !recording && !starting { updateMonitor() }
    }

    private func selectedRoute() throws -> (route: CaptureSelection, lens: FocalLengthOption) {
        guard let capability else { throw UIDataError.invalid("相机尚未准备完成。") }
        let tier: CaptureTier = preferences.captureColor == .appleLog ? .s : preferences.captureColor == .hlg ? .a : .b
        let resolution: CaptureResolution = preferences.resolution == "1080p" ? .fhd1080p : .uhd4k
        let other: CaptureResolution = resolution == .fhd1080p ? .uhd4k : .fhd1080p
        let requests: [(Int, CaptureResolution, CaptureTier?)] = [
            (preferences.frameRate, resolution, tier), (preferences.frameRate, resolution, nil),
            (24, resolution, tier), (24, resolution, nil),
            (preferences.frameRate, other, tier), (preferences.frameRate, other, nil), (24, other, nil)
        ]
        let kinds: [LensKind] = desiredLens.kind == .wide ? [.wide] : [desiredLens.kind, .wide]
        for (fps, res, requested) in requests {
            for kind in kinds {
                guard let route = LiveFocalLengthPolicy.route(kind: kind, lenses: capability.lenses,
                    fps: fps, tier: requested, resolution: res) else { continue }
                let options = LiveFocalLengthPolicy.options(lenses: capability.lenses, fps: route.fps,
                                                            tier: route.tier, resolution: route.resolution)
                let selected = options.first { $0.id == desiredLens.id && $0.kind == kind }
                    ?? options.first { $0.kind == kind && $0.zoomFactor == 1 }
                if let selected { return (route, selected) }
            }
        }
        throw UIDataError.invalid("该镜头没有可用的拍摄档位。")
    }

    private func enqueueConfiguration() {
        guard !recording, !starting, capability != nil else { return }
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

    private func configure() async {
        guard let renderer, let worker, active else { return }
        let revision = configurationRevision
        do {
            let (route, selectedLens) = try selectedRoute()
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
                    audioEnabled: preferences.microphone != "静音" && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
            }
            try await camera.zoomUI(selectedLens.zoomFactor)
            selection = route
            acceptedLens = selectedLens
            guard revision == configurationRevision else { return }
            desiredLens = selectedLens
            preferences.frameRate = route.fps
            preferences.captureColor = route.tier == .s ? .appleLog : route.tier == .a ? .hlg : .standard
            preferences.resolution = route.resolution.rawValue
            if preferences.codec == .proRes { preferences.codec = .hevc10 }
            if route.tier == .b { preferences.codec = .hevc8 }
            if !["内置单声道", "静音"].contains(preferences.microphone) { preferences.microphone = "内置单声道" }
            preferences.zebra = false; preferences.focusPeaking = false
            acceptedPreferences = preferences
            updateMonitor()
            await renderer.setSleeping(false)
            try await camera.configureUIExposure(exposure)
            camera.exposureAE.setMainsFrequency(preferences.mainsFrequency == 50 ? .hz50 : .hz60)
            ready = true; preparing = false; status = "相机已就绪"
            publishCapabilities(route)
            onEvent?(.preferencesApplied(preferences, lens: selectedLens))
            onEvent?(.availability(true, status))
            enqueueGrade()
            syncLivePhotoState()
        } catch {
            guard revision == configurationRevision else { return }
            if selection != nil { preferences = acceptedPreferences }
            desiredLens = acceptedLens
            onEvent?(.preferencesApplied(preferences, lens: acceptedLens))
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
        values.captureColors = CaptureTier.allCases.compactMap { tier in
            guard DeviceTierPolicy.select(lens: lens, fps: route.fps, requested: tier, resolution: route.resolution) != nil else { return nil }
            return tier == .s ? .appleLog : tier == .a ? .hlg : .standard
        }
        values.lenses = LiveFocalLengthPolicy.options(lenses: capability.lenses, fps: route.fps,
                                                     tier: route.tier, resolution: route.resolution)
        values.codecs = route.tier == .b ? [.hevc8] : [.hevc10, .hevc8]
        values.microphones = ["内置单声道", "静音"]
        values.advancedMonitoring = false
        onEvent?(.capabilities(values))
    }

    private func enqueueGrade() {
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

    private func applyGrade(revision: Int) async {
        guard let worker, let selection, let library = lutResolver?() else { return }
        let wanted = grade
        do {
            let baseEnabled = wanted.baseID != LUTEntry.noneID
            let lookEnabled = wanted.lookID != LUTEntry.noneID
            guard let base = baseEnabled
                    ? library.entries.first(where: { $0.id == wanted.baseID })
                    : LUTEntry.builtIns.first(where: { $0.id == "soft-neutral" }),
                  let look = lookEnabled
                    ? library.entries.first(where: { $0.id == wanted.lookID })
                    : LUTEntry.builtIns.first(where: { $0.id == "amber-fade" }) else {
                throw UIDataError.invalid("找不到配方使用的 LUT，请重新选择。")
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
            try await camera.configureUIWhiteBalance(wanted)
            var controls = CameraColorControls()
            controls.baseOpacity = comparing || !baseEnabled ? 0 : Float(wanted.baseStrength)
            controls.lookOpacity = comparing || !lookEnabled ? 0 : Float(wanted.lookStrength)
            controls.neutralRec709 = comparing || (controls.baseOpacity <= 0 && controls.lookOpacity <= 0)
            controls.preserveAmbientWarmth = !wanted.autoWhiteBalance
            camera.colorController.setControls(controls)
            var optical = OpticalControlParams.defaults(for: selection.tier)
            optical.desharpStrength = comparing ? 0 : Float(wanted.deSharpen)
            optical.invLtmStrength = comparing ? 0 : Float(wanted.microContrast)
            optical.vignetteStrength = comparing ? 0 : Float(wanted.vignette)
            optical.halationStrength = comparing ? 0 : Float(wanted.halation)
            optical.grainSigma = comparing ? 0 : Float(wanted.grain * 0.025)
            optical.seriousThermal1Tap = currentPolicy.serious1Tap
            currentOptical = optical
            renderer?.updateControlState(workMode: .idle1080p, debugViewMode: .normal,
                                         diagnosticAuditsEnabled: false, opticalParams: optical)
            guard await worker.awaitUIPublication(controller: camera.colorController, controlQueue: camera.exposureAE.controlQueue) else {
                throw UIDataError.invalid("调色纹理尚未就绪，请重新选择配方后重试。")
            }
            guard revision == gradeRevision else { return }
            // Parsing up to two imported cubes is recipe work; keep it off
            // the main actor and reject a result superseded during that work.
            let isComparing = comparing
            let directory = library.directory
            let lutBias = await Task.detached(priority: .userInitiated) {
                LiveCapturePolicy.lutHeadroomBiasEV(
                    base: baseEnabled ? base : nil, look: lookEnabled ? look : nil,
                    grade: wanted, comparing: isComparing, directory: directory)
            }.value
            guard revision == gradeRevision, !Task.isCancelled else { return }
            camera.exposureAE.setLutHeadroomBiasEV(lutBias)
            acceptedGrade = wanted; lastGradeError = nil
        } catch {
            guard revision == gradeRevision, !Task.isCancelled else { return }
            lastGradeError = error.localizedDescription
            grade = acceptedGrade
            onEvent?(.gradeRestored(acceptedGrade)); onEvent?(.failure(error.localizedDescription))
        }
    }

    private func enqueueExposure() {
        let previous = exposureTask
        previous?.cancel()
        exposureTask = Task { [weak self] in
            await previous?.value
            do { try await Task.sleep(for: .milliseconds(70)); try Task.checkCancellation() } catch { return }
            guard let self, self.ready, !self.recording, !self.starting else { return }
            do { try await self.camera.configureUIExposure(self.exposure) }
            catch { self.onEvent?(.failure(error.localizedDescription)) }
        }
    }

    private func updateMonitor() {
        let locked = starting || recording ? recordingOrientation : orientation
        renderer?.setMonitorControls(cinema: false, rotation: LiveCapturePolicy.orientationRotation(locked), aspect: nil)
    }

    private func syncLivePhotoState() {
        let on = captureMode == .photo && preferences.livePhoto && ready && active && viewing && !recording && !starting
        livePhoto.setActive(on, fps: selection?.fps ?? 24)
        renderer?.setLivePhotoEnabled(on)
    }

    private func captureStill() {
        guard ready, active, viewing, !recording, !starting, let renderer else {
            onEvent?(.failure("相机仍在准备，请稍后重试。")); return
        }
        let lockedOrientation = orientation
        let xpan = preferences.aspect == .xpan
        let live = preferences.livePhoto
        Task {
            do {
                let photos = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Photos", isDirectory: true)
                try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
                let assetID = live ? UUID().uuidString : nil
                let captured = try await renderer.captureStillPhoto(
                    orientation: lockedOrientation, xpan: xpan, directory: photos, assetIdentifier: assetID)
                var movieURL: URL?
                if live, let assetID {
                    movieURL = try await self.livePhoto.capturePairedMovie(
                        assetIdentifier: assetID, shutterPTS: captured.pts,
                        orientation: lockedOrientation, directory: photos)
                }
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                var imported = false
                if status == .authorized || status == .limited {
                    imported = await withCheckedContinuation { continuation in
                        PHPhotoLibrary.shared().performChanges({
                            let request = PHAssetCreationRequest.forAsset()
                            request.addResource(with: .photo, fileURL: captured.url, options: nil)
                            if let movieURL {
                                request.addResource(with: .pairedVideo, fileURL: movieURL, options: nil)
                            }
                        }, completionHandler: { ok, _ in continuation.resume(returning: ok) })
                    }
                }
                let savedLive = live && movieURL != nil
                self.onEvent?(.photoCaptured(captured.url, message: imported
                    ? (savedLive ? "实况照片已保存到相册" : "照片已保存到相册")
                    : (savedLive ? "实况照片已保存到本机" : "照片已保存到本机")))
            } catch {
                self.onEvent?(.failure(error.localizedDescription))
            }
        }
    }

    private func start() {
        guard ready, active, viewing, !starting, !recording, stopTask == nil else {
            onEvent?(.failure("相机仍在准备，请稍后重试。")); return
        }
        starting = true; stopRequested = false; dimSuppressed = false
        recordingOrientation = orientation
        syncLivePhotoState()
        let pendingGrade = gradeTask, pendingExposure = exposureTask
        recordTask = Task { [weak self] in
            guard let self, let recorder = self.recorder, let renderer = self.renderer, let selection = self.selection else { return }
            do {
                await pendingGrade?.value; await pendingExposure?.value
                try Task.checkCancellation()
                if let error = self.lastGradeError { throw UIDataError.invalid(error) }
                let audioGranted: Bool
                if self.preferences.microphone == "静音" { audioGranted = false }
                else { audioGranted = await AVCaptureDevice.requestAccess(for: .audio) }
                _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                try Task.checkCancellation()
                guard self.active, !self.stopRequested else { throw CancellationError() }
                _ = try await self.camera.start(selection: selection, audioEnabled: audioGranted)
                try await self.camera.configureUIExposure(self.exposure)
                try await self.camera.configureUIWhiteBalance(self.grade)
                var warmup = CaptureWarmupGate(), warmed = false
                for _ in 0..<160 {
                    try Task.checkCancellation()
                    if warmup.observe(await self.camera.warmupObservation(previewFrames: await renderer.completedPreviewFrames())) {
                        warmed = true; break
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard warmed else { throw UIDataError.invalid("曝光或白平衡尚未稳定，请保持场景稳定后重试。") }
                self.updateMonitor()
                let profile: VideoEncodingProfile = self.preferences.codec == .hevc8
                    ? .hevc8BitSDR_1_1_1(width: Int(selection.width), height: Int(selection.height), fps: selection.fps)
                    : .hevc10BitSDR_1_1_1(width: Int(selection.width), height: Int(selection.height), fps: selection.fps)
                let audioAudit = await self.camera.audioAudit()
                let withAudio = audioGranted && audioAudit["audioMode"] == "pureCinema"
                let id = try await recorder.start(profile: profile, orientation: self.recordingOrientation,
                                                   withAudio: withAudio, exportDirectory: self.movies)
                self.recordingID = id
                var began = false
                for _ in 0..<100 {
                    try Task.checkCancellation()
                    if recorder.state == .recording || recorder.state == .waitingNextIDR { began = true; break }
                    if recorder.state == .idle || recorder.state == .finalizing { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard began else { throw UIDataError.invalid("未收到有效视频首帧，录制未开始。") }
                self.starting = false
                self.onEvent?(.recordingStarted(Date()))
                if !withAudio { self.onEvent?(.message("当前为静音录制")) }
            } catch {
                self.starting = false
                if recorder.state != .idle {
                    let result = await recorder.stop(reason: error is CancellationError ? "cancelled" : "startFailed")
                    await self.finish(result)
                }
                if error is CancellationError {
                    if recorder.result?.hasVideo != true { self.onEvent?(.recordingStopped(message: "录制已取消")) }
                }
                else { self.onEvent?(.failure(error.localizedDescription)) }
            }
        }
    }

    private func stop(reason: String) {
        stopRequested = true; recordTask?.cancel()
        recorder?.requestStop(reason: reason)
        guard stopTask == nil else { return }
        stopTask = Task { [weak self] in
            guard let self else { return }
            await self.recordTask?.value
            if let recorder = self.recorder {
                let result = await recorder.stop(reason: reason)
                await self.finish(result)
            }
            self.starting = false; self.stopTask = nil
        }
    }

    private func finish(_ result: VideoRecorderCoordinator.Result?) async {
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
            onEvent?(.recordingStopped(message: imported ? "录像已保存到相册和本机" : "录像已封包，可在最近录像中播放或导出"))
        } else { onEvent?(.recordingStopped(message: "本次没有有效视频，未生成录像")) }
        if active {
            renderer?.updateControlState(workMode: .idle1080p, debugViewMode: .normal,
                                         diagnosticAuditsEnabled: false, opticalParams: currentOptical)
            await renderer?.setSleeping(false)
            updateMonitor()
            try? await camera.configureUIExposure(exposure)
            syncLivePhotoState()
        }
    }

    private func sceneChanged(_ value: Bool) {
        active = value
        syncLivePhotoState()
        hardware.setEnabled(value && viewing && ready)
        if !value {
            stop(reason: "background")
            ready = false; onEvent?(.availability(false, "已暂停相机"))
            syncLivePhotoState()
            let previous = configurationTask
            configurationTask = Task { [weak self] in
                await previous?.value
                guard let self else { return }
                await self.stopTask?.value
                await self.renderer?.setSleeping(true)
                await self.camera.stop()
            }
        } else if capability != nil {
            enqueueConfiguration()
        } else if permissionDenied, AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
            permissionDenied = false; bootstrapped = false
            Task { await initialize() }
        }
    }

    private func tick() async {
        guard let selection else { return }
        let isRecording = recording
        let state = await power.tick(fps: selection.fps, recording: isRecording, active: active && ready)
        let dimmed = state.tripod && preferences.tripodDimming && !dimSuppressed
        let policy = PreviewPowerPolicyResolver.resolve(fps: selection.fps, thermal: state.thermal, tripod: dimmed)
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
