"""Static integration guards; these do not substitute for Swift/iOS or device tests."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
checks = 0


def check(condition, message):
    global checks
    checks += 1
    assert condition, message


def source(path):
    return (ROOT / path).read_text(encoding="utf-8")


swift_files = list((ROOT / "ios").rglob("*.swift"))
owners = [p.relative_to(ROOT).as_posix() for p in swift_files if "CMMotionManager()" in p.read_text(encoding="utf-8")]
check(owners == ["ios/Camera/MotionTelemetryService.swift"], "exactly one motion manager")
motion = source(owners[0])
check("private init()" in motion and "static let shared" in motion, "singleton construction")
check("recording = 4, preview = 25" in motion and "stopped = 0" in motion, "25/4/0Hz lifecycle")
check("startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue)" in motion, "explicit fused reference frame")
check("motion.rotationRate" in motion and "stopDeviceMotionUpdates()" in motion, "fused rate and sensor shutdown")
check("if $0.epoch == epoch" in motion, "old motion callbacks rejected after stop/restart")
check(not any("startGyroUpdates(" in p.read_text(encoding="utf-8") for p in swift_files), "no raw gyro stream")
monitor = source("ios/Camera/StreamMotionMonitor.swift")
check("MotionTelemetryService.shared.snapshot" in monitor, "legacy sleep monitor shares fused telemetry")
renderer = source("ios/App/M0Harness/M0ProbeRenderer.swift")
completion = renderer[renderer.index("command.addCompletedHandler { completed in"):]
copy_at = completion.index("self.frameFlow.copyHistogram(")
hop_at = completion.index("self.queue.async {")
release_at = completion.index("self.recycleGPUSlot(bufferIndex)")
check(copy_at < release_at < hop_at, "histogram copy and GPU slot return precede serial hop")
check("self.pyramid.readHistogram(slot:" not in completion[:release_at], "no deferred ring dereference")
check("let enableHist = (workMode == .idle1080p || liveRecordingMeter)" in renderer
      and "(currentRecording != nil || currentMedia != nil)" in renderer
      and "histogramConsumer && !diagnosticAuditsEnabled" in renderer,
      "live recording retains metering; diagnostic recording stays clean")
flow = source("ios/Renderer/MetalRenderer.swift")
check("Array(UnsafeBufferPointer(start: ptr, count: 256))" in flow and "controller?.submit(counts: counts" in flow,
      "owning 1KiB value reaches control queue")
ae = source("ios/Camera/ExposureAEController.swift")
check("DispatchQueue(label: \"com.halation65.camera.control\"" in ae and "OSAllocatedUnfairLock" in ae,
      "serial control math and atomic admission")
check("lockForConfiguration(" not in ae, "controller cannot lock camera hardware")
check("H65_LIVE_UI" not in ae and "LUTEntry" not in ae and "GradeSettings" not in ae,
      "standalone AE math has no live UI dependency")
check("func s9Error(" in ae and "hypot(a - b, eps)" in ae, "smooth S9 metering available to host tests")
check("self.bias + self.lutHeadroomBiasEV" in ae, "separate user and LUT biases feed S9")
check(all(f'"{key}"' in ae for key in ("L_p50", "L_p95", "L_p99", "deltaEV", "stepEV", "userExposureBiasEV")),
      "M4 telemetry names preserved")
camera = source("ios/Camera/CameraSessionManager.swift")
sink = camera[camera.index("private func applyExposure("):camera.index("private func configure(_ selection:")]
check("dispatchPrecondition(condition: .onQueue(queue))" in sink, "hardware sink queue ownership")
check("self.queue.async { self.applyExposure" in camera, "hardware sink always dispatched to session queue")
check("CMSyncConvertTime(sync, from: deviceClock, to: sessionClock)" in sink and "sync.isNumeric" in sink,
      "numeric sync converted from device to session clock")
check("exposureAE.accepts(context)" in sink and "exposureAE.claimHardwareTarget(" in sink,
      "stale request rejected before lock and atomically claimed after lock")
check("savedControls == nil" in sink, "wake saved controls protected")
check("|| self.exposureAE.isAdjustingExposure" in camera, "M3 warmup waits for custom AE convergence")
model = source("ios/App/M0Harness/M0Batch1Model.swift")
check("renderer.exposureAE = camera.exposureAE" in model, "live histogram consumer connected")
coordinator = source("ios/Media/VideoRecorderCoordinator.swift")
check(coordinator.index("self.camera.beginRecordingControlLock()") < coordinator.index("let transport = try M3VideoRenderHandoff"),
      "recording AE invalidated before encoder preparation")
print(f"M4 Step1 static integration PASS {checks} checks (not Swift compilation/device evidence)")
