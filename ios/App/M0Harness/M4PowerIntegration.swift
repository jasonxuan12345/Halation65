import AVFoundation
import UIKit

extension M0Batch1Model {
    func setM4Validation(_ enabled: Bool, thermal: CameraThermalState? = nil, motion: Double? = nil) {
        cameraPower.configureValidation(enabled, thermal: thermal, motion: motion)
        camera.m4Telemetry.update(["injectedThermalState": thermal.map { String($0.rawValue) } ?? "",
            "injectedGyroMag": motion.map { String($0) } ?? "", "validationAccelerated": String(enabled)])
    }
    func wakeM4Tripod(hardware: Bool = false) {
        cameraPower.touch(); tripodDimmed = false; hardwareControls.dimmed = false
        if hardware {
            hardwareToast = "已唤醒取景，再次按下停止录制"
            hardwareToastUntil = ProcessInfo.processInfo.systemUptime + 1.5
        }
        camera.m4Telemetry.event(hardware ? "hardwareWakeOnly" : "touchWakeOnly")
    }

    func m4Shutter(source: String, at origin: Double) async {
        guard !hardwareActionBusy, !batch3InBackground, !m4QuickRunning else {
            camera.m4Telemetry.event("shutterIgnoredBusy"); return
        }
        hardwareActionBusy = true
        defer { hardwareActionBusy = false }
        camera.m4Telemetry.update(["hardwareSource": source])
        if tripodDimmed { wakeM4Tripod(hardware: source == "physical"); return }
        if m4Recording { await stopM4Recording() }
        else if recordingActive { await stopBatch3Recording(reason: "user") }
        else if effectivePreviewPolicy.recordingAllowed { await startM4Recording() }
        else { hardwareToast = "设备温度过高，请等待降温"; hardwareToastUntil = origin + 1.5 }
        camera.m4Telemetry.update(["buttonLatencyMs": String((ProcessInfo.processInfo.systemUptime - origin) * 1000)])
        camera.m4Telemetry.event("shutterTrigger", flush: true)
    }

    func m4PowerTick() async {
        let recording = m3Recorder.map { $0.state != .idle && $0.state != .finalizing } ?? recordingActive
        let snapshot = await cameraPower.tick(fps: selection?.fps ?? fps, recording: recording,
            active: !batch3InBackground && ready && sleepStage != "deep")
        let p = snapshot.policy
        hudTransitionSeconds = p.hudOpacity < effectivePreviewPolicy.hudOpacity ? 1.5 : 0.25
        effectivePreviewPolicy = p; tripodDimmed = snapshot.tripod
        hardwareControls.dimmed = snapshot.tripod
        let viewing = ready && !batch3InBackground && sleepStage == "awake" && !m4QuickPresentShare && !thermalAlert
        hardwareControls.setEnabled(viewing)
        camera.setCameraControlsEnabled(viewing && !recording)
        idleTimer.update(activePreview: ready || m4DiagnosticsRunning, recording: recording || recordingActive,
            background: batch3InBackground, deepSleep: sleepStage == "deep")
        renderer?.setEffectivePreviewPowerPolicy(p)
        if !hardwareToast.isEmpty, ProcessInfo.processInfo.systemUptime > hardwareToastUntil { hardwareToast = "" }
        let key = "\(snapshot.thermal.rawValue)/\(snapshot.tripod)/\(p.divisor)/\(recording)"
        if key != powerPolicyKey {
            powerPolicyKey = key
            camera.m4Telemetry.update(["thermalState": String(snapshot.thermal.rawValue), "previewDivisor": String(p.divisor),
                "previewDim": String(p.dim), "hudOpacity": String(p.hudOpacity), "edrCap": String(p.edrCap),
                "tripodDimmed": String(snapshot.tripod), "serious1Tap": String(p.serious1Tap),
                "recordingAllowed": String(p.recordingAllowed), "idleTimerDisabled": String(IdleTimerCoordinator.validationIdleDisabled)])
            camera.m4Telemetry.event("effectivePowerPolicy", flush: snapshot.thermal == .critical)
        }
        let hintRecordingID = m3Recorder?.isDiagnosticRecording == true ? nil : m3Recorder?.activeRecordingID
        if let id = encodingSpeedPolicy.claim(recordingID: hintRecordingID, serious: p.serious1Tap) {
            let probe = await m3Recorder?.probeEncodingSpeed(true)
            encodingSpeedPolicy.complete(recordingID: id, delivered: probe != nil)
        }
        if snapshot.thermal == .critical {
            m3Recorder?.requestStop(reason: "thermalCritical")
            if recordingActive, !batch3Busy { await stopBatch3Recording(reason: "thermalCritical") }
            if !recording { hardwareToast = "设备温度过高，录制已禁用，请等待降温" }
            if !m4QuickRunning, !didAlertCritical { thermalAlert = true; didAlertCritical = true }
        } else {
            didAlertCritical = false
        }
        if p.serious1Tap, !recording, !m4QuickRunning, ready, !busy, !batch3Busy,
           ProcessInfo.processInfo.systemUptime - lastActivityUptime >= p.deepSleepSeconds {
            await sleepBatch3(deep: true, trigger: "thermalStandby")
        }
    }
}
