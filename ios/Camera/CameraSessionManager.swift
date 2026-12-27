import AVFoundation
import simd

enum S9StabilizationTier: Int, Codable, CaseIterable, Sendable {
    case off = 0
    case standard = 1
    case active = 2
}

// Session mutations are confined to queue; frame callbacks run only on frames.
// Callback closures are installed once before the first session start.
final class CameraSessionManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    enum SetupError: LocalizedError {
        case unavailableSelection, connectionRejected, pixelFormatRejected, invalidWhiteBalance, staleRecordingControls, colorSpaceRejected
        var errorDescription: String? {
            switch self {
            case .unavailableSelection: "所选物理镜头 / 帧率 / 底片档不可用。"
            case .connectionRejected: "无法连接相机输入或视频输出。"
            case .pixelFormatRejected: "当前格式不支持要求的 x420 / 420v 输出。"
            case .invalidWhiteBalance: "相机白平衡增益与5500K标定不可用。"
            case .staleRecordingControls: "录制锁参请求已失效。"
            case .colorSpaceRejected: "色彩空间被系统静默回退，已拒绝该配置。"
            }
        }
    }

    // Caller holds lockForConfiguration. Order: format → HDR → color space → frame duration.
    static func applyVideoHardwareConfiguration(
        to device: AVCaptureDevice,
        format: AVCaptureDevice.Format,
        expectedColorSpace: AVCaptureColorSpace,
        fps: Int,
        enableSystemVideoHDR: Bool
    ) throws {
        device.activeFormat = format
        if enableSystemVideoHDR {
            device.automaticallyAdjustsVideoHDREnabled = true
        } else {
            device.automaticallyAdjustsVideoHDREnabled = false
            if device.activeFormat.isVideoHDRSupported {
                device.isVideoHDREnabled = false
            }
        }
        device.activeColorSpace = expectedColorSpace
        try validateAppliedColorSpace(expected: expectedColorSpace, actual: device.activeColorSpace)
        let frameDuration = CMTime(value: 1, timescale: Int32(fps))
        device.activeVideoMinFrameDuration = frameDuration
        device.activeVideoMaxFrameDuration = frameDuration
    }

    static func validateAppliedColorSpace(
        expected: AVCaptureColorSpace,
        actual: AVCaptureColorSpace
    ) throws {
        guard expected == actual else {
            // XCTest 下 assertionFailure 会 SIGTRAP，单测要能接住抛错。
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                assertionFailure("色彩空间被静默回退：期望 \(expected)，实际 \(actual)")
            }
            throw SetupError.colorSpaceRejected
        }
    }
    let session: AVCaptureSession = {
        let session = AVCaptureSession()
        session.automaticallyConfiguresApplicationAudioSession = false
        return session
    }()
    let audioPipeline = try? PureCinemaAudioPipeline(preferredChannels: 2, sessionMode: .videoRecording)
    let exposureAE: ExposureAEController
    let colorController: CameraColorController
    let photoController = PhotoCaptureOutputController()
    private(set) var captureModality: CaptureModality = .video
    private(set) var useNativePhotoOutput = false
    private(set) var isStandardNaturalColor = false
    private var usesNativeVideoAE: Bool {
        #if H65_LIVE_UI
        let settings = uiExposure ?? ExposureSettings()
        return isStandardNaturalColor && LiveCapturePolicy.usesNativeAutoExposure(settings, isStandardNaturalColor: true)
        #else
        return false
        #endif
    }
    private var usesCustom3APipeline: Bool {
        (captureModality == .video && !usesNativeVideoAE) || (captureModality == .photo && !useNativePhotoOutput)
    }
    let opticalSync = StabilizationOpticalSync()
    let m4Telemetry = M4TelemetryRecorder()
    private var telemetryLifecycle: M4TelemetryLifecycle?
    private var frameDevice: AVCaptureDevice? // frames queue only
    private var whiteBalanceSanitizer = CameraWhiteBalanceSanitizer()
    private var colorTimer: DispatchSourceTimer?
    private var cameraControlBridge: AnyObject?
    var onSystemControlsOverlay: ((Bool) -> Void)?
    var onExposureBiasChanged: ((Double) -> Void)?
    func hardwareControlAudit() async -> [String: String] {
        await withCheckedContinuation { c in queue.async {
            var values = ["shutterAPIAvailable": "false", "sliderSupported": "false"]
            if #available(iOS 17.2, *) { values["shutterAPIAvailable"] = "true" }
            if #available(iOS 18.0, *), let bridge = self.cameraControlBridge as? CameraControlSliderBridge,
               let enabled = bridge.isEnabled {
                values["sliderSupported"] = "true"; values["sliderEnabled"] = String(enabled)
            }
            c.resume(returning: values)
        } }
    }
    func setCameraControlsEnabled(_ enabled: Bool) {
        queue.async {
            if #available(iOS 18.0, *) { (self.cameraControlBridge as? CameraControlSliderBridge)?.setEnabled(enabled && self.exposureAE.recordingToken == nil) }
        }
    }
    private func installCameraControls() {
        if #available(iOS 18.0, *) {
            let bridge = (cameraControlBridge as? CameraControlSliderBridge) ?? CameraControlSliderBridge()
            bridge.onEV = { [weak self] value in
                guard let self, self.exposureAE.recordingToken == nil else { return }
                self.userExposureBiasEV = Double(value)
                self.exposureAE.setUserExposureBiasEV(Double(value))
                self.m4Telemetry.update(["hardwareEV": String(value)])
                self.m4Telemetry.event("hardwareEVChanged")
                #if H65_LIVE_UI
                self.uiExposure?.bias = Double(value)
                #endif
                self.onExposureBiasChanged?(Double(value))
                guard !self.usesCustom3APipeline, let d = self.device else { return }
                do {
                    try d.lockForConfiguration()
                    defer { d.unlockForConfiguration() }
                    let userBiasEV = CameraControlLimits.clamp(Float(self.userExposureBiasEV), lower: d.minExposureTargetBias, upper: d.maxExposureTargetBias)
                    d.setExposureTargetBias(userBiasEV, completionHandler: nil)
                } catch { NSLog("Photo exposure bias failed: %@", String(describing: error)) }
            }
            bridge.onOverlay = { [weak self] in self?.onSystemControlsOverlay?($0) }
            let supported = bridge.install(session: session, queue: queue)
            if supported { bridge.setValue(Float(userExposureBiasEV)) }
            cameraControlBridge = bridge
            m4Telemetry.update(["cameraControlSupported": String(supported)])
        } else { m4Telemetry.update(["cameraControlSupported": "false"]) }
    }
    private var recordingSavedControls: SavedControls?
    private var burstSavedControls: SavedControls?
    private var lockedRecordingToken: UInt64?
    private(set) var isBurstLockActive = false
    private let audioCaptureQueue = DispatchQueue(label: "com.halation65.camera.audio", qos: .userInteractive)
    private var forceVideoOnly = false
    private var audioSetupError = "none"
    private let queue = DispatchQueue(label: "com.halation65.camera.session")
    private let frames = DispatchQueue(label: "com.halation65.camera.frames", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
    private let metadataQueue = DispatchQueue(label: "com.halation65.camera.metadata", qos: .utility)
    #if H65_LIVE_UI
    private var uiExposure: ExposureSettings?
    private var uiAutoWhiteBalance = true
    private var uiManualWhiteBalance: (deviceID: String, temperature: Double, tint: Double)?
    private var subjectAreaObserver: NSObjectProtocol?
    #endif
    private var device: AVCaptureDevice?
    private var selection: CaptureSelection?
    private(set) var systemVideoHDREnabled = false
    private var userExposureBiasEV = 0.0
    private var microphoneInput: AVCaptureDeviceInput?
    private var configuredAudio = false
    private var configurationCount = 0
    private var wakeCount = 0
    private var configuration: [String: String] = [:]
    private var wakeAudit: [String: String] = [:]
    private var admission = CaptureFrameAdmission() // frames queue only
    private var lastVideoPTS: Double? // frames queue only
    private var modalityEpoch: UInt64 = 0 // frames queue only
    private var modalityMaskFramesRemaining = 0 // frames queue only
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
    private var cinemaAWBEnabled = true
    private var cinemaAWBWarmProfile = CinemaAWBWarmProfile.standard
    private var cinemaAWBState = CinemaAWBEstimator.CinemaAWBState()
    private var dampedAWB = DampedAWBController()
    private var dampedAWBSynced = false
    private var lastAwbGridPTS: Double?
    private var awbSyncPTS: Double?
    private var awbApplyStartedAt: Double?
    private struct AgileFocusTracker {
        var accumGyroAngleDeg = 0.0
        var lastMotionUptime: Double?
        var highDiffSince: Double?
    }
    private var agileFocus = AgileFocusTracker()
    // Assigned once before capture; delegate ownership stays in the harness.
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onCameraIntrinsicMatrix: ((matrix_float3x3, CMTime) -> Void)?
    private(set) var latestCameraIntrinsicMatrix: matrix_float3x3?
    var onDrop: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    var onModalityTransitionMask: ((Bool) -> Void)?
    var onChromaTnrResetRequested: ((String) -> Void)?
    var onActiveStabilizationModeChanged: ((AVCaptureVideoStabilizationMode) -> Void)?
    var onRetainedWarmMiredChanged: ((Double) -> Void)?
    var retainedWarmMired: Double {
        queue.sync { cinemaAWBState.smoothedRetainedWarmMired }
    }
    private var stabilizationTier: S9StabilizationTier = .standard

    override init() {
        let ae = ExposureAEController()
        exposureAE = ae
        colorController = CameraColorController(queue: ae.controlQueue)
        super.init()
        #if H65_LIVE_UI
        ae.smoothMode = true
        #endif
        exposureAE.telemetry = m4Telemetry
        telemetryLifecycle = M4TelemetryLifecycle(recorder: m4Telemetry)
        colorController.onTelemetry = { [weak recorder = m4Telemetry] in recorder?.update($0) }
        exposureAE.onRecordingChanged = { [weak self] recording in
            self?.setCameraControlsEnabled(!recording)
            self?.colorController.setRecording(recording)
            self?.m4Telemetry.update(["recording": String(recording)])
            self?.m4Telemetry.event(recording ? "recordTrigger" : "recordRelease", flush: !recording)
        }
        colorController.automaticPublication = { [weak ae] publish in ae?.publishAutomaticColor(action: publish) ?? false }
        audioPipeline?.onPCM = { [weak self] in self?.onAudio?($0) }
        exposureAE.apply = { [weak self] target, context, completion in
            guard let self else { completion(false, .invalid); return }
            self.queue.async { self.applyExposure(target, context: context, completion: completion) }
        }
    }

    deinit {
        #if H65_LIVE_UI
        if let token = subjectAreaObserver { NotificationCenter.default.removeObserver(token) }
        #endif
    }
    func setForceVideoOnly(_ enabled: Bool) async {
        await withCheckedContinuation { c in queue.async { self.forceVideoOnly = enabled; c.resume() } }
    }
    func setBreathingNearScale(_ scale: Float) { queue.async { self.opticalSync.setNearFocusScale(scale) } }
    func useBreathingValidationProfile(_ enabled: Bool) async {
        await withCheckedContinuation { c in queue.async { self.opticalSync.useValidationProfile(enabled); c.resume() } }
    }
    func setFocusPositionForValidation(_ position: Float?) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    guard self.exposureAE.recordingToken == nil, let d = self.device else { throw SetupError.staleRecordingControls }
                    try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                    if let position, position.isFinite, d.isLockingFocusWithCustomLensPositionSupported {
                        d.setFocusModeLocked(lensPosition: min(1, max(0, position)), completionHandler: nil)
                    } else if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }

    struct DiagnosticHardwareSnapshot: Sendable, Codable {
        var iso: Double
        var shutterSeconds: Double
        var aperture: Double
        var wbGainsRGB: [Double]
        var activeFPS: Int
        var physicalDeviceID: String
        var activeColorSpace: String
        var lensPosition: Double
        var minISO: Double
        var maxISO: Double
        var minShutter: Double
        var maxShutter: Double
        var videoStabilizationMode: String
        var isVideoHDREnabled: Bool
        var thermalState: Int
        var isAdjustingExposure: Bool
        var isAdjustingWhiteBalance: Bool
        var droppedFrames: Int
    }

    private var diagnosticFocusRestore: (focusMode: AVCaptureDevice.FocusMode, lensPosition: Float)?
    private var diagnosticLockedControls: SavedControls?
    private var diagnosticDroppedFrameCount = 0

    func resetDiagnosticDroppedFrames() {
        queue.async { self.diagnosticDroppedFrameCount = 0 }
    }

    func diagnosticAccumulatedDroppedFrames() async -> Int {
        await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
            queue.async { c.resume(returning: self.diagnosticDroppedFrameCount) }
        }
    }

    func setDiagnosticCustomAEActive(_ active: Bool) {
        queue.async { self.exposureAE.setActive(active) }
    }

    func diagnosticHardwareSnapshot(droppedFrames: Int = 0) async -> DiagnosticHardwareSnapshot? {
        await withCheckedContinuation { (c: CheckedContinuation<DiagnosticHardwareSnapshot?, Never>) in
            queue.async {
                guard let d = self.device else { c.resume(returning: nil); return }
                let gains = d.deviceWhiteBalanceGains
                let stab = self.output.connection(with: .video)?.activeVideoStabilizationMode
                let snapshot = DiagnosticHardwareSnapshot(
                    iso: Double(d.iso),
                    shutterSeconds: d.exposureDuration.isNumeric ? d.exposureDuration.seconds : 0,
                    aperture: Double(d.lensAperture),
                    wbGainsRGB: [Double(gains.redGain), Double(gains.greenGain), Double(gains.blueGain)],
                    activeFPS: Int(round(1.0 / max(d.activeVideoMinFrameDuration.seconds, 1e-6))),
                    physicalDeviceID: d.uniqueID,
                    activeColorSpace: String(describing: d.activeColorSpace),
                    lensPosition: Double(d.lensPosition),
                    minISO: Double(d.activeFormat.minISO),
                    maxISO: Double(d.activeFormat.maxISO),
                    minShutter: d.activeFormat.minExposureDuration.isNumeric ? d.activeFormat.minExposureDuration.seconds : 0,
                    maxShutter: d.activeFormat.maxExposureDuration.isNumeric ? d.activeFormat.maxExposureDuration.seconds : 0,
                    videoStabilizationMode: stab.map { String(describing: $0) } ?? "unknown",
                    isVideoHDREnabled: d.isVideoHDREnabled,
                    thermalState: ProcessInfo.processInfo.thermalState.rawValue,
                    isAdjustingExposure: d.isAdjustingExposure,
                    isAdjustingWhiteBalance: d.isAdjustingWhiteBalance,
                    droppedFrames: droppedFrames)
                c.resume(returning: snapshot)
            }
        }
    }

    func lockDiagnosticHardware(iso: Float?, shutterSeconds: Double?, wbGains: AVCaptureDevice.WhiteBalanceGains?,
                                lensPosition: Float) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    guard self.exposureAE.recordingToken == nil, let d = self.device else { throw SetupError.staleRecordingControls }
                    if self.diagnosticLockedControls == nil {
                        let gains = d.deviceWhiteBalanceGains
                        self.diagnosticLockedControls = SavedControls(iso: d.iso, duration: d.exposureDuration, lensPosition: d.lensPosition,
                            gains: gains, exposureMode: d.exposureMode, whiteBalanceMode: d.whiteBalanceMode, focusMode: d.focusMode)
                    }
                    if iso != nil || shutterSeconds != nil { self.exposureAE.setActive(false) }
                    try d.lockForConfiguration()
                    defer { d.unlockForConfiguration() }
                    if let shutterSeconds, let iso {
                        let duration = CMTime(seconds: shutterSeconds, preferredTimescale: 1_000_000_000)
                        let clampedISO = CameraControlLimits.clamp(iso, lower: d.activeFormat.minISO, upper: d.activeFormat.maxISO)
                        if d.isExposureModeSupported(.custom) {
                            d.setExposureModeCustom(duration: duration, iso: clampedISO, completionHandler: nil)
                        }
                    }
                    if let wbGains, d.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                        d.setWhiteBalanceModeLocked(with: wbGains, completionHandler: nil)
                    }
                    if d.isLockingFocusWithCustomLensPositionSupported {
                        if self.diagnosticFocusRestore == nil {
                            self.diagnosticFocusRestore = (d.focusMode, d.lensPosition)
                        }
                        d.setFocusModeLocked(lensPosition: min(1, max(0, lensPosition)), completionHandler: nil)
                    }
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }

    func restoreDiagnosticFocus() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async {
                guard let saved = self.diagnosticFocusRestore, let d = self.device else {
                    c.resume()
                    return
                }
                do {
                    try d.lockForConfiguration()
                    defer { d.unlockForConfiguration() }
                    if d.isFocusModeSupported(saved.focusMode) { d.focusMode = saved.focusMode }
                    if saved.focusMode == .locked, d.isLockingFocusWithCustomLensPositionSupported {
                        d.setFocusModeLocked(lensPosition: CameraControlLimits.clamp(saved.lensPosition, lower: 0, upper: 1),
                                               completionHandler: nil)
                    }
                } catch {}
                self.diagnosticFocusRestore = nil
                c.resume()
            }
        }
    }

    func restoreDiagnosticHardware() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async {
                guard let saved = self.diagnosticLockedControls, let d = self.device else {
                    c.resume()
                    return
                }
                do {
                    try d.lockForConfiguration()
                    defer { d.unlockForConfiguration() }
                    if saved.whiteBalanceMode == .locked {
                        d.setWhiteBalanceModeLocked(with: saved.gains, completionHandler: nil)
                    } else if d.isWhiteBalanceModeSupported(saved.whiteBalanceMode) {
                        d.whiteBalanceMode = saved.whiteBalanceMode
                    }
                    if d.isExposureModeSupported(saved.exposureMode) { d.exposureMode = saved.exposureMode }
                    if d.isFocusModeSupported(saved.focusMode) { d.focusMode = saved.focusMode }
                } catch {}
                self.diagnosticLockedControls = nil
                c.resume()
            }
        }
    }

    func reconfigureDiagnosticFrameRate(_ fps: Int) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    guard let d = self.device else { throw SetupError.unavailableSelection }
                    let ranges = d.activeFormat.videoSupportedFrameRateRanges
                    guard ranges.contains(where: { $0.minFrameRate <= Double(fps) && $0.maxFrameRate >= Double(fps) }) else {
                        throw SetupError.unavailableSelection
                    }
                    let targetDuration = CMTime(value: 1, timescale: Int32(fps))
                    try d.lockForConfiguration()
                    defer { d.unlockForConfiguration() }
                    if d.exposureMode == .custom, d.exposureDuration.isNumeric,
                       CMTimeCompare(d.exposureDuration, targetDuration) > 0 {
                        let clampedDuration = CMTimeMaximum(d.activeFormat.minExposureDuration,
                            CMTimeMinimum(d.exposureDuration, targetDuration))
                        let iso = CameraControlLimits.clamp(d.iso, lower: d.activeFormat.minISO, upper: d.activeFormat.maxISO)
                        d.setExposureModeCustom(duration: clampedDuration, iso: iso, completionHandler: nil)
                    }
                    let maxDuration = d.activeVideoMaxFrameDuration
                    let lowering = maxDuration.isValid && CMTimeCompare(targetDuration, maxDuration) > 0
                    if lowering {
                        d.activeVideoMaxFrameDuration = targetDuration
                        d.activeVideoMinFrameDuration = targetDuration
                    } else {
                        d.activeVideoMinFrameDuration = targetDuration
                        d.activeVideoMaxFrameDuration = targetDuration
                    }
                    if let selection = self.selection {
                        self.selection = CaptureSelection(deviceID: selection.deviceID, formatIndex: selection.formatIndex,
                            fps: fps, tier: selection.tier, forceTierBMock: selection.forceTierBMock, resolution: selection.resolution)
                        let limits = AEHardwareLimits(minISO: Double(d.activeFormat.minISO), maxISO: Double(d.activeFormat.maxISO),
                            minSeconds: d.activeFormat.minExposureDuration.seconds,
                            maxSeconds: min(d.activeFormat.maxExposureDuration.seconds, targetDuration.seconds))
                        let seconds = d.exposureDuration.isNumeric ? d.exposureDuration.seconds : limits.minSeconds
                        let initial = AEExposure(seconds: min(limits.maxSeconds, max(limits.minSeconds, seconds)),
                            iso: Double(CameraControlLimits.clamp(Float(d.iso), lower: d.activeFormat.minISO, upper: d.activeFormat.maxISO)))
                        self.frames.sync { self.admission.fps = fps }
                        self.exposureAE.configure(mode: AEInputMode(rawValue: selection.tier.idtMode)!, fps: fps,
                            limits: limits, initial: initial)
                    }
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }
    // Trigger path: a tiny atomic epoch change, with no controlQueue/sessionQueue
    // barrier and no device calls on the caller (including the main thread).
    func beginRecordingControlLock() -> UInt64 { exposureAE.setRecording(true) }
    func lockRecordingControls(token: UInt64, completion: @escaping (Error?) -> Void) {
        queue.async {
            do { try self.lockRecordingControlsNow(token: token); completion(nil) }
            catch { completion(error) }
        }
    }
    func endRecordingControls(token: UInt64, completion: @escaping () -> Void) {
        queue.async {
            guard self.exposureAE.recordingToken == token else { completion(); return }
            self.restoreRecordingControls()
            self.exposureAE.setRecording(false)
            if self.exposureAE.recordingLocksExposure, self.session.isRunning, self.savedControls == nil {
                do { try self.configureExposureAE() }
                catch { self.exposureAE.setActive(false) }
            }
            completion()
        }
    }
    private func lockRecordingControlsNow(token: UInt64) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        guard exposureAE.recordingToken == token, let d = device, savedControls == nil else { throw SetupError.staleRecordingControls }
        if lockedRecordingToken == token { return }
        guard d.isExposureModeSupported(.custom), d.isWhiteBalanceModeSupported(.locked),
              d.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
              let gains = whiteBalanceSanitizer.sanitize(d.deviceWhiteBalanceGains, device: d) else { throw SetupError.invalidWhiteBalance }
        let previous = SavedControls(iso: d.iso, duration: d.exposureDuration, lensPosition: d.lensPosition,
            gains: gains, exposureMode: d.exposureMode, whiteBalanceMode: d.whiteBalanceMode, focusMode: d.focusMode)
        let committed = exposureAE.lastCommittedExposure
        let iso = CameraControlLimits.clamp(Float(committed?.iso ?? Double(d.iso)), lower: d.activeFormat.minISO, upper: d.activeFormat.maxISO)
        var duration = committed.map { CMTime(seconds: $0.seconds, preferredTimescale: 1_000_000_000) } ?? d.exposureDuration
        if !duration.isNumeric || CMTimeCompare(duration, d.activeFormat.minExposureDuration) < 0 { duration = d.activeFormat.minExposureDuration }
        let maximum = CMTimeMinimum(d.activeFormat.maxExposureDuration, d.activeVideoMinFrameDuration)
        if CMTimeCompare(duration, maximum) > 0 { duration = maximum }
        try d.lockForConfiguration()
        defer { d.unlockForConfiguration() }
        guard exposureAE.recordingToken == token else { throw SetupError.staleRecordingControls }
        #if H65_LIVE_UI
        let settings = uiExposure ?? ExposureSettings()
        if usesCustom3APipeline, LiveCapturePolicy.shouldLockExposureDuringRecording(settings) {
            d.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
        }
        if !isStandardNaturalColor || !uiAutoWhiteBalance {
            d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        }
        if d.isFocusModeSupported(.continuousAutoFocus) {
            d.focusMode = .continuousAutoFocus
            exposureAE.setMeteringPoint(nil)
        } else if d.focusMode == .locked {
            if d.isFocusModeSupported(.locked) {
                if d.isLockingFocusWithCustomLensPositionSupported {
                    d.setFocusModeLocked(lensPosition: CameraControlLimits.clamp(d.lensPosition, lower: 0, upper: 1), completionHandler: nil)
                } else { d.focusMode = .locked }
            }
        }
        applySmoothAutoFocusPolicy(device: d, recording: true)
        #else
        if exposureAE.recordingLocksExposure {
            d.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
        }
        d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        if d.isFocusModeSupported(.locked) {
            if d.isLockingFocusWithCustomLensPositionSupported {
                d.setFocusModeLocked(lensPosition: CameraControlLimits.clamp(d.lensPosition, lower: 0, upper: 1), completionHandler: nil)
            } else { d.focusMode = .locked }
        }
        #endif
        recordingSavedControls = previous; lockedRecordingToken = token
    }
    private func restoreRecordingControls() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let saved = recordingSavedControls, let d = device else { return }
        do {
            try d.lockForConfiguration()
            defer { d.unlockForConfiguration() }
            if saved.whiteBalanceMode == .locked {
                d.setWhiteBalanceModeLocked(with: saved.gains, completionHandler: nil)
            } else if d.isWhiteBalanceModeSupported(saved.whiteBalanceMode) {
                d.whiteBalanceMode = saved.whiteBalanceMode
            }
            if d.isFocusModeSupported(saved.focusMode) { d.focusMode = saved.focusMode }
            if d.focusMode == .continuousAutoFocus { exposureAE.setMeteringPoint(nil) }
            applySmoothAutoFocusPolicy(device: d, recording: false)
            // Background sleep may have snapshotted the recording lock. Carry
            // the pre-recording WB/AF modes into that snapshot before wake.
            if let sleep = savedControls {
                savedControls = SavedControls(iso: sleep.iso, duration: sleep.duration, lensPosition: sleep.lensPosition,
                    gains: sleep.gains, exposureMode: sleep.exposureMode,
                    whiteBalanceMode: saved.whiteBalanceMode, focusMode: saved.focusMode)
            }
            recordingSavedControls = nil; lockedRecordingToken = nil
        } catch { NSLog("Recording controls restore failed: %@", String(describing: error)) }
    }
    private func startColorObservations() {
        stopColorObservations()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            guard let self, self.session.isRunning, self.savedControls == nil,
                  let d = self.device, let gains = self.whiteBalanceSanitizer.sanitize(d.deviceWhiteBalanceGains, device: d) else { return }
            if self.usesCustom3APipeline && d.focusMode == .continuousAutoFocus { self.exposureAE.setMeteringPoint(nil) }
            let wb = d.temperatureAndTintValues(for: gains)
            let cct = wb.temperature
            let optical = self.opticalSync.snapshot
            let pts = self.frames.sync { self.lastVideoPTS }
            let motion = MotionTelemetryService.shared.snapshot(at: ProcessInfo.processInfo.systemUptime)
            self.m4Telemetry.sampleHardware(["pts": pts.map { String($0) } ?? "", "iso": String(d.iso), "shutter": String(d.exposureDuration.seconds),
                "aperture": String(d.lensAperture), "controlEpoch": String(self.exposureAE.currentControlEpoch),
                "rawCCT": cct.isFinite ? String(cct) : "", "rawTint": wb.tint.isFinite ? String(wb.tint) : "", "wbR": String(gains.redGain),
                "wbG": String(gains.greenGain), "wbB": String(gains.blueGain), "maxWhiteBalanceGain": String(d.maxWhiteBalanceGain), "focalScale": String(optical.focalScale),
                "lensPosition": String(optical.lensPosition), "physicalDeviceID": optical.deviceID,
                "autofocusSupported": String(optical.autofocusSupported), "profileSource": optical.profileSource,
                "activeStabilizationMode": String(optical.activeStabilizationMode),
                "actualThermalState": String(ProcessInfo.processInfo.thermalState.rawValue), "gyroMag": motion.map { String($0.rotationMagnitude) } ?? ""])
            self.colorController.observe(CameraIlluminanceSample(aperture: Double(d.lensAperture),
                shutterSeconds: d.exposureDuration.seconds, iso: Double(d.iso), cctKelvin: Double(cct)))
            self.evaluateAgileContinuousFocus(motion: motion, lensPosition: optical.lensPosition,
                now: ProcessInfo.processInfo.systemUptime)
        }
        colorTimer = timer; timer.resume()
    }
    private func stopColorObservations() { colorTimer?.setEventHandler {}; colorTimer?.cancel(); colorTimer = nil }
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
                    adjustingExposure: (self.device?.isAdjustingExposure ?? true) || self.exposureAE.isAdjustingExposure,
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

    func probe(useCache: Bool = false) async -> CapabilityReport {
        await withCheckedContinuation { continuation in
            queue.async {
                if useCache, let cached = CapabilityProbe.loadCachedReport() {
                    continuation.resume(returning: cached)
                    return
                }
                let report = useCache ? CapabilityProbe.runForLive() : CapabilityProbe.runDiagnostic()
                CapabilityProbe.saveCachedReport(report)
                continuation.resume(returning: report)
            }
        }
    }

    func start(selection: CaptureSelection, audioEnabled: Bool = false, enableSystemVideoHDR: Bool = false) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    self.exposureAE.setActive(false)
                    let result = try self.configure(selection, audioEnabled: audioEnabled, enableSystemVideoHDR: enableSystemVideoHDR)
                    self.installCameraControls()
                    if self.exposureAE.recordingToken == nil { self.restoreRecordingControls() }
                    if !self.session.isRunning { self.session.startRunning() }
                    self.exposureAE.setActive(true)
                    try self.configureExposureAE()
                    if let token = self.exposureAE.recordingToken { try self.lockRecordingControlsNow(token: token) }
                    self.startColorObservations()
                    MotionTelemetryService.shared.setActive(true)
                    let stabilization: Int? = {
                        guard let device = self.device,
                              let connection = self.output.connection(with: .video) else { return nil }
                        return Int(self.applyVideoStabilization(
                            tier: self.stabilizationTier, device: device, videoOutputConnection: connection).rawValue)
                    }()
                    if stabilization == nil { self.opticalSync.readBackStabilization(-1) }
                    self.m4Telemetry.event("captureStart")
                    continuation.resume(returning: result.merging([
                        "activeStabilizationMode": stabilization.map(String.init) ?? "unavailable"
                    ]) { _, new in new })
                } catch {
                    self.exposureAE.setActive(false)
                    self.stopColorObservations()
                    MotionTelemetryService.shared.setActive(false)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.exposureAE.setActive(false)
                self.stopColorObservations()
                MotionTelemetryService.shared.setActive(false)
                if self.session.isRunning { self.session.stopRunning() }
                self.frames.sync { self.admission.state = .deepSleepStopped }
                self.audioCaptureQueue.sync {}
                continuation.resume()
            }
        }
    }

    func setPowerState(_ state: StreamPowerState) async {
        await withCheckedContinuation { c in
            queue.async {
                self.exposureAE.setRecording(state == .recordingDualOut)
                if let token = self.exposureAE.recordingToken {
                    do { try self.lockRecordingControlsNow(token: token) }
                    catch { NSLog("Recording control lock failed: %@", String(describing: error)) }
                } else { self.restoreRecordingControls() }
                self.exposureAE.setActive(state != .deepSleepStopped)
                MotionTelemetryService.shared.setActive(state != .deepSleepStopped)
                self.frames.async { self.admission.state = state; c.resume() }
            }
        }
    }

    func setPreviewDeliverySuspended(_ suspended: Bool) async {
        await withCheckedContinuation { c in
            frames.async {
                if suspended {
                    if self.admission.state == .activeIdle || self.admission.state == .lightSleep30Hz {
                        self.admission.state = .previewSuspended
                    }
                } else if self.admission.state == .previewSuspended {
                    self.admission.state = .activeIdle
                }
                c.resume()
            }
        }
    }

    func nativePreviewFrameRate() async -> Int {
        await withCheckedContinuation { c in
            frames.async { c.resume(returning: max(1, self.admission.fps)) }
        }
    }

    func suspendForDeepSleep() async {
        await withCheckedContinuation { c in
            queue.async {
                self.exposureAE.setActive(false)
                self.stopColorObservations()
                MotionTelemetryService.shared.setActive(false)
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
                    guard let gains = self.whiteBalanceSanitizer.sanitize(saved.gains, device: d) else { throw SetupError.invalidWhiteBalance }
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
                // Keep AE paused until finishWake releases the saved controls.
                self.exposureAE.setActive(true, waking: true)
                self.startColorObservations()
                MotionTelemetryService.shared.setActive(true)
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
                    // Wake already restored the saved custom duration/ISO.
                    // Resume S9 from that exposure without enabling system AE.
                    if saved.whiteBalanceMode != .locked, d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        d.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                    if saved.focusMode != .locked, d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                    self.wakeAudit["automaticControlsRestored"] = "true"
                    self.savedControls = nil
                    self.exposureAE.setActive(true)
                    try self.configureExposureAE(takeOwnership: false)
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

    private func configureExposureAE(takeOwnership: Bool = true) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let d = device, let selection else { return }
        if !usesCustom3APipeline {
            exposureAE.setActive(false)
            guard d.isExposureModeSupported(.continuousAutoExposure) else { return }
            try d.lockForConfiguration()
            defer { d.unlockForConfiguration() }
            applySmoothAutoFocusPolicy(device: d, recording: exposureAE.recordingToken != nil)
            d.exposureMode = .continuousAutoExposure
            let userBiasEV = CameraControlLimits.clamp(Float(userExposureBiasEV), lower: d.minExposureTargetBias, upper: d.maxExposureTargetBias)
            d.setExposureTargetBias(userBiasEV, completionHandler: nil)
            return
        }
        let nativeLimits = AEHardwareLimits(minISO: Double(d.activeFormat.minISO), maxISO: Double(d.activeFormat.maxISO),
            minSeconds: d.activeFormat.minExposureDuration.seconds,
            maxSeconds: min(d.activeFormat.maxExposureDuration.seconds, d.activeVideoMinFrameDuration.seconds))
        let committed = exposureAE.recordingToken != nil ? exposureAE.lastCommittedExposure : nil
        let seconds = committed?.seconds ?? (d.exposureDuration.isNumeric ? d.exposureDuration.seconds : nativeLimits.minSeconds)
        let nativeInitial = AEExposure(seconds: min(nativeLimits.maxSeconds, max(nativeLimits.minSeconds, seconds)),
            iso: Double(CameraControlLimits.clamp(Float(committed?.iso ?? Double(d.iso)), lower: d.activeFormat.minISO, upper: d.activeFormat.maxISO)))
        #if H65_LIVE_UI
        let settings = uiExposure ?? ExposureSettings()
        exposureAE.setRecordingLocksExposure(LiveCapturePolicy.shouldLockExposureDuringRecording(settings))
        let configured = LiveCapturePolicy.exposure(settings, hardware: nativeLimits, current: nativeInitial)
        let limits = configured.limits, initial = configured.initial
        #else
        let limits = nativeLimits, initial = nativeInitial
        #endif
        exposureAE.setPhotoMode(captureModality == .photo && !useNativePhotoOutput)
        // Take ownership even if the first histogram is already in the deadband;
        // system continuous AE must not keep competing with our custom loop.
        if takeOwnership {
            guard d.isExposureModeSupported(.custom) else { throw SetupError.unavailableSelection }
            try d.lockForConfiguration()
            defer { d.unlockForConfiguration() }
            applySmoothAutoFocusPolicy(device: d, recording: exposureAE.recordingToken != nil)
            var duration = CMTime(seconds: initial.seconds, preferredTimescale: 1_000_000_000)
            if CMTimeCompare(duration, d.activeFormat.minExposureDuration) < 0 { duration = d.activeFormat.minExposureDuration }
            let maximum = CMTimeMinimum(d.activeFormat.maxExposureDuration, d.activeVideoMinFrameDuration)
            if CMTimeCompare(duration, maximum) > 0 { duration = maximum }
            let context = exposureAE.configure(mode: AEInputMode(rawValue: selection.tier.idtMode)!, fps: selection.fps,
                limits: limits, initial: initial, waitForInitialSync: true)
            let deviceClock = output.connection(with: .video)?.inputPorts.first(where: { $0.mediaType == .video })?.clock
            let sessionClock = session.synchronizationClock
            d.setExposureModeCustom(duration: duration, iso: Float(initial.iso)) { [weak self] sync in
                let converted: CMTime
                if sync.isNumeric, let deviceClock, let sessionClock {
                    converted = CMSyncConvertTime(sync, from: deviceClock, to: sessionClock)
                } else { converted = .invalid }
                self?.exposureAE.initialExposureDidApply(converted, context: context)
            }
        } else {
            exposureAE.configure(mode: AEInputMode(rawValue: selection.tier.idtMode)!, fps: selection.fps,
                limits: limits, initial: initial)
        }
    }

    private func applyExposure(_ target: AEExposure, context: ExposureAEController.Context,
                               completion: @escaping (Bool, CMTime) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard usesCustom3APipeline, exposureAE.accepts(context), session.isRunning, savedControls == nil,
              let d = device, d.isExposureModeSupported(.custom),
              target.seconds.isFinite, target.iso.isFinite else { completion(false, .invalid); return }
        do {
            try d.lockForConfiguration()
            defer { d.unlockForConfiguration() }
            let iso = CameraControlLimits.clamp(Float(target.iso), lower: d.activeFormat.minISO, upper: d.activeFormat.maxISO)
            var duration = CMTime(seconds: target.seconds, preferredTimescale: 1_000_000_000)
            if CMTimeCompare(duration, d.activeFormat.minExposureDuration) < 0 { duration = d.activeFormat.minExposureDuration }
            let maximum = CMTimeMinimum(d.activeFormat.maxExposureDuration, d.activeVideoMinFrameDuration)
            if CMTimeCompare(duration, maximum) > 0 { duration = maximum }
            guard exposureAE.claimHardwareTarget(AEExposure(seconds: duration.seconds, iso: Double(iso)), context: context) else {
                completion(false, .invalid); return
            }
            let deviceClock = output.connection(with: .video)?.inputPorts.first(where: { $0.mediaType == .video })?.clock
            let sessionClock = session.synchronizationClock
            d.setExposureModeCustom(duration: duration, iso: iso) { sync in
                guard sync.isNumeric, let deviceClock, let sessionClock else { completion(true, .invalid); return }
                let converted = CMSyncConvertTime(sync, from: deviceClock, to: sessionClock)
                completion(true, converted.isNumeric ? converted : .invalid)
            }
        } catch { completion(false, .invalid) }
    }

    // Update audio on an already running preview without restarting AE/AWB.
    func configureAudioCapture(enabled: Bool) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in queue.async {
            do {
                guard let selection = self.selection else { throw SetupError.unavailableSelection }
                _ = try self.configure(selection, audioEnabled: enabled, enableSystemVideoHDR: self.systemVideoHDREnabled)
                c.resume()
            } catch { c.resume(throwing: error) }
        } }
    }

    func setSystemVideoHDREnabled(_ enabled: Bool) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in queue.async {
            do {
                guard let selection = self.selection else { throw SetupError.unavailableSelection }
                _ = try self.configure(selection, audioEnabled: self.configuredAudio, enableSystemVideoHDR: enabled)
                c.resume()
            } catch { c.resume(throwing: error) }
        } }
    }

    private func configure(_ selection: CaptureSelection, audioEnabled requestedAudio: Bool, enableSystemVideoHDR: Bool) throws -> [String: String] {
        self.systemVideoHDREnabled = enableSystemVideoHDR
        // Respect mute as well as permission; denied audio never blocks video.
        var audioEnabled = requestedAudio && !forceVideoOnly && audioPipeline != nil &&
            AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if audioEnabled, let pipeline = audioPipeline {
            let front = CapabilityProbe.physicalDevices.first(where: { $0.uniqueID == selection.deviceID })?.position == .front
            do { try pipeline.prepareSession(front: front); audioSetupError = "none" }
            catch { audioSetupError = String(describing: error); audioEnabled = false }
        }
        if self.selection == selection, let device = self.device {
            if device.automaticallyAdjustsVideoHDREnabled != enableSystemVideoHDR {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if enableSystemVideoHDR {
                    device.automaticallyAdjustsVideoHDREnabled = true
                } else {
                    device.automaticallyAdjustsVideoHDREnabled = false
                    if device.activeFormat.isVideoHDRSupported {
                        device.isVideoHDREnabled = false
                    }
                    device.activeColorSpace = selection.tier.colorSpace
                    try Self.validateAppliedColorSpace(expected: selection.tier.colorSpace, actual: device.activeColorSpace)
                }
                configuration["activeColorSpace"] = String(describing: device.activeColorSpace)
            }
            if configuredAudio != audioEnabled {
                session.beginConfiguration()
                defer { session.commitConfiguration() }
                try configureAudio(enabled: audioEnabled)
                configurationCount += 1
            }
            configuration["audioEnabled"] = String(audioEnabled)
            if let connection = output.connection(with: .video) {
                let active = applyVideoStabilization(tier: stabilizationTier, device: device, videoOutputConnection: connection)
                configuration["activeStabilizationMode"] = String(active.rawValue)
            }
            frames.sync { admission.state = .activeIdle }
            return configuration
        }
        guard let device = CapabilityProbe.physicalDevices.first(where: { $0.uniqueID == selection.deviceID }),
              !device.isVirtualDevice, [24, 30, 60].contains(selection.fps),
              (!selection.forceTierBMock || selection.tier == .b),
              device.formats.indices.contains(selection.formatIndex) else { throw SetupError.unavailableSelection }
        let format = device.formats[selection.formatIndex]
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let front = device.position == .front
        guard size.width == selection.width, size.height == selection.height,
              format.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Double(selection.fps) && $0.maxFrameRate >= Double(selection.fps) }),
              (front || format.isVideoStabilizationModeSupported(.standard)),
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
        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            if metadataOutput.availableMetadataObjectTypes.contains(.face) {
                metadataOutput.metadataObjectTypes = [.face]
                metadataOutput.setMetadataObjectsDelegate(self, queue: metadataQueue)
            }
        }
        session.sessionPreset = .inputPriority
        try configureAudio(enabled: audioEnabled)
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        try Self.applyVideoHardwareConfiguration(
            to: device,
            format: format,
            expectedColorSpace: selection.tier.colorSpace,
            fps: selection.fps,
            enableSystemVideoHDR: enableSystemVideoHDR)
        guard output.availableVideoPixelFormatTypes.contains(selection.tier.pixelFormat) else {
            throw SetupError.pixelFormatRejected
        }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: selection.tier.pixelFormat,
                                kCVPixelBufferMetalCompatibilityKey as String: true]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frames)
        guard let connection = output.connection(with: .video) else {
            throw SetupError.connectionRejected
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        if !front {
            guard connection.isVideoStabilizationSupported else { throw SetupError.connectionRejected }
        }
        let activeStabilization = applyVideoStabilization(
            tier: stabilizationTier, device: device, videoOutputConnection: connection)
        if connection.isCameraIntrinsicMatrixDeliverySupported {
            connection.isCameraIntrinsicMatrixDeliveryEnabled = true
        }
        if self.device?.uniqueID != device.uniqueID {
            #if H65_LIVE_UI
            removeSubjectAreaObserver()
            #endif
            whiteBalanceSanitizer = CameraWhiteBalanceSanitizer()
            cinemaAWBState = CinemaAWBEstimator.CinemaAWBState()
            onRetainedWarmMiredChanged?(0.0)
            dampedAWBSynced = false
            lastAwbGridPTS = nil
            exposureAE.updateDetectedFaces([])
        }
        exposureAE.clearCommittedExposure()
        exposureAE.setMeteringPoint(nil)
        exposureAE.setLensAperture(Double(device.lensAperture))
        recordingSavedControls = nil; lockedRecordingToken = nil
        self.device = device; self.selection = selection
        self.captureModality = .video
        opticalSync.configure(deviceID: device.uniqueID,
            autofocusSupported: device.isFocusModeSupported(.autoFocus) || device.isFocusModeSupported(.continuousAutoFocus))
        colorController.configure(mode: AEInputMode(rawValue: selection.tier.idtMode)!)
        savedControls = nil; wakeAudit = [:]; configurationCount += 1
        frames.sync { frameDevice = device; admission.fps = selection.fps; admission.state = .activeIdle }
        configuration = ["deviceID": device.uniqueID, "formatIndex": String(selection.formatIndex),
                "captureDimensions": "\(selection.width)x\(selection.height)",
                "tier": selection.tier.rawValue, "fps": String(selection.fps),
                "pixelFormat": fourCC(selection.tier.pixelFormat),
                "isVirtualDevice": String(device.isVirtualDevice), "forceTierBMock": String(selection.forceTierBMock),
                "activeColorSpace": String(describing: device.activeColorSpace),
                "audioEnabled": String(audioEnabled),
                "cameraIntrinsicMatrixDeliveryEnabled": String(connection.isCameraIntrinsicMatrixDeliveryEnabled),
                "clock": "audio/video from same AVCaptureSession; original capture PTS",
                "activeStabilizationMode": String(activeStabilization.rawValue)]
        return configuration
    }

    private func configureAudio(enabled: Bool) throws {
        audioOutput.setSampleBufferDelegate(nil, queue: nil)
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

    static func decodeCameraIntrinsicMatrix(from data: Data) -> matrix_float3x3? {
        guard data.count >= MemoryLayout<matrix_float3x3>.size else { return nil }
        return data.withUnsafeBytes { $0.loadUnaligned(as: matrix_float3x3.self) }
    }

    static func extractCameraIntrinsicMatrix(from sampleBuffer: CMSampleBuffer) -> matrix_float3x3? {
        guard let data = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data else { return nil }
        return decodeCameraIntrinsicMatrix(from: data)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output === audioOutput { onAudio?(sampleBuffer) }
        else if admission.admit() {
            if let frameDevice { opticalSync.sample(position: frameDevice.lensPosition, uptime: ProcessInfo.processInfo.systemUptime) }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            lastVideoPTS = CMTimeGetSeconds(pts)
            if let matrix = Self.extractCameraIntrinsicMatrix(from: sampleBuffer) {
                latestCameraIntrinsicMatrix = matrix
                onCameraIntrinsicMatrix?(matrix, pts)
            }
            onFrame?(sampleBuffer)
            if modalityMaskFramesRemaining > 0 {
                modalityMaskFramesRemaining -= 1
                if modalityMaskFramesRemaining == 0 {
                    let epoch = modalityEpoch
                    let fadeOut = onModalityTransitionMask
                    queue.async {
                        let latest = self.frames.sync { self.modalityEpoch }
                        guard latest == epoch else { return }
                        fadeOut?(false)
                    }
                }
            }
        }
    }
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        diagnosticDroppedFrameCount += 1
        onDrop?(sampleBuffer)
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                          from connection: AVCaptureConnection) {
        let boxes: [AEFaceBox] = metadataObjects.compactMap { object in
            guard let face = object as? AVMetadataFaceObject else { return nil }
            return AEFaceBox(id: face.faceID,
                x: Double(face.bounds.origin.x), y: Double(face.bounds.origin.y),
                width: Double(face.bounds.size.width), height: Double(face.bounds.size.height))
        }
        exposureAE.updateDetectedFaces(boxes)
    }

    func setStabilizationTier(_ tier: S9StabilizationTier) {
        queue.async {
            self.stabilizationTier = tier
            guard let device = self.device,
                  let connection = self.output.connection(with: .video) else { return }
            _ = self.applyVideoStabilization(tier: tier, device: device, videoOutputConnection: connection)
            self.requestChromaTnrReset(reason: "stabilization_tier_changed")
        }
    }

    func requestChromaTnrReset(reason: String) {
        onChromaTnrResetRequested?(reason)
    }

    private func reapplyVideoStabilizationIfPossible() {
        guard let device = device,
              let connection = output.connection(with: .video) else { return }
        _ = applyVideoStabilization(tier: stabilizationTier, device: device, videoOutputConnection: connection)
    }

    @discardableResult
    func applyVideoStabilization(
        tier: S9StabilizationTier,
        device: AVCaptureDevice,
        videoOutputConnection: AVCaptureConnection
    ) -> AVCaptureVideoStabilizationMode {
        let candidates: [AVCaptureVideoStabilizationMode]
        switch tier {
        case .off:
            candidates = [.off]
        case .standard:
            candidates = [.standard, .off]
        case .active:
            if #available(iOS 18.0, *) {
                candidates = [.cinematicExtendedEnhanced, .cinematicExtended, .cinematic, .standard, .off]
            } else {
                candidates = [.cinematicExtended, .cinematic, .standard, .off]
            }
        }
        let format = device.activeFormat
        let resolved = candidates.first { mode in
            videoOutputConnection.isVideoStabilizationSupported && format.isVideoStabilizationModeSupported(mode)
        } ?? .off
        if videoOutputConnection.preferredVideoStabilizationMode != resolved {
            videoOutputConnection.preferredVideoStabilizationMode = resolved
            requestChromaTnrReset(reason: "stabilization_mode_changed")
        }
        let active = videoOutputConnection.activeVideoStabilizationMode
        opticalSync.readBackStabilization(active.rawValue)
        onActiveStabilizationModeChanged?(active)
        return active
    }

    func setStandardNaturalColor(_ enabled: Bool) {
        queue.async {
            guard self.isStandardNaturalColor != enabled else { return }
            self.isStandardNaturalColor = enabled
            if enabled {
                self.clearRetainedWarmMiredAndNotify()
            }
            self.dampedAWBSynced = false
            self.lastAwbGridPTS = nil
            self.awbSyncPTS = nil
            self.awbApplyStartedAt = nil
            guard self.session.isRunning, self.savedControls == nil, self.exposureAE.recordingToken == nil else { return }
            if !enabled {
                self.exposureAE.setActive(true)
            }
            do { try self.configureExposureAE() }
            catch { NSLog("Standard color AE reconfigure failed: %@", String(describing: error)) }
            #if H65_LIVE_UI
            if self.uiAutoWhiteBalance, let d = self.device {
                do {
                    try d.lockForConfiguration()
                    defer { d.unlockForConfiguration() }
                    if enabled || !self.cinemaAWBEnabled {
                        if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                            d.whiteBalanceMode = .continuousAutoWhiteBalance
                        }
                    } else {
                        self.lockCinemaWhiteBalanceIfSupported(device: d)
                    }
                } catch { NSLog("Standard color WB reconfigure failed: %@", String(describing: error)) }
            }
            #endif
        }
    }

    func setCinemaAWBWarmProfile(_ profile: CinemaAWBWarmProfile) {
        queue.async { self.cinemaAWBWarmProfile = profile }
    }

    func setCinemaAWBEnabled(_ enabled: Bool) {
        queue.async {
            self.cinemaAWBEnabled = enabled
            if enabled {
                self.dampedAWBSynced = false
                self.lastAwbGridPTS = nil
                self.awbSyncPTS = nil
                self.awbApplyStartedAt = nil
            } else {
                self.clearRetainedWarmMiredAndNotify()
            }
            #if H65_LIVE_UI
            guard !self.isStandardNaturalColor, self.uiAutoWhiteBalance, let d = self.device else { return }
            do {
                try d.lockForConfiguration()
                defer { d.unlockForConfiguration() }
                if enabled { self.lockCinemaWhiteBalanceIfSupported(device: d) }
                else if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    d.whiteBalanceMode = .continuousAutoWhiteBalance
                }
            } catch {}
            #endif
        }
    }

    func submitAwbGrid(_ grid: [SIMD4<Float>], pts: CMTime) {
        queue.async { [weak self] in
            guard let self else { return }
            #if H65_LIVE_UI
            guard self.uiAutoWhiteBalance else { return }
            #endif
            guard !self.isStandardNaturalColor, self.session.isRunning, self.savedControls == nil,
                  self.exposureAE.recordingToken == nil, !self.isBurstLockActive, self.cinemaAWBEnabled,
                  let d = self.device, d.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
                  pts.isNumeric else { return }
            let ptsSec = pts.seconds
            let now = ProcessInfo.processInfo.systemUptime
            if let started = self.awbApplyStartedAt {
                let timedOut = now - started >= 0.250
                let synced = self.awbSyncPTS.map { ptsSec >= $0 } ?? false
                guard timedOut || synced else { return }
                self.awbApplyStartedAt = nil
                self.awbSyncPTS = nil
            }
            let dt: Float = if let last = self.lastAwbGridPTS { Float(max(ptsSec - last, 0)) } else { 1.0 / 30.0 }
            self.lastAwbGridPTS = ptsSec
            if !self.dampedAWBSynced {
                self.dampedAWB.syncFromHardware(gains: d.deviceWhiteBalanceGains, device: d)
                self.dampedAWBSynced = true
            }
            guard let gains = self.whiteBalanceSanitizer.sanitize(d.deviceWhiteBalanceGains, device: d) else { return }
            let wb = d.temperatureAndTintValues(for: gains)
            guard wb.temperature.isFinite, wb.tint.isFinite else { return }
            let (faceSkin, faceWeight) = self.exposureAE.awbFaceContext(grid: grid)
            let sceneEV = IlluminanceCCTGate.sceneEV100(CameraIlluminanceSample(
                aperture: Double(d.lensAperture), shutterSeconds: d.exposureDuration.seconds,
                iso: Double(d.iso), cctKelvin: Double(wb.temperature)), ndStops: 0)
            var state = self.cinemaAWBState
            guard let stepped = CinemaAWBEstimator.fuse(grid: grid, faceSkin: faceSkin,
                smoothedFaceWeight: faceWeight, currentTemp: Double(wb.temperature),
                currentTint: Double(wb.tint), sceneEV100: sceneEV, awbTemporalAlpha: 0.15,
                profile: self.cinemaAWBWarmProfile, state: &state) else { return }
            self.cinemaAWBState = state
            let warmMired = state.smoothedRetainedWarmMired
            self.onRetainedWarmMiredChanged?(warmMired)
            guard stepped.applied else { return }
            let targetGains = d.deviceWhiteBalanceGains(for: .init(temperature: Float(stepped.temperature), tint: Float(stepped.tint)))
            guard let damped = self.dampedAWB.step(targetGains: targetGains, device: d, dt: dt) else { return }
            guard let sanitized = self.whiteBalanceSanitizer.sanitize(damped, device: d) else { return }
            do {
                try d.lockForConfiguration()
                defer { d.unlockForConfiguration() }
                self.awbApplyStartedAt = now
                self.awbSyncPTS = nil
                let deviceClock = self.output.connection(with: .video)?.inputPorts.first(where: { $0.mediaType == .video })?.clock
                let sessionClock = self.session.synchronizationClock
                d.setWhiteBalanceModeLocked(with: sanitized) { [weak self] sync in
                    let converted: Double?
                    if sync.isNumeric, let deviceClock, let sessionClock {
                        let t = CMSyncConvertTime(sync, from: deviceClock, to: sessionClock)
                        converted = t.isNumeric ? t.seconds : nil
                    } else {
                        converted = nil
                    }
                    self?.queue.async {
                        if let converted {
                            self?.awbSyncPTS = converted
                        } else {
                            self?.awbApplyStartedAt = nil
                            self?.awbSyncPTS = nil
                        }
                    }
                }
            } catch {
                self.awbApplyStartedAt = nil
                self.awbSyncPTS = nil
                NSLog("Cinema AWB apply failed: %@", String(describing: error))
            }
        }
    }

    private func applySmoothAutoFocusPolicy(device d: AVCaptureDevice, recording: Bool) {
        if #available(iOS 18.0, *) { d.isSmoothAutoFocusEnabled = recording }
    }

    private func isUserAEAFLocked() -> Bool {
        guard let d = device else { return false }
        if d.focusMode == .locked { return true }
        #if H65_LIVE_UI
        if uiExposure?.locked == true { return true }
        #endif
        return false
    }

    private func evaluateAgileContinuousFocus(motion: MotionTelemetrySample?, lensPosition: Float, now: Double) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard session.isRunning, savedControls == nil, exposureAE.recordingToken == nil, !isUserAEAFLocked() else {
            agileFocus = AgileFocusTracker()
            return
        }
        if let motion, let last = agileFocus.lastMotionUptime, motion.uptime >= last {
            let dt = min(0.5, max(0, motion.uptime - last))
            agileFocus.accumGyroAngleDeg += motion.rotationMagnitude * dt * (180.0 / .pi)
        }
        agileFocus.lastMotionUptime = motion?.uptime
        if motion?.rotationMagnitude ?? 0 < 0.08 { agileFocus.accumGyroAngleDeg *= 0.9 }

        let centerRelDiff = abs(Double(lensPosition) - 0.5)
        if centerRelDiff > 0.38 {
            if agileFocus.highDiffSince == nil { agileFocus.highDiffSince = now }
        } else {
            agileFocus.highDiffSince = nil
        }
        let highDiffDuration = agileFocus.highDiffSince.map { now - $0 } ?? 0
        let shouldReCAF = (agileFocus.accumGyroAngleDeg > 12.0 && centerRelDiff > 0.15)
            || (centerRelDiff > 0.38 && highDiffDuration > 0.6)
        guard shouldReCAF, let d = device else { return }
        agileFocus.accumGyroAngleDeg = 0
        agileFocus.highDiffSince = nil
        do {
            try d.lockForConfiguration()
            defer { d.unlockForConfiguration() }
            d.isSubjectAreaChangeMonitoringEnabled = false
            if d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusMode = .continuousAutoFocus
                if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                exposureAE.setMeteringPoint(nil)
            }
        } catch { NSLog("Agile CAF switch failed: %@", String(describing: error)) }
    }

    private func lockCinemaWhiteBalanceIfSupported(device d: AVCaptureDevice) {
        guard cinemaAWBEnabled, d.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
              let gains = whiteBalanceSanitizer.sanitize(d.deviceWhiteBalanceGains, device: d) else { return }
        d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
    }

    private func clearRetainedWarmMiredAndNotify() {
        cinemaAWBState.smoothedRetainedWarmMired = 0.0
        onRetainedWarmMiredChanged?(0.0)
    }

    func drainLookaheadQueueSynchronously() {
        frames.sync {
            let fps = admission.fps
            admission = CaptureFrameAdmission()
            admission.fps = fps
            admission.state = .activeIdle
            modalityEpoch &+= 1
            modalityMaskFramesRemaining = 0
        }
    }

    func switchCaptureModality(_ mode: CaptureModality, useNativePhotoOutput: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    let previousNativePhoto = self.captureModality == .photo && self.useNativePhotoOutput
                    let photoNativeFlagChanged = mode == .photo && self.useNativePhotoOutput != useNativePhotoOutput
                    guard mode != self.captureModality || photoNativeFlagChanged else { c.resume(); return }
                    self.onModalityTransitionMask?(true)
                    self.drainLookaheadQueueSynchronously()
                    if mode == .photo {
                        let nativePhoto = useNativePhotoOutput
                        self.useNativePhotoOutput = nativePhoto
                        if nativePhoto {
                            self.exposureAE.setActive(false)
                            guard let d = self.device else { throw SetupError.unavailableSelection }
                            guard let photoFormat = PhotoCaptureOutputController.selectBestPhotoFormat(for: d) else {
                                throw SetupError.unavailableSelection
                            }
                            let previewFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                            do {
                                self.session.beginConfiguration()
                                defer { self.session.commitConfiguration() }
                                try d.lockForConfiguration()
                                defer { d.unlockForConfiguration() }
                                let previousZoom = d.videoZoomFactor
                                d.activeFormat = photoFormat
                                d.videoZoomFactor = min(max(previousZoom, d.minAvailableVideoZoomFactor),
                                                        d.maxAvailableVideoZoomFactor)
                                d.automaticallyAdjustsVideoHDREnabled = true
                                d.activeColorSpace = .P3_D65
                                let frameRateRanges = photoFormat.videoSupportedFrameRateRanges
                                let supports60 = frameRateRanges.contains {
                                    $0.minFrameRate <= 60.0 && $0.maxFrameRate >= 60.0
                                }
                                let supports30 = frameRateRanges.contains {
                                    $0.minFrameRate <= 30.0 && $0.maxFrameRate >= 30.0
                                }
                                if supports60 {
                                    d.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
                                    d.activeVideoMaxFrameDuration = CMTime(
                                        value: 1, timescale: supports30 ? 30 : 60)
                                } else if supports30 {
                                    d.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
                                    d.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
                                } else {
                                    throw SetupError.unavailableSelection
                                }
                                if d.isExposureModeSupported(.continuousAutoExposure) {
                                    d.exposureMode = .continuousAutoExposure
                                }
                                let userBiasEV = CameraControlLimits.clamp(Float(self.userExposureBiasEV), lower: d.minExposureTargetBias, upper: d.maxExposureTargetBias)
                                d.setExposureTargetBias(userBiasEV, completionHandler: nil)
                                if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                                    d.whiteBalanceMode = .continuousAutoWhiteBalance
                                }
                                if #available(iOS 18.0, *), d.isSmoothAutoFocusSupported { d.isSmoothAutoFocusEnabled = false }
                                guard self.output.availableVideoPixelFormatTypes.contains(previewFormat) else {
                                    throw SetupError.pixelFormatRejected
                                }
                                self.output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: previewFormat,
                                                            kCVPixelBufferMetalCompatibilityKey as String: true]
                                self.photoController.configureInSession(self.session, activeFormat: photoFormat)
                                self.reapplyVideoStabilizationIfPossible()
                            }
                            self.captureModality = .photo
                            self.colorController.configure(mode: .appleLog)
                        } else {
                            if previousNativePhoto {
                                guard let d = self.device, let selection = self.selection,
                                      d.formats.indices.contains(selection.formatIndex) else {
                                    throw SetupError.unavailableSelection
                                }
                                let format = d.formats[selection.formatIndex]
                                let pixelFormat = selection.tier.pixelFormat
                                do {
                                    self.session.beginConfiguration()
                                    defer { self.session.commitConfiguration() }
                                    self.photoController.removeFromSession(self.session)
                                    try d.lockForConfiguration()
                                    defer { d.unlockForConfiguration() }
                                    let previousZoom = d.videoZoomFactor
                                    try Self.applyVideoHardwareConfiguration(
                                        to: d,
                                        format: format,
                                        expectedColorSpace: selection.tier.colorSpace,
                                        fps: selection.fps,
                                        enableSystemVideoHDR: self.systemVideoHDREnabled)
                                    d.videoZoomFactor = min(max(previousZoom, d.minAvailableVideoZoomFactor),
                                                            d.maxAvailableVideoZoomFactor)
                                    guard self.output.availableVideoPixelFormatTypes.contains(pixelFormat) else {
                                        throw SetupError.pixelFormatRejected
                                    }
                                    self.output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                                                                kCVPixelBufferMetalCompatibilityKey as String: true]
                                    if let connection = self.output.connection(with: .video),
                                       connection.isCameraIntrinsicMatrixDeliverySupported {
                                        connection.isCameraIntrinsicMatrixDeliveryEnabled = true
                                    }
                                    self.reapplyVideoStabilizationIfPossible()
                                }
                                self.colorController.configure(mode: AEInputMode(rawValue: selection.tier.idtMode)!)
                            }
                            self.captureModality = .photo
                            self.exposureAE.setPhotoMode(true)
                            self.exposureAE.setActive(true)
                            try self.configureExposureAE()
                            #if H65_LIVE_UI
                            if self.uiAutoWhiteBalance, self.cinemaAWBEnabled, let d = self.device {
                                try d.lockForConfiguration()
                                defer { d.unlockForConfiguration() }
                                self.lockCinemaWhiteBalanceIfSupported(device: d)
                            }
                            #endif
                        }
                    } else if mode == .video {
                        self.useNativePhotoOutput = false
                        guard let d = self.device, let selection = self.selection,
                              d.formats.indices.contains(selection.formatIndex) else { throw SetupError.unavailableSelection }
                        let format = d.formats[selection.formatIndex]
                        let pixelFormat = selection.tier.pixelFormat
                        do {
                            self.session.beginConfiguration()
                            defer { self.session.commitConfiguration() }
                            self.photoController.removeFromSession(self.session)
                            try d.lockForConfiguration()
                            defer { d.unlockForConfiguration() }
                            let previousZoom = d.videoZoomFactor
                            try Self.applyVideoHardwareConfiguration(
                                to: d,
                                format: format,
                                expectedColorSpace: selection.tier.colorSpace,
                                fps: selection.fps,
                                enableSystemVideoHDR: self.systemVideoHDREnabled)
                            d.videoZoomFactor = min(max(previousZoom, d.minAvailableVideoZoomFactor),
                                                    d.maxAvailableVideoZoomFactor)
                            guard self.output.availableVideoPixelFormatTypes.contains(pixelFormat) else {
                                throw SetupError.pixelFormatRejected
                            }
                            self.output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                                                        kCVPixelBufferMetalCompatibilityKey as String: true]
                            if let connection = self.output.connection(with: .video),
                               connection.isCameraIntrinsicMatrixDeliverySupported {
                                connection.isCameraIntrinsicMatrixDeliveryEnabled = true
                            }
                            self.reapplyVideoStabilizationIfPossible()
                        }
                        self.captureModality = .video
                        self.exposureAE.setPhotoMode(false)
                        self.colorController.configure(mode: AEInputMode(rawValue: selection.tier.idtMode)!)
                        self.exposureAE.setActive(self.usesCustom3APipeline)
                        try self.configureExposureAE()
                        #if H65_LIVE_UI
                        if self.isStandardNaturalColor, self.uiAutoWhiteBalance, let d = self.device,
                           d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                            try d.lockForConfiguration()
                            defer { d.unlockForConfiguration() }
                            d.whiteBalanceMode = .continuousAutoWhiteBalance
                        }
                        #endif
                    }
                    self.frames.sync {
                        self.modalityEpoch &+= 1
                        self.modalityMaskFramesRemaining = 2
                    }
                    c.resume()
                } catch {
                    self.frames.sync { self.modalityEpoch &+= 1; self.modalityMaskFramesRemaining = 0 }
                    self.onModalityTransitionMask?(false)
                    c.resume(throwing: error)
                }
            }
        }
    }

    func captureHighQualityPhoto(flashMode: AVCaptureDevice.FlashMode = .off,
                                 mirrored: Bool = false,
                                 orientation: RecordingOrientation? = nil) async throws -> RawCapturedPhotoPayload {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<RawCapturedPhotoPayload, Error>) in
            queue.async {
                guard self.captureModality == .photo, self.useNativePhotoOutput else {
                    c.resume(throwing: SetupError.unavailableSelection)
                    return
                }
                self.photoController.capture24MPPhoto(
                    flashMode: flashMode, mirrored: mirrored, orientation: orientation
                ) { c.resume(with: $0) }
            }
        }
    }
}

