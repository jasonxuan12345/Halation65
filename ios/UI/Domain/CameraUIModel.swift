import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

private struct UIArchive: Codable {
    var version = 1
    var grade: GradeSettings
    var exposure: ExposureSettings
    var preferences: CameraPreferences
    var importedLUTs: [LUTEntry]
    var recipes: [CameraRecipe]
    var selectedRecipeID: UUID?
    var captureMode: CaptureMode?
}

/// High-frequency observations live in a separate leaf model, never in the
/// camera root's layout dependencies. M4 publishes normalized meter/bin values.
@Observable @MainActor
final class CameraTelemetryState {
    var actualShutter = 48.0
    var actualISO = 100.0
    var actualTemperature = 5500.0
    var leftLevel = 0.0
    var rightLevel = 0.0
    var histogram: [Double] = []
}

@Observable @MainActor
final class CameraUIModel {
    private(set) var isReady = true
    private(set) var backendStatus = ""
    private(set) var capabilities = CameraUICapabilities()
    private(set) var lastMovieURL: URL?
    var showingRecentMovie = false
    private(set) var grade = GradeSettings()
    private(set) var exposure = ExposureSettings()
    private(set) var preferences = CameraPreferences()
    private(set) var importedLUTs: [LUTEntry] = []
    private(set) var recipes = CameraRecipe.builtIns
    private(set) var selectedRecipeID: UUID? = CameraRecipe.builtIns.first?.id
    private(set) var phase = RecordingPhase.idle
    private(set) var recordingStartedAt: Date?
    private(set) var lens = FocalLengthOption.demoWide
    private(set) var cameraPosition = CameraPosition.back
    private(set) var thermal = MonitorThermalState.nominal
    private(set) var isDimmed = false
    private(set) var isSystemOverlayActive = false
    private(set) var captureMode = CaptureMode.video
    private(set) var isCapturingPhoto = false
    private var photoCaptureGeneration: UInt64 = 0
    private var pendingPhotoExportNotice: String?
    private(set) var isBurstCapturing = false
    private(set) var photoFlashCount = 0
    private(set) var lastPhotoURL: URL?
    var showingLastPhotoPreview = false
    private(set) var isImporting = false
    private(set) var isComparing = false
    private(set) var isDimmingSuppressed = false
    private(set) var deviceOrientation: DevicePhysicalOrientation = .portrait
    private(set) var activeStabilizationMode = VideoStabilizationModeOption.standard
    private(set) var focusPoint: FocusPoint?
    var panel: CameraPanel?
    var navigationPath: [CameraNavigationRoute] = [] {
        didSet {
            guard navigationPath != oldValue else { return }
            if navigationPath.last == .settings {
                panel = .settings
                isCameraVisible = false
            } else if panel == .settings {
                panel = nil
                if fullScreenDestination == nil { isCameraVisible = isAppActive }
            }
        }
    }
    var fullScreenDestination: CameraFullScreenDestination? {
        didSet {
            guard fullScreenDestination != oldValue else { return }
            if fullScreenDestination != nil {
                isCameraVisible = false
            } else if navigationPath.isEmpty && panel != .settings {
                isCameraVisible = isAppActive
            }
        }
    }
    private(set) var isAppActive = true
    private(set) var isCameraVisible = true
    var adjustmentTab = AdjustmentTab.color
    var exposureTab = ExposureTab.shutter
    private(set) var isEditingGND = false
    @ObservationIgnored private var gndSnapshotBeforeEdit: GradeSettings?
    var isLUTPickerPresented = false
    var showingLUTManager = false
    var recipeNamePrompt: RecipeNamePrompt?
    var notice: String?
    var errorMessage: String?
    private(set) var exposureDiagnosticProgress: ExposureDiagnosticProgress?
    var exposureDiagnosticShareURL: URL?
    var showingExposureDiagnosticShare = false

    @ObservationIgnored let transport: any CameraUITransport
    @ObservationIgnored let telemetry = CameraTelemetryState()
    @ObservationIgnored let storageDirectory: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var focusTask: Task<Void, Never>?
    @ObservationIgnored private var backCameraLens: FocalLengthOption?
    @ObservationIgnored private var startingAt: Date?
    @ObservationIgnored private let now: () -> Date

    init(transport: any CameraUITransport, storageDirectory: URL? = nil, now: @escaping () -> Date = Date.init) {
        self.transport = transport
        self.now = now
        self.isReady = transport.isDemo
        self.storageDirectory = storageDirectory ?? FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Halation65UI", isDirectory: true)
        restore()
        #if canImport(UIKit)
        if !transport.isDemo {
            preferences.appIcon = UIApplication.shared.alternateIconName == AppIconStyle.skeuomorphic.alternateIconName
                ? .skeuomorphic : .flat
        }
        #endif
        transport.onEvent = { [weak self] event in self?.receive(event) }
        transport.submit(.configure(preferences))
        transport.submit(.applyGrade(grade))
        transport.submit(.setExposure(exposure))
        transport.submit(.setCaptureMode(captureMode))
    }

    var canAdjust: Bool { phase == .idle && !isImporting && isReady && !isCapturingPhoto }
    var isCaptureRequired: Bool { phase != .idle || isCapturingPhoto || isBurstCapturing }
    var isDemoTransport: Bool { transport.isDemo }
    var isRecording: Bool { phase == .recording }
    var isDemo: Bool { transport.isDemo }
    var isFrontPreviewMirrored: Bool { cameraPosition == .front }
    var allLUTs: [LUTEntry] { LUTEntry.builtIns + importedLUTs }
    var selectedRecipe: CameraRecipe? { recipes.first { $0.id == selectedRecipeID } }
    var recipeName: String { selectedRecipe?.name ?? L10n.tr("自定预设") }
    var isRecipeModified: Bool { selectedRecipe.map { $0.grade != grade } ?? true }

    var recipeHUDTitle: String { lutPairLabel(for: grade, compact: true) }

