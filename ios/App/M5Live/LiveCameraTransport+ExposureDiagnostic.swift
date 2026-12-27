#if os(iOS)
import AVFoundation
import Foundation

extension LiveCameraTransport {
    func emitExposureDiagnosticProgress(_ value: ExposureDiagnosticProgress?) {
        onEvent?(.exposureDiagnosticProgress(value))
    }

    func emitExposureDiagnosticFinished(archiveURL: URL?, error: String?) {
        exposureDiagnosticRunning = false
        onEvent?(.exposureDiagnosticFinished(archiveURL: archiveURL, error: error))
    }

    func exposureDiagnosticCanStart() -> Bool {
        ready && active && viewing && !recording && !starting && stopTask == nil && captureMode == .video
    }

    func exposureDiagnosticGrade() -> GradeSettings { grade }
    func exposureDiagnosticExposure() -> ExposureSettings { exposure }
    func exposureDiagnosticPreferences() -> CameraPreferences { preferences }
    func exposureDiagnosticLens() -> FocalLengthOption { acceptedLens }

    func exposureDiagnosticLensPosition() async -> Float {
        await withCheckedContinuation { c in
            camera.exposureAE.controlQueue.async {
                c.resume(returning: 0.45)
            }
        }
    }

    func exposureDiagnosticPrepare(lensPosition: Float) async throws {
        try await camera.setFocusPositionForValidation(lensPosition)
        preferences.resolution = "1080p"
        preferences.frameRate = 60
        enqueueConfiguration()
        await configurationTask?.value
        await gradeTask?.value
        await exposureTask?.value
    }

    func exposureDiagnosticRestore(saved: ExposureDiagnosticRunner.SavedState) async {
        grade = saved.grade
        exposure = saved.exposure
        preferences = saved.preferences
        desiredLens = saved.lens
        await camera.restoreDiagnosticHardware()
        await camera.restoreDiagnosticFocus()
        camera.setDiagnosticCustomAEActive(LiveCapturePolicy.isStandardNaturalColor(grade: saved.grade)
            ? false : true)
        enqueueConfiguration()
        enqueueGrade()
        enqueueExposure()
    }

    func exposureDiagnosticAttachDiagnosticSamples() {
        camera.exposureAE.onDiagnosticSample = { [weak runner = exposureDiagnosticRunner] sample in
            Task { @MainActor in runner?.appendSample(sample) }
        }
    }

    func exposureDiagnosticDetachDiagnosticSamples() {
        camera.exposureAE.onDiagnosticSample = nil
    }

    func exposureDiagnosticHardwareSnapshot(droppedFrames: Int = 0) async -> CameraSessionManager.DiagnosticHardwareSnapshot? {
        await camera.diagnosticHardwareSnapshot(droppedFrames: droppedFrames)
    }

    func exposureDiagnosticResetDroppedFrames() { camera.resetDiagnosticDroppedFrames() }

    func exposureDiagnosticDroppedFrames() async -> Int { await camera.diagnosticAccumulatedDroppedFrames() }

    func exposureDiagnosticSoftToeF() async -> Double {
        guard let hw = await camera.readUIHardware(), let selection else { return 0 }
        return Double(OpticalModulator.computeSoftBlackToeFactor(currentISO: Float(hw.iso), tier: selection.tier))
    }

    func exposureDiagnosticMotionStats(since: Double) async -> (peak: Double, mean: Double, peakAccel: Double) {
        let motion = MotionTelemetryService.shared
        let end = ProcessInfo.processInfo.systemUptime
        var peak = 0.0, sum = 0.0
        var count = 0
        var peakAccel = 0.0
        var t = since
        while t <= end {
            if let sample = motion.snapshot(at: t) {
                peak = max(peak, sample.rotationMagnitude)
                sum += sample.rotationMagnitude
                count += 1
            }
            t += 0.05
        }
        if peakAccel == 0, let last = motion.snapshot(at: end) { peakAccel = last.rotationMagnitude }
        let mean = count > 0 ? sum / Double(count) : 0
        return (peak, mean, peakAccel)
    }

    func exposureDiagnosticMainsFrequencyHz() -> Double { preferences.mainsFrequency == 50 ? 50 : 60 }

    func exposureDiagnosticRestoreCustomAE(for spec: ExposureDiagnosticRunner.GroupSpec) {
        if spec.id == "N3" || spec.id == "N4" || spec.id == "N6" {
            camera.setDiagnosticCustomAEActive(true)
        }
    }

