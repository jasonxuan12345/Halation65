import AVFoundation

// Session mutations are confined to queue; frame callbacks run only on frames.
// Callback closures are installed once before the first session start.
final class CameraSessionManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum SetupError: LocalizedError {
        case unavailableSelection, connectionRejected, pixelFormatRejected
        var errorDescription: String? {
            switch self {
            case .unavailableSelection: "所选物理镜头 / 4K 帧率 / 底片档不可用。"
            case .connectionRejected: "无法连接相机输入或视频输出。"
            case .pixelFormatRejected: "当前格式不支持要求的 x420 / 420v 输出。"
            }
        }
    }
    let session: AVCaptureSession = {
        let session = AVCaptureSession()
        session.automaticallyConfiguresApplicationAudioSession = false
        return session
    }()
    let audioPipeline = try? PureCinemaAudioPipeline()
    private let audioCaptureQueue = DispatchQueue(label: "com.halation65.camera.audio", qos: .userInteractive)
    private var forceVideoOnly = false
    private var audioSetupError = "none"
    private let queue = DispatchQueue(label: "com.halation65.camera.session")
    private let frames = DispatchQueue(label: "com.halation65.camera.frames", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var device: AVCaptureDevice?
    private var selection: CaptureSelection?
    private var microphoneInput: AVCaptureDeviceInput?
    private var configuredAudio = false
    private var configurationCount = 0
    private var wakeCount = 0
    private var configuration: [String: String] = [:]
    private var wakeAudit: [String: String] = [:]
    private var admission = CaptureFrameAdmission() // frames queue only
    private var lastVideoPTS: Double? // frames queue only
    private struct SavedControls {
        let iso: Float
        let duration: CMTime
        let lensPosition: Float
        let gains: AVCaptureDevice.WhiteBalanceGains
        let exposureMode: AVCaptureDevice.ExposureMode
        let whiteBalanceMode: AVCaptureDevice.WhiteBalanceMode
        let focusMode: AVCaptureDevice.FocusMode
    }
    private var savedControls: SavedControls?
    // Assigned once before capture; delegate ownership stays in the harness.
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onDrop: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?

    override init() {
        super.init()
        audioPipeline?.onPCM = { [weak self] in self?.onAudio?($0) }
    }
    func setForceVideoOnly(_ enabled: Bool) async {
        await withCheckedContinuation { c in queue.async { self.forceVideoOnly = enabled; c.resume() } }
    }
    // Lifecycle queue, never either delegate queue. Native PCM admitted before
    // the stop flag is visible must finish publishing to the SPSC before drain.
    func recordingCaptureBarrier() { frames.sync {}; audioCaptureQueue.sync {} }
    func warmupObservation(previewFrames: Int) async -> CaptureWarmupObservation {
        await withCheckedContinuation { c in
            queue.async {
                let capture = self.frames.sync { (self.admission.audit.forwarded, self.lastVideoPTS) }
                c.resume(returning: CaptureWarmupObservation(uptime: ProcessInfo.processInfo.systemUptime,
                    configuration: self.configurationCount, running: self.session.isRunning,
                    captureFrames: capture.0, previewFrames: previewFrames, lastVideoPTS: capture.1,
                    iso: self.device.map { Double($0.iso) },
                    exposureSeconds: self.device.map { CMTimeGetSeconds($0.exposureDuration) },
                    adjustingExposure: self.device?.isAdjustingExposure ?? true,
                    adjustingWhiteBalance: self.device?.isAdjustingWhiteBalance ?? true))
            }
        }
    }
    func audioAudit() async -> [String: String] {
        await withCheckedContinuation { c in
            queue.async {
                var result = self.audioPipeline?.audit() ?? [:]
                result["audioMode"] = self.configuredAudio ? "pureCinema" : "videoOnly"
                result["audioSetupError"] = self.audioSetupError
                result["automaticallyConfiguresApplicationAudioSession"] = String(self.session.automaticallyConfiguresApplicationAudioSession)
                result["configurationCount"] = String(self.configurationCount)
                c.resume(returning: result)
            }
        }
    }

    func probe() async -> CapabilityReport {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: CapabilityProbe.run()) }
        }
    }

    func start(selection: CaptureSelection, audioEnabled: Bool = false) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let result = try self.configure(selection, audioEnabled: audioEnabled)
                    if !self.session.isRunning { self.session.startRunning() }
                    let stabilization = self.output.connection(with: .video)?.activeVideoStabilizationMode.rawValue
                    continuation.resume(returning: result.merging([
                        "activeStabilizationMode": stabilization.map(String.init) ?? "unavailable"
                    ]) { _, new in new })
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.session.isRunning { self.session.stopRunning() }
                self.frames.sync { self.admission.state = .deepSleepStopped }
                self.audioCaptureQueue.sync {}
                continuation.resume()
            }
        }
    }

    func setPowerState(_ state: StreamPowerState) async {
        await withCheckedContinuation { c in
            frames.async { self.admission.state = state; c.resume() }
        }
    }

    func suspendForDeepSleep() async {
        await withCheckedContinuation { c in
            queue.async {
                if let d = self.device, self.savedControls == nil {
                    self.savedControls = SavedControls(iso: d.iso, duration: d.exposureDuration,
                        lensPosition: d.lensPosition, gains: d.deviceWhiteBalanceGains,
                        exposureMode: d.exposureMode, whiteBalanceMode: d.whiteBalanceMode, focusMode: d.focusMode)
                }
                if self.session.isRunning { self.session.stopRunning() }
                self.frames.sync { self.admission.state = .deepSleepStopped }
                self.audioCaptureQueue.sync {}
                c.resume()
            }
        }
    }

    // Restore controls BEFORE starting the same configured session. No format,
    // frame-duration, input, or output reassignment is allowed in this path.
    func resumeFromDeepSleep() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    guard let d = self.device, let saved = self.savedControls else { throw SetupError.unavailableSelection }
                    try d.lockForConfiguration()
                    defer { d.unlockForConfiguration() }
                    guard d.isExposureModeSupported(.custom), d.isWhiteBalanceModeSupported(.locked) else {
                        throw SetupError.unavailableSelection
                    }
                    let iso = CameraControlLimits.clamp(saved.iso, lower: d.activeFormat.minISO, upper: d.activeFormat.maxISO)
                    var duration = saved.duration
                    if !duration.isNumeric { duration = d.activeFormat.minExposureDuration }
                    if CMTimeCompare(duration, d.activeFormat.minExposureDuration) < 0 { duration = d.activeFormat.minExposureDuration }
                    let maximum = CMTimeCompare(d.activeFormat.maxExposureDuration, d.activeVideoMinFrameDuration) < 0
                        ? d.activeFormat.maxExposureDuration : d.activeVideoMinFrameDuration
                    if CMTimeCompare(duration, maximum) > 0 { duration = maximum }
                    let limit = d.maxWhiteBalanceGain
                    let gains = AVCaptureDevice.WhiteBalanceGains(
                        redGain: CameraControlLimits.clamp(saved.gains.redGain, lower: 1, upper: limit),
                        greenGain: CameraControlLimits.clamp(saved.gains.greenGain, lower: 1, upper: limit),
                        blueGain: CameraControlLimits.clamp(saved.gains.blueGain, lower: 1, upper: limit))
                    d.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
                    if d.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                        d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
                    } else { d.whiteBalanceMode = .locked }
                    if d.isFocusModeSupported(.locked) {
                        if d.isLockingFocusWithCustomLensPositionSupported {
                            d.setFocusModeLocked(lensPosition: CameraControlLimits.clamp(saved.lensPosition, lower: 0, upper: 1), completionHandler: nil)
                        } else { d.focusMode = .locked }
                    }
                    self.wakeAudit = ["controlsAppliedBeforeStart": "true", "iso": String(iso),
                        "exposureSeconds": String(CMTimeGetSeconds(duration)), "maxWhiteBalanceGain": String(limit),
                        "restoredGains": "\(gains.redGain),\(gains.greenGain),\(gains.blueGain)",
                        "customWhiteBalanceSupported": String(d.isLockingWhiteBalanceWithCustomDeviceGainsSupported),
                        "customFocusSupported": String(d.isLockingFocusWithCustomLensPositionSupported),
                        "automaticControlsRestored": "false"]
                    // Do not hold the configuration lock while starting capture.
                } catch { c.resume(throwing: error); return }
                self.frames.sync { self.admission.state = .activeIdle }
                if !self.session.isRunning { self.session.startRunning() }
                self.wakeCount += 1
                c.resume()
            }
        }
    }

    // Called only after the second valid presented frame AND the 120ms fade.
    func finishWake() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    guard let d = self.device, let saved = self.savedControls else { c.resume(); return }
                    try d.lockForConfiguration()
                    defer { d.unlockForConfiguration() }
                    if saved.exposureMode != .custom && saved.exposureMode != .locked,
                       d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                    if saved.whiteBalanceMode != .locked, d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        d.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                    if saved.focusMode != .locked, d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                    self.wakeAudit["automaticControlsRestored"] = "true"
                    self.savedControls = nil
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }

    func powerAudit() async -> [String: String] {
        await withCheckedContinuation { c in
            queue.async {
                var result = self.configuration.merging(self.wakeAudit) { _, new in new }
                result["configurationCount"] = String(self.configurationCount)
                result["deepWakeCount"] = String(self.wakeCount)
                result["sessionRunning"] = String(self.session.isRunning)
                if let d = self.device {
                    result["activeColorSpace"] = String(describing: d.activeColorSpace)
                    result["automaticallyAdjustsVideoHDR"] = String(d.automaticallyAdjustsVideoHDREnabled)
                    result["frameDurationSeconds"] = String(CMTimeGetSeconds(d.activeVideoMinFrameDuration))
                }
                let frameAudit = self.frames.sync { () -> [String: String] in
                    let a = self.admission.audit
                    return ["powerState": self.admission.state.rawValue, "captureReceived": String(a.received),
                        "captureForwarded": String(a.forwarded), "lightDropped": String(a.lightDropped),
                        "stoppedDropped": String(a.stoppedDropped)]
                }
                c.resume(returning: result.merging(frameAudit) { _, new in new })
            }
        }
    }

    private func configure(_ selection: CaptureSelection, audioEnabled: Bool) throws -> [String: String] {
        // Mount authorized audio during preview, independently of the legacy
        // writer's audioEnabled preference. Denied permission never blocks video.
        var audioEnabled = !forceVideoOnly && audioPipeline != nil &&
            AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if audioEnabled, let pipeline = audioPipeline {
            let front = CapabilityProbe.physicalDevices.first(where: { $0.uniqueID == selection.deviceID })?.position == .front
            do { try pipeline.prepareSession(front: front); audioSetupError = "none" }
            catch { audioSetupError = String(describing: error); audioEnabled = false }
        }
        if self.selection == selection, self.device != nil {
            if configuredAudio != audioEnabled {
                session.beginConfiguration()
                defer { session.commitConfiguration() }
                try configureAudio(enabled: audioEnabled)
                configurationCount += 1
            }
            configuration["audioEnabled"] = String(audioEnabled)
            frames.sync { admission.state = .activeIdle }
            return configuration
        }
        guard let device = CapabilityProbe.physicalDevices.first(where: { $0.uniqueID == selection.deviceID }),
              !device.isVirtualDevice, [24, 30, 60].contains(selection.fps),
              (!selection.forceTierBMock || selection.tier == .b),
              device.formats.indices.contains(selection.formatIndex) else { throw SetupError.unavailableSelection }
        let format = device.formats[selection.formatIndex]
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        guard size.width == 3840, size.height == 2160,
              format.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Double(selection.fps) && $0.maxFrameRate >= Double(selection.fps) }),
              format.isVideoStabilizationModeSupported(.standard),
              format.supportedColorSpaces.contains(selection.tier.colorSpace) else {
            throw SetupError.unavailableSelection
        }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        microphoneInput = nil
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        guard session.canAddInput(input) else { throw SetupError.connectionRejected }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw SetupError.connectionRejected }
        session.addOutput(output)
        session.sessionPreset = .inputPriority
        try configureAudio(enabled: audioEnabled)
        try device.lockForConfiguration()
        device.activeFormat = format
        device.automaticallyAdjustsVideoHDREnabled = false
        device.activeColorSpace = selection.tier.colorSpace
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: Int32(selection.fps))
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: Int32(selection.fps))
        device.unlockForConfiguration()
        guard output.availableVideoPixelFormatTypes.contains(selection.tier.pixelFormat) else {
            throw SetupError.pixelFormatRejected
        }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: selection.tier.pixelFormat,
                                kCVPixelBufferMetalCompatibilityKey as String: true]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frames)
        guard let connection = output.connection(with: .video), connection.isVideoStabilizationSupported else {
            throw SetupError.connectionRejected
        }
        connection.preferredVideoStabilizationMode = .standard
        if connection.isCameraIntrinsicMatrixDeliverySupported {
            connection.isCameraIntrinsicMatrixDeliveryEnabled = true
        }
        self.device = device; self.selection = selection
        savedControls = nil; wakeAudit = [:]; configurationCount += 1
        frames.sync { admission.fps = selection.fps; admission.state = .activeIdle }
        configuration = ["deviceID": device.uniqueID, "formatIndex": String(selection.formatIndex),
                "captureDimensions": "3840x2160",
                "tier": selection.tier.rawValue, "fps": String(selection.fps),
                "pixelFormat": fourCC(selection.tier.pixelFormat),
                "isVirtualDevice": String(device.isVirtualDevice), "forceTierBMock": String(selection.forceTierBMock),
                "activeColorSpace": String(describing: device.activeColorSpace),
                "audioEnabled": String(audioEnabled),
                "clock": "audio/video from same AVCaptureSession; original capture PTS"]
        return configuration
    }

    private func configureAudio(enabled: Bool) throws {
        if let microphoneInput { session.removeInput(microphoneInput); self.microphoneInput = nil }
        if session.outputs.contains(where: { $0 === audioOutput }) { session.removeOutput(audioOutput) }
        configuredAudio = false
        guard enabled, let pipeline = audioPipeline else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let microphone = AVCaptureDevice.default(for: .audio) else { return }
        let input = try AVCaptureDeviceInput(device: microphone)
        guard session.canAddInput(input), session.canAddOutput(audioOutput) else { throw SetupError.connectionRejected }
        session.addInput(input); session.addOutput(audioOutput); microphoneInput = input
        audioOutput.setSampleBufferDelegate(pipeline.tap, queue: audioCaptureQueue)
        configuredAudio = true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output === audioOutput { onAudio?(sampleBuffer) }
        else if admission.admit() {
            lastVideoPTS = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            onFrame?(sampleBuffer)
        }
    }
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) { onDrop?(sampleBuffer) }
}