    /// Base IDs on the recipe dial (built-in base LUTs plus imports).
    var dialBaseOptionIDs: [String] {
        var ids = [LUTEntry.noneID]
        ids.append(contentsOf: LUTEntry.builtIns.filter { $0.slot == .base }.map(\.id))
        ids.append(contentsOf: importedLUTs.filter { $0.slot == .base }.map(\.id))
        let active = grade.baseID
        if active != LUTEntry.noneID, !ids.contains(active),
           allLUTs.first(where: { $0.id == active }) != nil {
            ids.append(active)
        }
        return ids
    }

    func dialBaseIndex(for baseID: String? = nil) -> Int {
        let id = baseID ?? grade.baseID
        return dialBaseOptionIDs.firstIndex(of: id) ?? 0
    }

    func selectDialBase(optionID: String) {
        guard canAdjust else { return }
        if optionID == LUTEntry.noneID {
            clearLUT(for: .base)
            return
        }
        guard let entry = allLUTs.first(where: { $0.id == optionID }) else { return }
        selectLUT(entry, for: .base)
    }

    /// Look IDs shown on the style dial, matching `LUTSelectionSheet` for `.look`.
    var dialLookOptionIDs: [String] {
        var ids = [LUTEntry.noneID]
        ids.append(contentsOf: importedLUTs
            .filter { $0.slot == .look && !$0.isTechnicalLogBase }
            .map(\.id))
        ids.append(contentsOf: LUTEntry.builtIns.filter { $0.slot == .look }.map(\.id))
        for entry in importedLUTs where entry.slot != .look && !entry.isTechnicalLogBase {
            if !ids.contains(entry.id) { ids.append(entry.id) }
        }
        let active = grade.lookID
        if active != LUTEntry.noneID, !ids.contains(active),
           let entry = allLUTs.first(where: { $0.id == active }), !entry.isTechnicalLogBase {
            ids.append(active)
        }
        return ids
    }

    func dialLookIndex(for lookID: String? = nil) -> Int {
        let id = lookID ?? grade.lookID
        return dialLookOptionIDs.firstIndex(of: id) ?? 0
    }

    func selectDialLook(optionID: String) {
        guard canAdjust else { return }
        if optionID == LUTEntry.noneID {
            clearLUT(for: .look)
            return
        }
        guard let entry = allLUTs.first(where: { $0.id == optionID }) else { return }
        selectLUT(entry, for: .look)
    }

    var recipeHUDDetail: String { lutPairLabel(for: grade, compact: false) }

    var recipeHUDShowsCompactCustom: Bool {
        recipeHUDTitle == "CUSTOM Ⅱ"
    }
    var lutDirectory: URL { storageDirectory.appendingPathComponent("LUTs", isDirectory: true) }
    var coverDirectory: URL { lutDirectory.appendingPathComponent("Covers", isDirectory: true) }
    var copiedCartridgeAppearance: CartridgeAppearance?
    var availableQualityPresets: [VideoQualityPreset] {
        VideoQualityPreset.allCases.filter { capabilities.captureColors.contains($0.captureColor) }
    }
    var qualityPreset: VideoQualityPreset {
        .from(captureColor: preferences.captureColor, codec: preferences.codec)
    }
    var audioRecordingEnabled: Bool { preferences.microphone != "静音" }
    var controlRotationDegrees: Double { deviceOrientation.rotationDegrees }

    func lutName(_ id: String) -> String {
        if id == LUTEntry.noneID { return "无" }
        return (allLUTs.first { $0.id == id }?.name ?? "未找到 LUT").replacingOccurrences(of: "_", with: " ")
    }

    func lutSignature(_ grade: GradeSettings) -> String {
        "\(grade.baseID)|\(grade.lookID)|\(grade.baseStrength)|\(grade.lookStrength)"
    }

    func lutPairLabel(for grade: GradeSettings, compact: Bool) -> String {
        let baseSelected = grade.baseID != LUTEntry.noneID
        let lookSelected = grade.lookID != LUTEntry.noneID
        if !baseSelected && !lookSelected { return L10n.tr("标准原色") }
        if baseSelected && lookSelected {
            let full = "\(lutName(grade.baseID)) × \(lutName(grade.lookID))"
            if compact && full.count > 24 { return "CUSTOM Ⅱ" }
            return full
        }
        if baseSelected { return lutName(grade.baseID) }
        return lutName(grade.lookID)
    }

    func setGrade<Value>(_ keyPath: WritableKeyPath<GradeSettings, Value>, _ value: Value) {
        guard canAdjust else { return }
        var next = grade
        next[keyPath: keyPath] = value
        let lockCurrent = keyPath == \GradeSettings.autoWhiteBalance && grade.autoWhiteBalance && !next.autoWhiteBalance && !isDemo
        grade = next.sanitized
        transport.submit(lockCurrent ? .lockWhiteBalance(grade) : .applyGrade(grade))
        scheduleSave()
    }

    func setExposure<Value>(_ keyPath: WritableKeyPath<ExposureSettings, Value>, _ value: Value) {
        guard canAdjust else { return }
        guard !exposure.locked || keyPath == \ExposureSettings.locked else { return }
        var next = exposure
        next[keyPath: keyPath] = value
        exposure = next.sanitized
        if exposure.shutter < preferences.frameRate {
            exposure.shutter = ExposureSettings.shutters.first { $0 >= preferences.frameRate } ?? 120
        }
        transport.submit(.setExposure(exposure))
        scheduleSave()
    }

    func setPreference<Value>(_ keyPath: WritableKeyPath<CameraPreferences, Value>, _ value: Value) {
        guard canAdjust else { return }
        var next = preferences
        next[keyPath: keyPath] = value
        preferences = next.sanitized
        if exposure.shutter < preferences.frameRate {
            exposure.shutter = ExposureSettings.shutters.first { $0 >= preferences.frameRate * 2 } ?? 120
            transport.submit(.setExposure(exposure))
        }
        transport.submit(.configure(preferences))
        scheduleSave()
    }

    func setQualityPreset(_ preset: VideoQualityPreset) {
        guard canAdjust, availableQualityPresets.contains(preset) else { return }
        var next = preferences
        next.captureColor = preset.captureColor
        next.codec = preset.codec
        preferences = next.sanitized
        transport.submit(.configure(preferences))
        scheduleSave()
    }

