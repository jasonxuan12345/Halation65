"""Source integration contracts; not Swift compilation or device evidence."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
checks = 0


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def check(condition, message):
    global checks
    checks += 1
    assert condition, message


ae = read("ios/Camera/ExposureAEController.swift")
camera = read("ios/Camera/CameraSessionManager.swift")
policy = read("ios/App/M5Live/LiveCapturePolicy.swift")
transport = read("ios/App/M5Live/LiveCameraTransport.swift")
check(".continuousAutoExposure" not in camera, "camera never enables native AE")
native_policy = policy.split("static func usesNativeAutoExposure", 1)[1].split("}", 1)[0]
check("false" in native_policy and "autoShutter" not in native_policy, "native AE is disabled in every mode")
check("!usesNativeAutoExposure(settings)" in policy, "recording locks S9 target")
check("exposureAE.lastCommittedExposure" in camera, "recording uses committed exposure")
check("ae.smoothMode = true" in camera, "live cold start uses smooth convergence")
check("waitForInitialSync: true" in camera and "initialExposureDidApply" in camera, "cold start waits for custom exposure sync")
check("let evCeil98" in ae and "logLuma(l.p98)" in ae, "area highlights meter p98")
meter_body = ae.split("static func s9Error", 1)[1].split("static func step", 1)[0]
check("logLuma(l.p99)" not in meter_body, "p99 point lights do not drive S9")
check("log2(max(value, 1e-12))" in meter_body and "max(target, 1e-12)" in ae
      and "Double.leastNormalMagnitude" not in ae, "bounded dark-frame and legacy-target log floors")
importer = read("ios/UI/Domain/CubeLUTImporter.swift")
check("var isTechnicalLogBase: Bool" in importer and "return (cube.size, cube.title, cube.isTechnicalLogBase)" in importer
      and "baseCube?.isTechnicalLogBase == true ? nil : baseCube" in policy
      and "if let displayBaseCube" in policy, "reuse technical classification and skip Log-domain base probes")
check("self.bias + self.lutHeadroomBiasEV" in ae, "submit combines biases")
check("value.isFinite ? min(0.25, max(-0.6, value)) : 0" in ae, "LUT setter clamps finite values")
check("guard !comparing else { return 0 }" in policy and "max(-0.45" in policy, "comparison reset and policy clamp")
check("gainEV(0.50)" in policy and "gainEV(0.75)" in policy, "middle and shoulder LUT samples")
check("grade.baseStrength" in policy and "grade.lookStrength" in policy and "grade.halation" in policy, "recipe strengths are included")
check("CubeLUTImporter.parseCube" in policy and "parseCube" not in ae, "cube parsing stays outside frame control path")
apply = transport.split("private func applyGrade", 1)[1].split("private func enqueueExposure", 1)[0]
check(apply.index("await worker.awaitUIPublication") < apply.index("setLutHeadroomBiasEV"), "LUT bias follows successful publication")
check("base: baseEnabled ? base : nil" in apply and "look: lookEnabled ? look : nil" in apply, "disabled LUT slots do not reserve headroom")
columns = read("ios/Camera/M4TelemetryRecorder.swift")
check(all(f'"{key}"' in columns for key in ("L_p50", "L_p95", "L_p99", "deltaEV", "stepEV", "userExposureBiasEV", "L_p98", "lutBiasEV")), "existing telemetry and new diagnostics are exported")
check("Tests/CameraControlTests" in read("ios/project-live.yml"), "live simulator includes camera control tests")
workflow = read(".github/workflows/ios-m5-live-build.yml")
check("tests/ios_s9_ae/verify_contracts.py" in workflow and "tests/ios_m4_step1/main.swift" in workflow,
      "live CI verifies S9 contracts and standalone AE")
check("tests/ios_s9_ae/main.swift" in workflow and "ios/Tests/CameraUILiveTests/S9AEFixtures.swift" in workflow,
      "live CI runs production LUT headroom simulation with shared technical fixture")
print(f"S9 AE integration contracts PASS {checks} checks (not Swift compilation/device evidence)")