#if H65_LIVE_UI
extension CameraSessionManager {
    func configureUIExposure(_ value: ExposureSettings) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in queue.async {
            do {
                guard self.exposureAE.recordingToken == nil else { throw SetupError.staleRecordingControls }
                let sanitized = value.sanitized
                self.uiExposure = sanitized
                self.userExposureBiasEV = sanitized.bias
                if #available(iOS 18.0, *) {
                    (self.cameraControlBridge as? CameraControlSliderBridge)?.setValue(Float(sanitized.bias))
                }
                if !self.usesCustom3APipeline {
                    guard let d = self.device else { throw SetupError.unavailableSelection }
                    self.exposureAE.setActive(false)
                    try d.lockForConfiguration()
                    defer { d.unlockForConfiguration() }
                    if d.isExposureModeSupported(.continuousAutoExposure) {
                        d.exposureMode = .continuousAutoExposure
                    }
                    let userBiasEV = CameraControlLimits.clamp(Float(sanitized.bias), lower: d.minExposureTargetBias, upper: d.maxExposureTargetBias)
                    d.setExposureTargetBias(userBiasEV, completionHandler: nil)
                    self.exposureAE.setUserExposureBiasEV(sanitized.bias)
                    c.resume()
                    return
                }
                if LiveCapturePolicy.shouldLockExposureDuringRecording(sanitized) { self.exposureAE.setMeteringPoint(nil) }
                self.exposureAE.setActive(false)
                self.exposureAE.setActive(true)
                try self.configureExposureAE()
                self.exposureAE.setUserExposureBiasEV(sanitized.bias)
                c.resume()
            } catch { c.resume(throwing: error) }
        } }
    }
    @discardableResult
    func configureUIWhiteBalance(_ value: GradeSettings, captureCurrent: Bool = false) async throws -> GradeSettings {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<GradeSettings, Error>) in queue.async {
            do {
                guard self.exposureAE.recordingToken == nil, let d = self.device else { throw SetupError.staleRecordingControls }
                if !value.autoWhiteBalance, !captureCurrent, !self.uiAutoWhiteBalance,
                   d.whiteBalanceMode == .locked, let previous = self.uiManualWhiteBalance,
                   previous.deviceID == d.uniqueID, previous.temperature == value.temperature, previous.tint == value.tint {
                    // Texture/compare edits must not reconstruct and re-apply
                    // the locked gains through a temperature/tint round-trip.
                    c.resume(returning: value)
                    return
                }
                try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                self.dampedAWBSynced = false
                self.lastAwbGridPTS = nil
                self.awbSyncPTS = nil
                self.awbApplyStartedAt = nil
                var applied = value
                if value.autoWhiteBalance {
                    if self.isStandardNaturalColor {
                        self.clearRetainedWarmMiredAndNotify()
                    }
                    if !self.isStandardNaturalColor, self.cinemaAWBEnabled {
                        self.lockCinemaWhiteBalanceIfSupported(device: d)
                    } else if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        d.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                } else {
                    self.clearRetainedWarmMiredAndNotify()
                    // Read and lock the exact current gains on the session queue,
                    // under the same configuration lock. Do not round-trip through
                    // the UI's 0.5s-old temperature, or discard hardware tint.
                    let lockingCurrent = captureCurrent && self.uiAutoWhiteBalance
                    let requested = lockingCurrent ? d.deviceWhiteBalanceGains :
                        d.deviceWhiteBalanceGains(for: .init(temperature: Float(value.temperature), tint: Float(value.tint)))
                    guard let gains = self.whiteBalanceSanitizer.sanitize(requested, device: d) else {
                        throw SetupError.invalidWhiteBalance
                    }
                    guard gains.redGain.isFinite, gains.greenGain.isFinite, gains.blueGain.isFinite,
                          d.isWhiteBalanceModeSupported(.locked) else { throw SetupError.invalidWhiteBalance }
                    let wb = d.temperatureAndTintValues(for: gains)
                    guard wb.temperature.isFinite, wb.tint.isFinite else { throw SetupError.invalidWhiteBalance }
                    if d.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                        d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
                    } else if lockingCurrent { d.whiteBalanceMode = .locked }
                    else { throw SetupError.invalidWhiteBalance }
                    applied.temperature = Double(wb.temperature)
                    applied.tint = Double(wb.tint)
                }
                self.uiAutoWhiteBalance = value.autoWhiteBalance
                self.uiManualWhiteBalance = value.autoWhiteBalance ? nil : (d.uniqueID, applied.temperature, applied.tint)
                c.resume(returning: applied)
            } catch { c.resume(throwing: error) }
        } }
    }
    func beginBurstCaptureLock() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in queue.async {
            do {
                guard !self.isBurstLockActive, self.exposureAE.recordingToken == nil, self.burstSavedControls == nil,
                      let d = self.device else { throw SetupError.staleRecordingControls }
                guard d.isExposureModeSupported(.custom), d.isWhiteBalanceModeSupported(.locked),
                      d.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
                      let gains = self.whiteBalanceSanitizer.sanitize(d.deviceWhiteBalanceGains, device: d)
                else { throw SetupError.invalidWhiteBalance }
                let previous = SavedControls(iso: d.iso, duration: d.exposureDuration, lensPosition: d.lensPosition,
                    gains: gains, exposureMode: d.exposureMode, whiteBalanceMode: d.whiteBalanceMode, focusMode: d.focusMode)
                let committed = self.exposureAE.lastCommittedExposure
                let iso = CameraControlLimits.clamp(Float(committed?.iso ?? Double(d.iso)), lower: d.activeFormat.minISO, upper: d.activeFormat.maxISO)
                var duration = committed.map { CMTime(seconds: $0.seconds, preferredTimescale: 1_000_000_000) } ?? d.exposureDuration
                if !duration.isNumeric || CMTimeCompare(duration, d.activeFormat.minExposureDuration) < 0 { duration = d.activeFormat.minExposureDuration }
                let maximum = CMTimeMinimum(d.activeFormat.maxExposureDuration, d.activeVideoMinFrameDuration)
                if CMTimeCompare(duration, maximum) > 0 { duration = maximum }
                try d.lockForConfiguration()
                defer { d.unlockForConfiguration() }
                self.exposureAE.setBurstLocked(true)
                d.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
                d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
                if d.isFocusModeSupported(.locked) {
                    if d.isLockingFocusWithCustomLensPositionSupported {
                        d.setFocusModeLocked(lensPosition: CameraControlLimits.clamp(d.lensPosition, lower: 0, upper: 1), completionHandler: nil)
                    } else { d.focusMode = .locked }
                }
                self.burstSavedControls = previous
                self.isBurstLockActive = true
                c.resume()
            } catch { c.resume(throwing: error) }
        } }
    }

    func endBurstCaptureLock() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async {
                guard let saved = self.burstSavedControls, let d = self.device else {
                    self.exposureAE.setBurstLocked(false)
                    self.isBurstLockActive = false
                    self.burstSavedControls = nil
                    c.resume()
                    return
                }
                do {
                    try d.lockForConfiguration()
                    defer { d.unlockForConfiguration() }
                    if saved.exposureMode == .custom {
                        d.setExposureModeCustom(duration: saved.duration, iso: saved.iso, completionHandler: nil)
                    } else if d.isExposureModeSupported(saved.exposureMode) {
                        d.exposureMode = saved.exposureMode
                    }
                    if saved.whiteBalanceMode == .locked {
                        d.setWhiteBalanceModeLocked(with: saved.gains, completionHandler: nil)
                    } else if d.isWhiteBalanceModeSupported(saved.whiteBalanceMode) {
                        d.whiteBalanceMode = saved.whiteBalanceMode
                    }
                    if d.isFocusModeSupported(saved.focusMode) { d.focusMode = saved.focusMode }
                    if d.focusMode == .continuousAutoFocus { self.exposureAE.setMeteringPoint(nil) }
                } catch { NSLog("Burst controls restore failed: %@", String(describing: error)) }
                self.burstSavedControls = nil
                self.isBurstLockActive = false
                self.exposureAE.setBurstLocked(false)
                c.resume()
            }
        }
    }

    func focusUI(_ point: FocusPoint) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in queue.async {
            do {
                guard let d = self.device else { throw SetupError.staleRecordingControls }
                try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                d.isSubjectAreaChangeMonitoringEnabled = true
                self.ensureSubjectAreaObserver(for: d)
                if d.isFocusPointOfInterestSupported {
                    d.focusPointOfInterest = CGPoint(x: point.x, y: point.y)
                    if d.isFocusModeSupported(.autoFocus) { d.focusMode = .autoFocus }
                }
                let settings = self.uiExposure ?? ExposureSettings()
                if !LiveCapturePolicy.shouldLockExposureDuringRecording(settings) {
                    self.exposureAE.setMeteringPoint(AEMeteringPoint(x: point.x, y: point.y))
                }
                c.resume()
            } catch { c.resume(throwing: error) }
        } }
    }

    private func ensureSubjectAreaObserver(for device: AVCaptureDevice) {
        dispatchPrecondition(condition: .onQueue(queue))
        removeSubjectAreaObserver()
        subjectAreaObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.subjectAreaDidChangeNotification,
            object: device,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { self?.handleSubjectAreaDidChange() }
        }
    }

    private func removeSubjectAreaObserver() {
        if let token = subjectAreaObserver {
            NotificationCenter.default.removeObserver(token)
            subjectAreaObserver = nil
        }
    }

    private func handleSubjectAreaDidChange() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let d = device else { return }
        do {
            try d.lockForConfiguration()
            defer { d.unlockForConfiguration() }
            if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            exposureAE.setMeteringPoint(nil)
        } catch { NSLog("Subject-area CAF restore failed: %@", String(describing: error)) }
    }
    func resetUIFocus() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in queue.async {
            do {
                guard self.exposureAE.recordingToken == nil, let d = self.device else { throw SetupError.staleRecordingControls }
                try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                self.exposureAE.setMeteringPoint(nil)
                c.resume()
            } catch { c.resume(throwing: error) }
        } }
    }
    func zoomUI(_ zoom: Double) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in queue.async {
            do {
                guard self.exposureAE.recordingToken == nil, let d = self.device else { throw SetupError.staleRecordingControls }
                try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                d.videoZoomFactor = min(d.maxAvailableVideoZoomFactor, max(d.minAvailableVideoZoomFactor, CGFloat(zoom)))
                c.resume()
            } catch { c.resume(throwing: error) }
        } }
    }
    func readUIHardware() async -> LiveHardwareReadout? {
        await withCheckedContinuation { c in queue.async {
            guard let d = self.device, d.exposureDuration.seconds > 0 else { c.resume(returning: nil); return }
            let wb = d.temperatureAndTintValues(for: d.deviceWhiteBalanceGains)
            c.resume(returning: LiveHardwareReadout(shutter: 1 / d.exposureDuration.seconds,
                iso: Double(d.iso), temperature: Double(wb.temperature)))
        } }
    }
}
#endif