    func setAudioRecording(_ enabled: Bool) {
        guard canAdjust else { return }
        if enabled {
            setPreference(\.microphone, capabilities.microphones.first { $0 != "静音" } ?? "内置单声道")
        } else {
            setPreference(\.microphone, "静音")
        }
    }

    func selectLUT(_ entry: LUTEntry, for slot: LUTSlot) {
        guard canAdjust, allLUTs.contains(where: { $0.id == entry.id }) else { return }
        if slot == .look && entry.isTechnicalLogBase {
            errorMessage = L10n.tr("该 LUT 为 Log 还原型，只能用于底色（还原），不能叠加在风格层。")
            return
        }
        if slot == .base {
            setGrade(\.baseID, entry.id)
            if grade.baseStrength <= 0 { setGrade(\.baseStrength, 1.0) }
        } else {
            setGrade(\.lookID, entry.id)
            if grade.lookStrength <= 0 { setGrade(\.lookStrength, 1.0) }
        }
    }

    func clearLUT(for slot: LUTSlot) {
        guard canAdjust else { return }
        if slot == .base { setGrade(\.baseID, LUTEntry.noneID) } else { setGrade(\.lookID, LUTEntry.noneID) }
    }

    func selectLens(_ value: FocalLengthOption) {
        guard canAdjust, capabilities.lenses.contains(value), lens != value else { return }
        lens = value
        transport.submit(.selectLens(value))
    }

