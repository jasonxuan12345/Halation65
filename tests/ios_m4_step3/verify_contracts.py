"""Static wiring checks only; device optics/EIS acceptance remains separate."""
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
def read(p): return (ROOT/p).read_text(encoding="utf-8")
checks = 0
def check(ok, message):
    global checks
    checks += 1
    assert ok, message
camera = read("ios/Camera/CameraSessionManager.swift")
renderer = read("ios/App/M0Harness/M0ProbeRenderer.swift")
optics = read("ios/Camera/StabilizationOpticalSync.swift")
telemetry = read("ios/Camera/M4TelemetryRecorder.swift")
shader = read("ios/Renderer/Shaders/Pass1MainOptical.metal")
check(camera.count("isCameraIntrinsicMatrixDeliveryEnabled = true") == camera.count("isCameraIntrinsicMatrixDeliverySupported"), "intrinsics enabled only when supported")
check("kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix" not in renderer, "live breathing no longer depends on intrinsics")
check("opticalSync.sample(position: frameDevice.lensPosition" in camera, "live lensPosition sampling")
check("device.isFocusModeSupported(.autoFocus) || device.isFocusModeSupported(.continuousAutoFocus)" in camera, "fixed lens capability detection")
check("guard autofocusSupported" in optics and "reset(); return 1" in optics, "fixed focus bypass")
check("profiles[deviceID]" in optics and "profileSource" in optics, "physical camera profiles with provenance")
check("self.configure(selection" in camera and "activeVideoStabilizationMode" in camera and "readBackStabilization(active.rawValue)" in camera, "post-commit active EIS readback")
check("focalLengthNormScale: opticalSync?.snapshot.focalScale ?? 1" in renderer, "optical snapshot reaches live uniforms")
check("(uvGate - 0.5f) * float2(gateAspect, 1.0f)" in shader, "pre-LUT vignette center remains fixed")
check("repeating: 5" in telemetry and "flushNow" in telemetry, "5s flush")
check("UIApplication.willResignActiveNotification" in telemetry and "beginBackgroundTask" in telemetry, "background forced flush budget")
check('event("thermalCritical", flush: true)' in telemetry, "critical forced flush")
check("capacity: 256" in telemetry and "ringDroppedRows" in telemetry, "bounded telemetry and explicit losses")
check("truncate(atOffset: offset)" in telemetry and "ring.removeFlushed()" in telemetry, "partial write rollback and retryable rows")
check("buttonLatencyMs" in telemetry and 'latest["buttonLatencyMs"]' not in telemetry, "hardware button latency is absent until measured")
print(f"M4 Step3 static integration PASS {checks} checks")
