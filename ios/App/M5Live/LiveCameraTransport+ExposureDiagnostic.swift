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
        enqueueConfiguration()
        enqueueGrade()
        enqueueExposure()
    }

    func exposureDiagnosticDetachDiagnosticSamples() {
        camera.exposureAE.onDiagnosticSample = nil
    }

    func exposureDiagnosticHardwareSnapshot(droppedFrames: Int = 0) async -> CameraSessionManager.DiagnosticHardwareSnapshot? {
        await camera.diagnosticHardwareSnapshot(droppedFrames: droppedFrames)
    }

    func exposureDiagnosticDroppedFrames() async -> Int { 0 }

    func exposureDiagnosticSoftToeF() async -> Double { 0 }

    func exposureDiagnosticMotionPeak(since: Double) async -> Double {
        let motion = MotionTelemetryService.shared
        guard let sample = motion.snapshot(at: ProcessInfo.processInfo.systemUptime) else { return 0 }
        return sample.rotationMagnitude
    }

    func exposureDiagnosticApply(spec: ExposureDiagnosticRunner.GroupSpec,
                                 n1: CameraSessionManager.DiagnosticHardwareSnapshot?,
                                 n4: CameraSessionManager.DiagnosticHardwareSnapshot?) async throws {
        if spec.fps != preferences.frameRate {
            preferences.frameRate = spec.fps
            try await camera.reconfigureDiagnosticFrameRate(spec.fps)
        }
        if spec.lumix {
            var lumix = GradeSettings(baseID: "lumix-standard", lookID: LUTEntry.noneID, baseStrength: 1, lookStrength: 0)
            lumix.autoWhiteBalance = spec.nativeWB
            if spec.effectsOn {
                lumix.deSharpen = 0.18; lumix.microContrast = 0.10; lumix.halation = 0.12; lumix.grain = 0.08; lumix.vignette = 0.06
            }
            grade = lumix
        } else {
            grade = GradeSettings()
            grade.autoWhiteBalance = true
        }
        preferences.cinemaAWB = !spec.nativeWB
        if spec.nativeAE {
            exposure = ExposureSettings(shutter: 48, iso: 100, bias: 0, autoShutter: true, autoISO: true, locked: false)
        } else {
            exposure = ExposureSettings(shutter: 48, iso: 100, bias: 0, autoShutter: true, autoISO: true, locked: false)
        }
        enqueueGrade()
        enqueueExposure()
        await gradeTask?.value
        await exposureTask?.value
        await configurationTask?.value
        camera.exposureAE.onDiagnosticSample = { [weak runner = exposureDiagnosticRunner] sample in
            Task { @MainActor in runner?.appendSample(sample) }
        }
        let lock = spec.id == "N2" || spec.id == "N3" ? n1 : (spec.id == "N5" ? n4 : nil)
        if spec.id == "N2", let lock {
            try await lockDiagnostic(from: lock, lockAE: true, lockWB: true)
        } else if spec.id == "N3", let lock {
            try await lockDiagnostic(from: lock, lockAE: false, lockWB: true)
        } else if spec.id == "N5", let lock {
            try await lockDiagnostic(from: lock, lockAE: true, lockWB: true)
        }
    }

    private func lockDiagnostic(from snap: CameraSessionManager.DiagnosticHardwareSnapshot,
                                lockAE: Bool, lockWB: Bool) async throws {
        guard lockAE || lockWB else { return }
        var gains = AVCaptureDevice.WhiteBalanceGains()
        if snap.wbGainsRGB.count == 3 {
            gains.redGain = Float(snap.wbGainsRGB[0])
            gains.greenGain = Float(snap.wbGainsRGB[1])
            gains.blueGain = Float(snap.wbGainsRGB[2])
        }
        let iso = lockAE ? Float(snap.iso) : Float(await camera.readUIHardware()?.iso ?? snap.iso)
        let shutter = lockAE ? snap.shutterSeconds : (await camera.readUIHardware()).map { 1.0 / max($0.shutter, 1e-6) } ?? snap.shutterSeconds
        if lockWB || lockAE {
            try await camera.lockDiagnosticHardware(iso: iso, shutterSeconds: shutter, wbGains: gains,
                lensPosition: Float(snap.lensPosition))
        }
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