    func selectLens(_ profile: OpticalLensProfile) {
        guard canAdjust else { return }
        var next = grade
        next.lensID = profile.rawValue
        if profile != .none, next.lensStrength <= 0 { next.lensStrength = 0.78 }
        grade = next.sanitized
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func setLensStrength(_ value: Double) {
        guard canAdjust else { return }
        var next = grade
        next.lensStrength = value
        grade = next.sanitized
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func setCameraPosition(_ position: CameraPosition) {
        guard canAdjust, cameraPosition != position,
              capabilities.supportsFrontCamera || position == .back else { return }
        switch position {
        case .back:
            cameraPosition = .back
            if isDemo {
                capabilities = .demo(for: .back)
                lens = backCameraLens ?? FocalLengthOption.defaultOption(in: capabilities.lenses) ?? .demoWide
            }
        case .front:
            if lens.kind != .front { backCameraLens = lens }
            cameraPosition = .front
            if isDemo {
                capabilities = .demo(for: .front)
                lens = .demoFront
            }
        }
        transport.submit(.setCameraPosition(position))
    }

    func toggleCameraPosition() {
        setCameraPosition(cameraPosition == .back ? .front : .back)
    }

    func show(_ destination: CameraPanel?) {
        guard phase == .idle, !isImporting else { return }
        if destination == .exposure, !isDemo {
            var next = exposure
            if next.autoShutter {
                let raw = telemetry.actualShutter
                if raw.isFinite, raw >= 1 {
                    let valid = ExposureSettings.shutters.filter { $0 >= preferences.frameRate }
                    if let snapped = valid.min(by: { abs(Double($0) - raw) < abs(Double($1) - raw) }) {
                        next.shutter = snapped
                    }
                }
            }
            if next.autoISO {
                let raw = telemetry.actualISO
                if raw.isFinite {
                    next.iso = GradeSettings.clamp(raw, to: 50...6400, fallback: next.iso)
                }
            }
            exposure = next.sanitized
        }
        setComparing(false)
        applyNavigation(destination)
        settleViewfinder()
    }

    func setCameraVisible(_ visible: Bool) {
        isCameraVisible = visible
        settleViewfinder()
    }

    func openGallery() {
        guard phase == .idle, !isImporting else { return }
        setComparing(false)
        panel = nil
        navigationPath = []
        fullScreenDestination = .gallery
        isCameraVisible = false
        settleViewfinder()
    }

    func closeGallery() {
        fullScreenDestination = nil
        if navigationPath.isEmpty && panel != .settings {
            isCameraVisible = isAppActive
        }
        settleViewfinder()
    }

    private func applyNavigation(_ destination: CameraPanel?) {
        switch destination {
        case .settings:
            panel = .settings
            fullScreenDestination = nil
            if navigationPath != [.settings] { navigationPath = [.settings] }
            isCameraVisible = false
        case .adjustments, .exposure, .recipes:
            navigationPath = []
            fullScreenDestination = nil
            panel = destination
            isCameraVisible = isAppActive
        case nil:
            navigationPath = []
            fullScreenDestination = nil
            panel = nil
            isCameraVisible = isAppActive
        }
    }

    private func settleViewfinder() {
        let galleryCovering = fullScreenDestination == .gallery
        let active: Bool
        if !isAppActive {
            active = false
        } else if isCaptureRequired {
            active = true
        } else {
            active = isCameraVisible && !galleryCovering
        }
        transport.submit(.setViewfinderActive(active, pauseCaptureStream: galleryCovering))
    }

    func setCaptureMode(_ mode: CaptureMode) {
        guard phase == .idle, !isCapturingPhoto else { return }
        commitGNDEdit()
        captureMode = mode
        transport.submit(.setCaptureMode(mode))
        scheduleSave()
    }

    func toggleLivePhoto() {
        guard canAdjust else { return }
        var next = preferences
        next.livePhoto.toggle()
        preferences = next.sanitized
        transport.submit(.configure(preferences))
        scheduleSave()
    }

    func setAppIcon(_ style: AppIconStyle) {
        guard canAdjust, preferences.appIcon != style else { return }
        let previous = preferences.appIcon
        preferences.appIcon = style
        scheduleSave()
        #if canImport(UIKit)
        guard !isDemo, UIApplication.shared.supportsAlternateIcons else { return }
        Task { [weak self] in
            do {
                try await UIApplication.shared.setAlternateIconName(style.alternateIconName)
            } catch {
                self?.preferences.appIcon = previous
                self?.scheduleSave()
                self?.errorMessage = error.localizedDescription
            }
        }
        #endif
    }

    private(set) var burstHoldDefersPhoto = false

    func triggerShutter() {
        if captureMode == .photo {
            guard !burstHoldDefersPhoto else { return }
            capturePhoto()
        } else { toggleRecording() }
    }

    func beginBurstCapture() {
        guard captureMode == .photo, !burstHoldDefersPhoto else { return }
        commitGNDEdit()
        burstHoldDefersPhoto = true
        isBurstCapturing = true
        transport.submit(.beginBurstCapture)
    }

    func endBurstCapture() {
        guard burstHoldDefersPhoto else { return }
        burstHoldDefersPhoto = false
        isBurstCapturing = false
        transport.submit(.endBurstCapture)
    }

    func capturePhoto() {
        if isDimmed { wake(); return }
        guard !isCapturingPhoto else { return }
        guard phase == .idle, panel != .settings, !showingRecentMovie, isReady, !isImporting,
              thermal != .critical, !isLUTPickerPresented, !showingLUTManager, recipeNamePrompt == nil else {
            notice = thermal == .critical ? L10n.tr("设备过热，冷却后再拍照") : L10n.tr("请等待导入完成")
            return
        }
        panel = nil
        navigationPath = []
        commitGNDEdit()
        setComparing(false)
        if let deferredExportNotice = pendingPhotoExportNotice {
            notice = deferredExportNotice
            pendingPhotoExportNotice = nil
        }
        photoCaptureGeneration &+= 1
        isCapturingPhoto = true
        photoFlashCount += 1
        transport.submit(.capturePhoto(photoCaptureGeneration))
    }

    func toggleRecording() {
        if isDimmed { wake(); return }
        switch phase {
        case .idle:
            guard panel != .settings, !showingRecentMovie, isReady, !isImporting, thermal != .critical, !isLUTPickerPresented, !showingLUTManager, recipeNamePrompt == nil else {
                notice = thermal == .critical ? L10n.tr("设备过热，冷却后再开始") : L10n.tr("请等待导入完成")
                return
            }
            panel = nil
            navigationPath = []
            commitGNDEdit()
            isDimmingSuppressed = false
            setComparing(false)
            phase = .starting
            startingAt = now()
            settleViewfinder()
            transport.submit(.startRecording)
        case .recording:
            phase = .stopping
            transport.submit(.stopRecording)
        case .starting:
            guard let startingAt, now().timeIntervalSince(startingAt) >= 0.35 else { return }
            self.startingAt = nil
            phase = .stopping
            transport.submit(.stopRecording)
        case .stopping:
            break
        }
    }

    func receive(_ event: CameraUIEvent) {
        switch event {
        case .recordingStarted(let date):
            guard phase == .starting else { return }
            startingAt = nil
            recordingStartedAt = date
            phase = .recording
        case .recordingStopped(let message):
            startingAt = nil
            phase = .idle
            recordingStartedAt = nil
            isDimmed = false
            notice = message
        case .failure(let message):
            startingAt = nil
            phase = .idle
            recordingStartedAt = nil
            isDimmed = false
            isCapturingPhoto = false
            errorMessage = message
        case .thermal(let state):
            thermal = state
            if state == .critical && (phase == .recording || phase == .starting) {
                startingAt = nil
                phase = .stopping
                transport.submit(.stopRecording)
            }
        case .dimmed(let value):
            isDimmed = value && phase == .recording && preferences.tripodDimming && !isDimmingSuppressed
            if isDimmed { setComparing(false) }
        case .systemOverlay(let active):
            isSystemOverlayActive = active
        case .audioLevels(let left, let right):
            telemetry.leftLevel = GradeSettings.clamp(left, to: 0...1, fallback: 0)
            telemetry.rightLevel = GradeSettings.clamp(right, to: 0...1, fallback: 0)
        case .availability(let available, let message):
            isReady = available; backendStatus = message
        case .capabilities(let value):
            capabilities = value
            if value.lenses.contains(lens) { break }
            if cameraPosition == .front, value.lenses.contains(.demoFront) {
                lens = .demoFront
            } else if let fallback = FocalLengthOption.defaultOption(in: value.lenses) {
                // Capability events describe the backend's available routes. Do not
                // submit another configuration while it is already publishing one.
                lens = fallback
            }
        case .preferencesApplied(let value, let effectiveLens):
            preferences = value
            lens = effectiveLens
            cameraPosition = effectiveLens.kind == .front ? .front : .back
            scheduleSave()
        case .gradeRestored(let value):
            grade = value; scheduleSave()
        case .whiteBalanceLocked(let temperature, let tint):
            guard !grade.autoWhiteBalance, temperature.isFinite, tint.isFinite else { return }
            grade.temperature = temperature; grade.tint = tint
            telemetry.actualTemperature = temperature
            scheduleSave()
        case .hardwareReadout(let shutter, let iso, let temperature):
            if shutter.isFinite, shutter >= 1 { telemetry.actualShutter = shutter }
            if iso.isFinite { telemetry.actualISO = iso }
            if temperature.isFinite { telemetry.actualTemperature = GradeSettings.clamp(temperature, to: 2000...10000, fallback: 5500) }
        case .exposureBiasChanged(let value):
            guard value.isFinite else { return }
            exposure.bias = GradeSettings.clamp(value, to: -3...3, fallback: exposure.bias)
            scheduleSave()
        case .movieAvailable(let url): lastMovieURL = url
        case .message(let message): notice = message
        case .photoShutterReleased(let generation, let holdForExportBacklog):
            if generation == photoCaptureGeneration { isCapturingPhoto = holdForExportBacklog }
        case .photoExportBackpressureCleared:
            isCapturingPhoto = false
        case .photoExportFailed(let generation, let message):
            if generation == photoCaptureGeneration { errorMessage = message }
            else { pendingPhotoExportNotice = message }
        case .photoCaptured(_, let url, let message):
            if let url { lastPhotoURL = url }
            notice = message
        case .histogram(let bins):
            telemetry.histogram = bins.prefix(256).map { GradeSettings.clamp($0, to: 0...1, fallback: 0) }
        case .deviceOrientation(let value):
            deviceOrientation = value
        case .activeStabilizationChanged(let value):
            activeStabilizationMode = value
        case .exposureDiagnosticProgress(let value):
            exposureDiagnosticProgress = value
        case .exposureDiagnosticFinished(let archiveURL, let error):
            exposureDiagnosticProgress = nil
            if let archiveURL {
                exposureDiagnosticShareURL = archiveURL
                showingExposureDiagnosticShare = true
            }
            if let error { errorMessage = error }
        }
    }

    func startExposureDiagnostic() {
        guard canAdjust, transport.isDemo == false else { return }
        transport.submit(.startExposureDiagnostic)
    }

    func cancelExposureDiagnostic() {
        transport.submit(.cancelExposureDiagnostic)
        exposureDiagnosticProgress = nil
    }

    func setComparing(_ value: Bool) {
        let allowed = value && phase == .idle && !isDimmed && panel != .settings
        guard allowed != isComparing else { return }
        isComparing = allowed
        transport.submit(.setComparing(allowed))
    }

    func focus(at point: FocusPoint) {
        guard !isDimmed, phase == .idle, panel != .settings else { return }
        let point = FocusPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
        focusPoint = point
        transport.submit(.focus(point))
        focusTask?.cancel()
        focusTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2.2)) } catch { return }
            self?.focusPoint = nil
        }
    }

    func wake(suppress: Bool = false) {
        isDimmed = false
        if suppress { isDimmingSuppressed = true }
        transport.submit(suppress ? .suppressDimming : .wake)
    }

    func sceneActive(_ active: Bool) {
        isAppActive = active
        setComparing(false)
        transport.submit(.sceneActive(active))
        if !active {
            flushSave()
            if phase == .recording || phase == .starting {
                startingAt = nil
                phase = .stopping
                transport.submit(.stopRecording)
            }
        } else if fullScreenDestination == nil && panel != .settings && navigationPath.isEmpty {
            isCameraVisible = true
        }
        settleViewfinder()
    }

    func applyRecipe(_ recipe: CameraRecipe) {
        guard canAdjust, hasLUTs(for: recipe.grade) else { return }
        grade = recipe.grade.sanitized
        selectedRecipeID = recipe.id
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func newRecipe() {
        guard canAdjust else { return }
        grade = GradeSettings()
        selectedRecipeID = nil
        adjustmentTab = .color
        show(.adjustments)
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func saveRecipe(named name: String) {
        guard canAdjust else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { errorMessage = L10n.tr("请输入预设名称。"); return }
        let recipe = CameraRecipe(name: uniqueName(String(clean.prefix(40))), grade: grade)
        recipes.append(recipe)
        selectedRecipeID = recipe.id
        flushSave()
        notice = L10n.tr("已保存「%@」", recipe.name)
    }

    func renameRecipe(_ recipe: CameraRecipe, to name: String) {
        guard canAdjust, !recipe.isBuiltIn, let index = recipes.firstIndex(where: { $0.id == recipe.id }) else { return }
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !name.isEmpty else { errorMessage = L10n.tr("请输入预设名称。"); return }
        guard !recipes.contains(where: { $0.id != recipe.id && $0.name == name }) else {
            errorMessage = L10n.tr("已有同名预设，请使用其他名称。"); return
        }
        recipes[index].name = name
        flushSave()
    }

    func updateRecipe(_ recipe: CameraRecipe) {
        guard canAdjust, !recipe.isBuiltIn, let index = recipes.firstIndex(where: { $0.id == recipe.id }) else { return }
        recipes[index].grade = grade
        selectedRecipeID = recipe.id
        flushSave()
        notice = L10n.tr("已更新预设")
    }

    func deleteRecipe(_ recipe: CameraRecipe) {
        guard canAdjust, !recipe.isBuiltIn else { return }
        recipes.removeAll { $0.id == recipe.id }
        if selectedRecipeID == recipe.id { selectedRecipeID = nil }
        flushSave()
    }

    func resetAdjustment() {
        guard canAdjust else { return }
        var defaults = selectedRecipe?.grade ?? GradeSettings()
        if defaults.baseID != LUTEntry.noneID, !allLUTs.contains(where: { $0.id == defaults.baseID }) {
            defaults.baseID = LUTEntry.noneID; defaults.baseStrength = 0
        }
        if defaults.lookID != LUTEntry.noneID, !allLUTs.contains(where: { $0.id == defaults.lookID }) {
            defaults.lookID = LUTEntry.noneID; defaults.lookStrength = 0
        }
        switch adjustmentTab {
        case .color:
            grade.baseID = defaults.baseID; grade.lookID = defaults.lookID
            grade.baseStrength = defaults.baseStrength; grade.lookStrength = defaults.lookStrength
            grade.lensID = defaults.lensID; grade.lensStrength = defaults.lensStrength
        case .texture:
            grade.deSharpen = defaults.deSharpen; grade.microContrast = defaults.microContrast
            grade.vignette = defaults.vignette; grade.halation = defaults.halation
            grade.mist = defaults.mist; grade.grain = defaults.grain
        case .optical:
            applyOpticalDefaults(from: defaults)
        case .whiteBalance:
            grade.temperature = defaults.temperature; grade.tint = defaults.tint
            grade.autoWhiteBalance = defaults.autoWhiteBalance
        }
        transport.submit(.applyGrade(grade))
        scheduleSave()
        notice = L10n.tr("已重置%@", adjustmentTab.rawValue)
    }

    func beginGNDEdit() {
        guard canAdjust, grade.gndEV > 0 else { return }
        gndSnapshotBeforeEdit = grade
        setComparing(false)
        panel = nil
        navigationPath = []
        isEditingGND = true
        isCameraVisible = isAppActive
        settleViewfinder()
    }

    func commitGNDEdit() {
        guard isEditingGND else { return }
        isEditingGND = false
        gndSnapshotBeforeEdit = nil
    }

    func cancelGNDEdit() {
        guard isEditingGND else { return }
        if let snapshot = gndSnapshotBeforeEdit {
            grade = snapshot.sanitized
            transport.submit(.applyGrade(grade))
            scheduleSave()
        }
        isEditingGND = false
        gndSnapshotBeforeEdit = nil
    }

    func setDiffusionType(_ type: DiffusionFilterType) {
        guard canAdjust else { return }
        var next = grade
        next.diffusionType = type
        next.legacyMistOverride = nil
        next.mist = next.resolvedDiffusionStrength
        grade = next.sanitized
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func setDiffusionGrade(_ grade: DiffusionFilterGrade) {
        guard canAdjust else { return }
        var next = self.grade
        next.diffusionGrade = grade
        next.legacyMistOverride = nil
        next.mist = next.resolvedDiffusionStrength
        self.grade = next.sanitized
        transport.submit(.applyGrade(self.grade))
        scheduleSave()
    }

    func setGNDEV(_ ev: Double) {
        guard canAdjust else { return }
        var next = grade
        next.gndEV = ev
        grade = next.sanitized
        if grade.gndEV <= 0 { commitGNDEdit() }
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func setGNDCenter(x: Double, y: Double) {
        guard canAdjust || isEditingGND else { return }
        var next = grade
        next.gndCenterX = x
        next.gndCenterY = y
        grade = next.sanitized
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func setGNDAngleDeg(_ degrees: Double) {
        guard canAdjust || isEditingGND else { return }
        var next = grade
        next.gndAngleDeg = degrees
        grade = next.sanitized
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func setGNDWidth(_ width: Double) {
        guard canAdjust || isEditingGND else { return }
        var next = grade
        next.gndWidth = width
        grade = next.sanitized
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func resetOpticalFilters() {
        guard canAdjust else { return }
        applyOpticalDefaults(from: GradeSettings())
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func resetGNDGeometry() {
        guard canAdjust || isEditingGND else { return }
        var next = grade
        next.gndCenterX = 0.5
        next.gndCenterY = 0.33
        next.gndAngleDeg = 0
        next.gndWidth = 0.35
        next.gndFlipped = false
        grade = next.sanitized
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func flipGND() {
        guard canAdjust || isEditingGND else { return }
        var next = grade
        next.gndFlipped.toggle()
        grade = next.sanitized
        transport.submit(.applyGrade(grade))
        scheduleSave()
    }

    func levelGND() {
        setGNDAngleDeg(0)
    }

    private func applyOpticalDefaults(from defaults: GradeSettings) {
        grade.diffusionType = defaults.diffusionType
        grade.diffusionGrade = defaults.diffusionGrade
        grade.legacyMistOverride = defaults.legacyMistOverride
        grade.mist = defaults.mist
        grade.gndEV = defaults.gndEV
        grade.gndCenterX = defaults.gndCenterX
        grade.gndCenterY = defaults.gndCenterY
        grade.gndAngleDeg = defaults.gndAngleDeg
        grade.gndWidth = defaults.gndWidth
        grade.gndFlipped = defaults.gndFlipped
        grade = grade.sanitized
    }

    func resetPreferences() {
        guard canAdjust else { return }
        preferences = CameraPreferences()
        exposure = ExposureSettings()
        transport.submit(.configure(preferences))
        transport.submit(.setExposure(exposure))
        flushSave()
        notice = L10n.tr("已恢复拍摄设置")
    }

    func importLUT(_ url: URL, slot: LUTSlot) async {
        guard canAdjust else { return }
        isImporting = true
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            isImporting = false
        }
        let directory = lutDirectory
        do {
            var entry = try await Task.detached(priority: .userInitiated) {
                try CubeLUTImporter.importFile(url, slot: slot, directory: directory)
            }.value
            entry.name = uniqueLUTName(entry.name, slot: entry.slot)
            entry.cartridgeAppearance = await Self.suggestedCartridgeAppearance(for: entry, lutDirectory: directory)
            if entry.slot == .base {
                entry.cameraIconID = await suggestCameraIconID(for: entry, existing: importedLUTs)
            }
            importedLUTs.append(entry)
            // Use direct mutation while the import guard still owns the operation.
            if entry.slot == .base { grade.baseID = entry.id } else { grade.lookID = entry.id }
            transport.submit(.applyGrade(grade))
            flushSave()
            notice = L10n.tr("已导入「%@」", entry.name)
        } catch { errorMessage = error.localizedDescription }
    }

    func importLUTs(_ urls: [URL], preferredSlot: LUTSlot? = nil) async -> Int {
        guard canAdjust, !urls.isEmpty else { return 0 }
        isImporting = true
        defer { isImporting = false }
        let directory = lutDirectory
        var importedCount = 0
        var lastError: String?
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                var entry = try await Task.detached(priority: .userInitiated) {
                    try CubeLUTImporter.importFile(url, slot: preferredSlot, directory: directory)
                }.value
                entry.name = uniqueLUTName(entry.name, slot: entry.slot)
                entry.cartridgeAppearance = await Self.suggestedCartridgeAppearance(for: entry, lutDirectory: directory)
                if entry.slot == .base {
                    entry.cameraIconID = await suggestCameraIconID(for: entry, existing: importedLUTs)
                }
                importedLUTs.append(entry)
                importedCount += 1
            } catch { lastError = error.localizedDescription }
        }
        if let lastError { errorMessage = lastError }
        if importedCount > 0 {
            flushSave()
            notice = L10n.tr("已导入 %lld 个 LUT", importedCount)
        }
        return importedCount
    }

    func renameLUT(_ entry: LUTEntry, to name: String) {
        guard canAdjust, entry.isImported, let index = importedLUTs.firstIndex(where: { $0.id == entry.id }) else { return }
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !clean.isEmpty else { errorMessage = L10n.tr("请输入 LUT 名称。"); return }
        guard !allLUTs.contains(where: { $0.id != entry.id && $0.name == clean }) else {
            errorMessage = L10n.tr("已有同名 LUT，请使用其他名称。")
            return
        }
        importedLUTs[index].name = clean
        flushSave()
    }

    func setLUTSlot(_ entry: LUTEntry, to slot: LUTSlot) {
        guard canAdjust, entry.isImported, let index = importedLUTs.firstIndex(where: { $0.id == entry.id }) else { return }
        if entry.isTechnicalLogBase && slot == .look {
            errorMessage = L10n.tr("Log 还原型 LUT 仅支持作为底色（还原）。")
            return
        }
        importedLUTs[index].slot = slot
        if slot == .base, importedLUTs[index].cameraIconID == nil {
            let snapshot = importedLUTs[index]
            Task {
                let iconID = await suggestCameraIconID(for: snapshot)
                guard let idx = importedLUTs.firstIndex(where: { $0.id == snapshot.id }) else { return }
                importedLUTs[idx].cameraIconID = iconID
                flushSave()
            }
        }
        flushSave()
    }

    func updateLUTCameraIcon(_ entry: LUTEntry, to iconID: String?) {
        guard canAdjust, entry.isImported,
              let index = importedLUTs.firstIndex(where: { $0.id == entry.id }) else { return }
        if let iconID, !CameraIconCatalog.isValid(id: iconID) { return }
        importedLUTs[index].cameraIconID = iconID
        flushSave()
    }

    func suggestCameraIconID(for entry: LUTEntry) async -> String {
        await suggestCameraIconID(for: entry, existing: importedLUTs)
    }

    private func suggestCameraIconID(for entry: LUTEntry, existing: [LUTEntry]) async -> String {
        let directory = lutDirectory
        return await Task.detached(priority: .utility) {
            CameraIconCatalog.suggestIconID(for: entry, lutDirectory: directory, existingEntries: existing)
        }.value
    }

    func lutUsage(_ entry: LUTEntry) -> (inCurrentGrade: Bool, recipeCount: Int) {
        let inCurrent = grade.baseID == entry.id || grade.lookID == entry.id
        let count = recipes.filter {
            !$0.isBuiltIn && ($0.grade.baseID == entry.id || $0.grade.lookID == entry.id)
        }.count
        return (inCurrent, count)
    }

    func updateLUTAppearance(_ entry: LUTEntry, to appearance: CartridgeAppearance?) {
        guard canAdjust, entry.isImported, let index = importedLUTs.firstIndex(where: { $0.id == entry.id }) else { return }
        importedLUTs[index].cartridgeAppearance = appearance
        flushSave()
    }

    func applyAppearanceToAllImported(_ template: CartridgeAppearance) {
        guard canAdjust else { return }
        for index in importedLUTs.indices {
            let entry = importedLUTs[index]
            guard entry.slot == .look, !entry.isTechnicalLogBase else { continue }
            let existing = importedLUTs[index].cartridgeAppearance ?? CartridgeAppearance.automatic(for: entry)
            importedLUTs[index].cartridgeAppearance = existing.applyingStyle(from: template)
        }
        flushSave()
    }

    func saveCartridgeCoverImageData(_ data: Data, for entryID: String) throws -> String {
        let sanitized = entryID.replacingOccurrences(of: "/", with: "_")
        let coverName = "cover-\(sanitized)-\(UUID().uuidString).jpg"
        guard coverName == URL(fileURLWithPath: coverName).lastPathComponent else {
            throw UIDataError.invalid("封面文件名无效。")
        }
        try FileManager.default.createDirectory(at: coverDirectory, withIntermediateDirectories: true)
        #if canImport(UIKit)
        guard let image = UIImage(data: data),
              let resized = Self.resizeCartridgeCoverImage(image),
              let jpeg = resized.jpegData(compressionQuality: 0.88) else {
            throw UIDataError.invalid("封面图片无法处理。")
        }
        try jpeg.write(to: coverDirectory.appendingPathComponent(coverName), options: .atomic)
        #else
        try data.write(to: coverDirectory.appendingPathComponent(coverName), options: .atomic)
        #endif
        return coverName
    }

    func deleteLUT(_ entry: LUTEntry) {
        guard canAdjust, entry.isImported else { return }
        if let coverName = entry.cartridgeAppearance?.customImageFileName,
           coverName == URL(fileURLWithPath: coverName).lastPathComponent {
            let coverURL = coverDirectory.appendingPathComponent(coverName)
            if FileManager.default.fileExists(atPath: coverURL.path) {
                try? FileManager.default.removeItem(at: coverURL)
            }
        }
        guard let name = entry.fileName, name == URL(fileURLWithPath: name).lastPathComponent else { return }
        let fileURL = lutDirectory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do { try FileManager.default.removeItem(at: fileURL) } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        importedLUTs.removeAll { $0.id == entry.id }
        var gradeChanged = false
        if grade.baseID == entry.id { grade.baseID = LUTEntry.noneID; grade.baseStrength = 0; gradeChanged = true }
        if grade.lookID == entry.id { grade.lookID = LUTEntry.noneID; grade.lookStrength = 0; gradeChanged = true }
        for index in recipes.indices where !recipes[index].isBuiltIn {
            if recipes[index].grade.baseID == entry.id { recipes[index].grade.baseID = LUTEntry.noneID; recipes[index].grade.baseStrength = 0 }
            if recipes[index].grade.lookID == entry.id { recipes[index].grade.lookID = LUTEntry.noneID; recipes[index].grade.lookStrength = 0 }
        }
        if gradeChanged { transport.submit(.applyGrade(grade)) }
        flushSave()
        notice = L10n.tr("已删除「%@」", entry.name)
    }

    func importRecipe(_ url: URL) {
        guard canAdjust else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 65536 else {
                throw UIDataError.invalid("预设文件不能大于 64 KB。")
            }
            let value = try JSONDecoder().decode(RecipeTransfer.self, from: Data(contentsOf: url))
            guard value.version == 1, !value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw UIDataError.invalid("预设版本或名称无效。")
            }
            var grade = value.grade
            if grade.baseID != LUTEntry.noneID, !allLUTs.contains(where: { $0.id == grade.baseID }), let name = value.baseName {
                let matches = allLUTs.filter { $0.name == name }
                if matches.count == 1 { grade.baseID = matches[0].id }
            }
            if grade.lookID != LUTEntry.noneID, !allLUTs.contains(where: { $0.id == grade.lookID }), let name = value.lookName {
                let matches = allLUTs.filter { $0.name == name }
                if matches.count == 1 { grade.lookID = matches[0].id }
            }
            guard hasLUTs(for: grade) else { return }
            let recipe = CameraRecipe(name: uniqueName(String(value.name.prefix(40))), grade: grade.sanitized)
            recipes.append(recipe)
            applyRecipe(recipe)
            flushSave()
            notice = L10n.tr("已导入「%@」", recipe.name)
        } catch { errorMessage = error.localizedDescription }
    }

    func exportRecipe(_ recipe: CameraRecipe) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(RecipeTransfer(name: recipe.name, grade: recipe.grade,
                                                baseName: lutName(recipe.grade.baseID), lookName: lutName(recipe.grade.lookID)))
    }

    func flushSave() {
        saveTask?.cancel()
        do {
            try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
            let archive = UIArchive(grade: grade, exposure: exposure, preferences: preferences,
                                    importedLUTs: importedLUTs, recipes: recipes.filter { !$0.isBuiltIn },
                                    selectedRecipeID: selectedRecipeID, captureMode: captureMode)
            try JSONEncoder().encode(archive).write(to: storageDirectory.appendingPathComponent("ui-state.json"), options: .atomic)
        } catch { errorMessage = L10n.tr("未能保存配置：%@", error.localizedDescription) }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.flushSave()
        }
    }

    private func restore() {
        let url = storageDirectory.appendingPathComponent("ui-state.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let archive = try JSONDecoder().decode(UIArchive.self, from: Data(contentsOf: url))
            guard archive.version == 1 else { throw UIDataError.invalid("配置版本不受支持。") }
            importedLUTs = archive.importedLUTs.filter { entry in
                guard let name = entry.fileName, name == URL(fileURLWithPath: name).lastPathComponent else { return false }
                return FileManager.default.fileExists(atPath: lutDirectory.appendingPathComponent(name).path)
            }
            for index in importedLUTs.indices where importedLUTs[index].isTechnicalLogBase && importedLUTs[index].slot == .look {
                importedLUTs[index].slot = .base
            }
            let availableIDs = Set(allLUTs.map(\.id)).union([LUTEntry.noneID])
            var identifiers = Set(recipes.map(\.id))
            for var recipe in archive.recipes where identifiers.insert(recipe.id).inserted {
                recipe.isBuiltIn = false
                recipe.grade = recipe.grade.sanitized
                if !availableIDs.contains(recipe.grade.baseID) {
                    recipe.grade.baseID = LUTEntry.noneID; recipe.grade.baseStrength = 0
                }
                if !availableIDs.contains(recipe.grade.lookID) {
                    recipe.grade.lookID = LUTEntry.noneID; recipe.grade.lookStrength = 0
                }
                recipes.append(recipe)
            }
            grade = archive.grade.sanitized
            var missingLUT = false
            if grade.baseID != LUTEntry.noneID, !allLUTs.contains(where: { $0.id == grade.baseID }) {
                grade.baseID = LUTEntry.noneID; grade.baseStrength = 0; missingLUT = true
            }
            if grade.lookID != LUTEntry.noneID, !allLUTs.contains(where: { $0.id == grade.lookID }) {
                grade.lookID = LUTEntry.noneID; grade.lookStrength = 0; missingLUT = true
            }
            if importedLUTs.contains(where: { $0.id == grade.lookID && $0.isTechnicalLogBase }) {
                grade.lookID = LUTEntry.noneID; grade.lookStrength = 0
            }
            exposure = archive.exposure.sanitized
            preferences = archive.preferences.sanitized
            if exposure.shutter < preferences.frameRate {
                exposure.shutter = ExposureSettings.shutters.first { $0 >= preferences.frameRate * 2 } ?? 120
            }
            selectedRecipeID = archive.selectedRecipeID
            captureMode = archive.captureMode ?? .video
            if missingLUT { notice = L10n.tr("部分 LUT 文件缺失，已停用对应 LUT") }
        } catch { errorMessage = L10n.tr("无法读取上次配置，已使用默认值：%@", error.localizedDescription) }
    }

    private func hasLUTs(for value: GradeSettings) -> Bool {
        let hasBase = value.baseID == LUTEntry.noneID || allLUTs.contains(where: { $0.id == value.baseID })
        let hasLook = value.lookID == LUTEntry.noneID || allLUTs.contains(where: { $0.id == value.lookID })
        guard hasBase, hasLook else {
            errorMessage = L10n.tr("请先导入这份预设使用的 BASE 和 LOOK LUT。")
            return false
        }
        return true
    }

    private func uniqueName(_ name: String) -> String {
        var value = name
        var suffix = 2
        while recipes.contains(where: { $0.name == value }) { value = "\(name) \(suffix)"; suffix += 1 }
        return value
    }

    func uniqueLUTName(_ name: String, slot: LUTSlot) -> String {
        var value = name
        var suffix = 2
        while allLUTs.contains(where: { $0.slot == slot && $0.name == value }) {
            value = "\(name) \(suffix)"
            suffix += 1
        }
        return value
    }

    private static func suggestedCartridgeAppearance(for entry: LUTEntry, lutDirectory: URL) async -> CartridgeAppearance? {
        guard entry.slot == .look, !entry.isTechnicalLogBase, let fileName = entry.fileName else { return nil }
        return await Task.detached(priority: .utility) {
            let fileURL = lutDirectory.appendingPathComponent(fileName)
            guard let data = try? Data(contentsOf: fileURL),
                  let text = String(data: data, encoding: .utf8),
                  let cube = try? CubeLUTImporter.parseCube(text) else {
                return CartridgeAppearance.automatic(for: entry)
            }
            return CartridgeAppearance.recommended(from: cube, entry: entry)
        }.value
    }

    #if canImport(UIKit)
    private static func resizeCartridgeCoverImage(_ image: UIImage) -> UIImage? {
        let maxEdge: CGFloat = 640
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, maxEdge / longest)
        guard scale < 1 else { return image }
        let target = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        return renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    }
    #endif
}
