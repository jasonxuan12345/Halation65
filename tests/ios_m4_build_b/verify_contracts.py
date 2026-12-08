from pathlib import Path
root = Path(__file__).resolve().parents[2]
def read(p): return (root / p).read_text(encoding="utf-8")
renderer = read("ios/App/M0Harness/M0ProbeRenderer.swift")
runner = read("ios/App/M0Harness/M4BuildBValidation.swift")
panel = read("ios/App/M0Harness/M4OneClickPanel.swift")
assert "runM4BuildBValidation" in panel
assert "seq % UInt32(max(1, divisor)) == 0" in renderer
assert "effectivePower.minimumPresentDuration" in renderer
assert renderer.index("if needsDrawable {") < renderer.index("drawable = layer?.nextDrawable()")
assert "RecordingPreviewGate.shouldSkipPreview" in renderer
assert "shouldDropCameraFrame(recording: isRecordingLive(), admitted: admitted)" in renderer
assert "waitForRecordingSlot" in renderer
assert "holdingPermit" in renderer
assert "(workMode == .idle1080p || liveRecordingMeter)" in renderer
assert "(currentRecording != nil || currentMedia != nil)" in renderer
assert "histogramConsumer && !diagnosticAuditsEnabled" in renderer
assert "uiHistogramHandler != nil" in renderer
ae = read("ios/Camera/ExposureAEController.swift")
assert "!(recording && recordingLocksExposure)" in ae
assert "recording: context.recording" in ae
flow = read("ios/Renderer/MetalRenderer.swift")
assert "struct RecordingPreviewGate" in flow and "waitForRecordingSlot" in flow
assert "pendingPresentations >= 2" in flow and "previousDivisor > 1 && currentDivisor == 1" in flow
completion = renderer[renderer.index("command.addCompletedHandler { completed in"):]
assert completion.index("self.recycleGPUSlot(bufferIndex)") < completion.index("self.queue.async {")
assert "m4PowerEnabled ? effectivePower.serious1Tap" in renderer
assert "CAFrameRateRange(" not in read("ios/Renderer/DisplayRefreshController.swift")
assert "for (index, fps) in [60, 30, 24].enumerated()" in runner
assert "for cycle in 0..<10" in runner
assert 'let physicalAcceptance = "PENDING"' in runner
assert "M4QuickFiles.archive" in runner and "camera.m4Telemetry.export" in runner
assert 'report.state = "EXPORT_FAILED"' in runner and '"INTERRUPTED"' in runner
assert "max(actual, requested)" in read("ios/Camera/ThermalPowerGovernor.swift")
hardware = read("ios/Camera/HardwareControlCoordinator.swift")
assert "event.phase == .ended" in hardware
assert "if #available(iOS 17.2" in hardware and "@available(iOS 18.0" in hardware
assert "session.supportsControls" in hardware and "session.canAddControl" in hardware
assert "session.setControlsDelegate" in hardware
assert "setCameraControlsEnabled(!recording)" in read("ios/Camera/CameraSessionManager.swift")
print("M4 Build B integration contracts PASS")