    func exposureDiagnosticApply(spec: ExposureDiagnosticRunner.GroupSpec, savedGrade: GradeSettings,
                                 n1: CameraSessionManager.DiagnosticHardwareSnapshot?,
                                 n4: CameraSessionManager.DiagnosticHardwareSnapshot?) async throws {
        exposureDiagnosticDetachDiagnosticSamples()
        await camera.restoreDiagnosticHardware()
        if spec.fps != preferences.frameRate {
            preferences.frameRate = spec.fps
            try await camera.reconfigureDiagnosticFrameRate(spec.fps)
        }
        let locksWB = spec.id == "N2" || spec.id == "N3" || spec.id == "N5" || spec.id == "N7"
        if spec.lumix {
            var lumix = GradeSettings(baseID: "lumix-standard", lookID: LUTEntry.noneID, baseStrength: 1, lookStrength: 0)
            lumix.autoWhiteBalance = locksWB ? false : true
            if spec.effectsOn {
                lumix.deSharpen = savedGrade.deSharpen
                lumix.microContrast = savedGrade.microContrast
                lumix.halation = savedGrade.halation
                lumix.grain = savedGrade.grain
                lumix.vignette = savedGrade.vignette
                lumix.mist = savedGrade.mist
                lumix.diffusionType = savedGrade.diffusionType
                lumix.diffusionGrade = savedGrade.diffusionGrade
                lumix.legacyMistOverride = savedGrade.legacyMistOverride
                lumix.gndEV = savedGrade.gndEV
                lumix.gndCenterX = savedGrade.gndCenterX
                lumix.gndCenterY = savedGrade.gndCenterY
                lumix.gndAngleDeg = savedGrade.gndAngleDeg
                lumix.gndWidth = savedGrade.gndWidth
                lumix.gndFlipped = savedGrade.gndFlipped
            }
            grade = lumix
        } else {
            grade = GradeSettings()
            grade.autoWhiteBalance = true
        }
        preferences.cinemaAWB = !spec.nativeWB && !locksWB
        exposure = ExposureSettings(shutter: 48, iso: 100, bias: 0, autoShutter: true, autoISO: true, locked: false)
        enqueueGrade()
        enqueueExposure()
        await gradeTask?.value
        await exposureTask?.value
        await configurationTask?.value
        exposureDiagnosticRestoreCustomAE(for: spec)
        if spec.id == "N2", let n1 {
            try await lockDiagnostic(from: n1, lockAE: true, lockWB: true)
        } else if spec.id == "N3", let n1 {
            try await lockDiagnostic(from: n1, lockAE: false, lockWB: true)
            camera.setDiagnosticCustomAEActive(true)
        } else if spec.id == "N5", let n4 {
            try await lockDiagnostic(from: n4, lockAE: true, lockWB: true)
        } else if spec.id == "N7", let n4 {
            try await lockDiagnostic(from: n4, lockAE: true, lockWB: true,
                isoOverride: Float(n4.iso), shutterOverride: 1.0 / 100.0)
        }
    }

    private func lockDiagnostic(from snap: CameraSessionManager.DiagnosticHardwareSnapshot,
                                lockAE: Bool, lockWB: Bool,
                                isoOverride: Float? = nil, shutterOverride: Double? = nil) async throws {
        guard lockAE || lockWB else { return }
        var gains = AVCaptureDevice.WhiteBalanceGains()
        if snap.wbGainsRGB.count == 3 {
            gains.redGain = Float(snap.wbGainsRGB[0])
            gains.greenGain = Float(snap.wbGainsRGB[1])
            gains.blueGain = Float(snap.wbGainsRGB[2])
        }
        let iso: Float? = lockAE ? (isoOverride ?? Float(snap.iso)) : nil
        let shutter: Double? = lockAE ? (shutterOverride ?? snap.shutterSeconds) : nil
        let wbGains: AVCaptureDevice.WhiteBalanceGains? = lockWB ? gains : nil
        try await camera.lockDiagnosticHardware(iso: iso, shutterSeconds: shutter, wbGains: wbGains,
            lensPosition: Float(snap.lensPosition))
    }

    func exposureDiagnosticRecord(seconds: Double, directory: URL, name: String) async throws -> URL {
        guard renderer != nil, let recorder, let selection else { throw UIDataError.invalid("录制器不可用") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let profile = VideoEncodingProfile.hevc10BitSDR_1_1_1(
            width: Int(CaptureResolution.fhd1080p.width), height: Int(CaptureResolution.fhd1080p.height), fps: selection.fps)
        let id = try await recorder.start(profile: profile, orientation: captureOrientation,
            withAudio: false, mirrored: false, exportDirectory: directory, skipPhotosImport: true)
        _ = try await waitRecordingSeconds(seconds, recorder: recorder)
        let result = await recorder.stop(reason: "exposureDiag")
        guard let result, result.hasVideo else { throw UIDataError.invalid("诊断短片未生成") }
        if let exportError = result.diagnosticExportError {
            throw UIDataError.invalid("诊断短片导出失败：\(exportError)")
        }
        let src = directory.appendingPathComponent(result.clip.movie)
        let dst = directory.appendingPathComponent("\(name).mov")
        if FileManager.default.fileExists(atPath: dst.path) { try FileManager.default.removeItem(at: dst) }
        try FileManager.default.moveItem(at: src, to: dst)
        _ = id
        return dst
    }

    private func waitRecordingSeconds(_ seconds: Double, recorder: VideoRecorderCoordinator) async throws {
        let start = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - start < seconds {
            try Task.checkCancellation()
            if recorder.state == .idle { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        recorder.requestStop(reason: "exposureDiagTimeout")
    }
}
#endif