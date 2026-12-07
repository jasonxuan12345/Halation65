"""Read-only wiring guards, not substitutes for Swift compilation or device evidence."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
checks = 0
def read(path):
    return (ROOT / path).read_text(encoding="utf-8")
def check(condition, message):
    global checks
    checks += 1
    assert condition, message

camera = read("ios/Camera/CameraSessionManager.swift")
ae = read("ios/Camera/ExposureAEController.swift")
color = read("ios/Camera/IlluminanceCCTGate.swift")
sanitizer = read("ios/Camera/CameraWhiteBalanceSanitizer.swift")
coordinator = read("ios/Media/VideoRecorderCoordinator.swift")
ring = read("ios/Renderer/LutTextureRing.swift")
producer = read("ios/App/M0Harness/M0LutStressRunner.swift")
model = read("ios/App/M0Harness/M0Batch1Model.swift")
check("red.isFinite && green.isFinite && blue.isFinite" in sanitizer, "all WB channels checked")
check("else if let lastValidGains" in sanitizer and "else { candidate = calibration5500K() }" in sanitizer, "ordered WB fallback")
check("temperature: 5500, tint: 0" in sanitizer, "device-specific calibration")
check("Gains(red: 1, green: 1, blue: 1)" not in sanitizer, "no unity fallback")
check("whiteBalanceSanitizer = CameraWhiteBalanceSanitizer()" in camera, "physical lens cache reset")
for method in ["lockRecordingControlsNow", "resumeFromDeepSleep", "startColorObservations"]:
    start = camera.index("func " + method)
    end = camera.find("\n    func ", start + 5)
    # Also include private helpers delimited with private func.
    private_end = camera.find("\n    private func ", start + 5)
    end = min(x for x in (end, private_end, len(camera)) if x >= 0)
    check("whiteBalanceSanitizer.sanitize" in camera[start:end], f"{method} reuses sanitizer")
trigger = camera[camera.index("func beginRecordingControlLock"):camera.index("func lockRecordingControls(token:")]
check("setRecording(true)" in trigger and ".sync" not in trigger and "lockForConfiguration" not in trigger, "trigger has no queue/device barrier")
check("OSAllocatedUnfairLock" in ae and "committedExposure = target" in ae, "atomic last committed target")
check("claimHardwareTarget" in camera and "lastCommittedExposure" in camera, "hardware commit and recording target connected")
check(coordinator.index("beginRecordingControlLock()") < coordinator.index("self.camera.lockRecordingControls(token:"), "epoch invalidated before async hardware lock")
check(coordinator.index("self.camera.lockRecordingControls(token:") < coordinator.index("M3VideoRenderHandoff(profile:"), "lock before encoding preparation")
check(coordinator.count("endRecordingControls(token: run.controlToken)") == 2, "success and failed start both release controls")
check("publishAutomaticColor(action: publish)" in camera and "automaticPublication(action)" in color, "automatic LUT publication linearized with AE recording epoch")
check("request.serial" in color and "request.revision" in color, "stale mode/manual/automatic results rejected")
check("bridge.cancelWrite()" in ring and "publication({ self.bridge.publishSlot(slot) })" in ring, "late automatic bake can cancel before publication")
check("recipe.ambientCctKelvin = Float(request.equivalentCCT)" in producer, "equivalent CCT reaches existing bridge")
check("controller.isCurrent(request)" in producer and "result.contended" in producer, "coalescing and contention retry")
check("controller.onBakeRequest" in model and "camera.colorController.setControls(controls)" in model, "live automatic and manual routes connected")
uses = []
for path in (ROOT / "core/color").glob("*.cpp"):
    uses.extend((path.name, m.start()) for m in re.finditer(r"params\.ambient_cct_kelvin", path.read_text(encoding="utf-8")))
check(sorted(x[0] for x in uses) == ["color_science.cpp", "lut_baker.cpp"], "only frozen scalar and SIMD warm-damp entry points consume ambient CCT")
check("0.55f * t_cct" in read("core/color/color_science.cpp") and "0.55f * t_cct" in read("core/color/lut_baker.cpp"), "inverse uses frozen M1 amplitude")
print(f"M4 Step2 static integration PASS {checks} checks (not Swift/device evidence)")
