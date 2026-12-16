"""Source integration contracts; not Swift compilation or device evidence."""
from pathlib import Path
import math
import re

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
tier_policy = read("ios/Camera/DeviceTierPolicy.swift")
pass1_shader = read("ios/Renderer/Shaders/Pass1MainOptical.metal")
probe = read("ios/App/M0Harness/M0ProbeRenderer.swift")
def function_body(marker):
    start = camera.index(marker)
    match = re.search(r"\n    (?:private )?func ", camera[start + len(marker):])
    end = len(camera) if match is None else start + len(marker) + match.start()
    return camera[start:end]


switch_body = function_body("func switchCaptureModality")
photo_body, video_body = switch_body.split("} else if mode == .video {", 1)
check(".continuousAutoExposure" in photo_body and "mode == .photo" in photo_body, "photo modality enables native AE")
check(".continuousAutoExposure" not in video_body and "setActive(self.usesCustom3APipeline)" in video_body
      and "configureExposureAE()" in video_body,
      "video restore routes AE through usesCustom3APipeline and configureExposureAE")
expected_native_ae = (
    photo_body.count(".continuousAutoExposure")
    + function_body("private func configureExposureAE").count(".continuousAutoExposure")
    + function_body("func configureUIExposure").count(".continuousAutoExposure")
)
check(camera.count(".continuousAutoExposure") == expected_native_ae,
      "native AE only inside switchCaptureModality, configureExposureAE, and configureUIExposure")
for label, marker in (
    ("configure", "private func configure(_ selection:"),
    ("applyExposure", "private func applyExposure"),
    ("lockRecordingControlsNow", "private func lockRecordingControlsNow"),
    ("resumeFromDeepSleep", "func resumeFromDeepSleep"),
):
    check(".continuousAutoExposure" not in function_body(marker), f"{label} never enables native AE")
check("!usesCustom3APipeline" in function_body("private func configureExposureAE")
      and "usesNativeVideoAE" in camera
      and ".continuousAutoExposure" in function_body("private func configureExposureAE"),
      "configureExposureAE enables native AE strictly via usesCustom3APipeline/usesNativeVideoAE")
check("!self.usesCustom3APipeline" in function_body("func configureUIExposure"),
      "configureUIExposure gates native AE strictly on !usesCustom3APipeline")
native_policy = policy.split("static func usesNativeAutoExposure", 1)[1].split("}", 1)[0]
check("isStandardNaturalColor" in native_policy and "settings.autoShutter && settings.autoISO && !settings.locked" in native_policy,
      "native AE is enabled only for auto Standard Natural Color")
check("settings.locked || (!settings.autoShutter && !settings.autoISO)" in policy, "only manual/locked recording locks S9")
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
check("lutMeta.headroomBiasEV" in ae and "proStepEV" in ae, "submit uses Pro AE and lutMeta bias")
check("value.isFinite ? Float(min(1.0, max(-0.8, value))) : 0" in ae, "LUT headroom setter clamps finite values")
check("guard !comparing else { return 0 }" in policy and "max(-0.45" in policy, "comparison reset and policy clamp")
check("gainEV(0.50)" in policy and "gainEV(0.75)" in policy, "middle and shoulder LUT samples")
check("grade.baseStrength" in policy and "grade.lookStrength" in policy and "grade.halation" in policy, "recipe strengths are included")
check("CubeLUTImporter.parseCube" in policy and "parseCube" not in ae, "cube parsing stays outside frame control path")
apply = transport.split("private func applyGrade", 1)[1].split("private func enqueueExposure", 1)[0]
check("onBakedExposureMeta" in transport and "setLutMeta" in transport, "LUT exposure meta follows bake publication")
check("await worker.awaitUIPublication" in apply, "grade apply waits for LUT publication")
columns = read("ios/Camera/M4TelemetryRecorder.swift")
check(all(f'"{key}"' in columns for key in ("L_p50", "L_p95", "L_p99", "deltaEV", "stepEV", "userExposureBiasEV", "L_p98", "lutBiasEV")), "existing telemetry and new diagnostics are exported")
check("Tests/CameraControlTests" in read("ios/project-live.yml"), "live simulator includes camera control tests")
camera_tests = read("ios/Tests/CameraControlTests/CameraControlTests.swift")
for gate in (
    "testIdtMidGrayAndFourProbeHeadroomZeroBias",
    "testManualEVBiasDoesNotTriggerShadowLift",
    "test50HzIndoorShutterIronCageAnd24FpsDefault",
    "testWindowBacklightAndFastPreviewStep",
    "testProBacklitFaceDualAnchorAndRealTone",
    "testCinemaAWBMonotonicWarmRetention",
    "testProBayesianAWBGamutHullAndFaceAnchor",
):
    check(gate in camera_tests, f"v3.1 Pro gate test present: {gate}")
workflow = read(".github/workflows/ios-m5-live-build.yml")
check("tests/ios_s9_ae/verify_contracts.py" in workflow and "tests/ios_m4_step1/main.swift" in workflow,
      "live CI verifies S9 contracts and standalone AE")
check("tests/ios_s9_ae/main.swift" in workflow and "ios/Tests/CameraUILiveTests/S9AEFixtures.swift" in workflow,
      "live CI runs production LUT headroom simulation with shared technical fixture")
check("simctl bootstatus" in workflow and "Boot simulator and wait until ready" in workflow,
      "live CI boots simulator and blocks until SpringBoard is ready")
check("Warm first UI launch before flow tests" not in workflow,
      "live CI does not pre-launch UI; flow tests use retry instead of warm boot")
ui_flow = workflow.split("Test production bridge and UI flows", 1)[1].split("Surface test errors", 1)[0]
gate = workflow.split("Run v3.1 Pro camera gate tests", 1)[1].split("Test production bridge", 1)[0]
check("-retry-tests-on-failure" in ui_flow and "-test-iterations 2" in ui_flow,
      "live CI flow-test step retries with valid -test-iterations 2")
check("-retry-tests-on-failure" not in gate,
      "live CI gate tests do not mask failures with automatic retries")
check("!(recording && recordingLocksExposure)" in ae and "recording: recording, meteringPoint: meteringPoint" in ae,
      "recording context admits auto and carries immutable ROI/rate state")
check("setRecordingLocksExposure(LiveCapturePolicy.shouldLockExposureDuringRecording(settings))" in camera,
      "session publishes recording policy before trigger")
release = camera.split("func endRecordingControls", 1)[1].split("private func lockRecordingControlsNow", 1)[0]
check("if self.exposureAE.recordingLocksExposure, self.session.isRunning" in release,
      "auto recording release does not reapply stale exposure")
record_lock = camera.split("private func lockRecordingControlsNow", 1)[1].split("private func restoreRecordingControls", 1)[0]
check("if usesCustom3APipeline, LiveCapturePolicy.shouldLockExposureDuringRecording(settings) {\n            d.setExposureModeCustom" in record_lock,
      "automatic and standard-native recording never locks a stale exposure target")
configure = transport.split("private func configure()", 1)[1].split("private func publishCapabilities", 1)[0]
check(configure.index("setMainsFrequency") < configure.index("camera.start(selection:") < configure.index("configureUIExposure(exposure)"),
      "mains preference precedes initial camera and UI AE configuration")
check("motionAdjustedSeconds" not in ae and "filteredShutter" not in ae, "no continuous off-rung motion scaling")
check("min(limits.maxSeconds, 1.0 / Double(max(1, fps)))" in ae, "shutter obeys frame cap")
rung_body = ae.split("let denominators: [Double]", 1)[1].split("var seconds", 1)[0]
rung_tables = [list(map(int, re.findall(r"\d+", table))) for table in re.findall(r"\[([\d, ]+)\]", rung_body)]
check(rung_tables == [[50, 100, 200, 300, 400, 500, 600, 800, 1000, 1200, 1600, 2000],
                     [60, 120, 240, 360, 480, 720, 960, 1440, 1920]], "explicit strict mains tables")
for mains, table in zip((50, 60), rung_tables):
    for fps in (24, 25, 30, 60):
        seconds = [1 / denominator for denominator in table if 1 / denominator <= 1 / fps]
        check(seconds and all(math.isclose((1 / value) / mains, round((1 / value) / mains)) for value in seconds),
              f"{mains}Hz/{fps}fps legal integer rungs")
check("current.iso >= maxISO * 0.98 && error > 0.25" in ae
      and "required > capacity * exp2(0.25)" in ae and "required < capacity * exp2(-0.15)" in ae
      and "current.seconds * current.iso <= capacity * 1.001" in ae,
      "Option A uses maxISO entry and independent recovery headroom")
check("product / limits.maxISO" in ae and "ultraDark: ultraDark" in ae, "fallback spends maxISO before extending shutter")
check("2.4" in ae and "0.6" in ae and "0.65" in ae and "rateCap * clampedDt" in ae
      and "recording: context.recording" in ae, "recording AE damping is cadence-aware")
check("if self.feedbackEpoch != context.epoch" in ae
      and "self.current = self.lastCommittedExposure ?? self.current" in ae,
      "focus/recording epochs rebase speculative targets to the hardware claim")
check("self == .hlg ? 0.160" in ae and "self == .hlg ? 0.76" in ae and "self == .hlg ? 1.00" in ae,
      "HLG indoor key and highlight ceilings raised")
shader = read("ios/Renderer/Shaders/Pass0PyramidAndHist.metal")
check("pow(max(1e-6, min(1, p)), 2.2) * 1.283" in ae
      and "powr(max(y, 1e-6f), 2.2f) * 1.283f" in shader, "BT1886 telemetry matches Pass0 curve, scale and floor")
focus = camera.split("func focusUI", 1)[1].split("func resetUIFocus", 1)[0]
check("if !LiveCapturePolicy.shouldLockExposureDuringRecording(settings)" in focus
      and "setMeteringPoint(AEMeteringPoint(x: point.x, y: point.y))" in focus,
      "tap ROI only affects auto exposure")
check("self.exposureAE.setMeteringPoint(nil)" in camera.split("func resetUIFocus", 1)[1]
      and "if d.focusMode == .continuousAutoFocus" in camera
      and "selectedLens != acceptedLens { try await camera.resetUIFocus() }" in transport,
      "focus reset, continuous AF and lens switches return to global metering")
check("0.6 * logLuma($0) + 0.4 * globalKeyLog" in ae
      and "logLuma(l.p95)" in meter_body and "logLuma(l.p98)" in meter_body,
      "60 percent ROI mean key retains global highlight guardrail")
pipeline = read("ios/Renderer/PyramidPipeline.swift")
resources = read("ios/Renderer/MicroPyramidResources.swift")
flow = read("ios/Renderer/MetalRenderer.swift")
renderer = read("ios/App/M0Harness/M0ProbeRenderer.swift")
check("SIMD4<Float>" in pipeline and "constant float4& roi [[buffer(0)]]" in shader
      and "MemoryLayout<SIMD4<Float>>.stride" in pipeline, "ROI uniform ABI is one 16-byte float4")
check("let spotHistRingBuffers: [MTLBuffer]" in resources
      and "clear.fill(buffer: resources.spotHistRingBuffers[slot]" in pipeline
      and "if histogram, let meteringPoint" in pipeline, "ROI buffers have independent clearing and optional dispatch")
check("spotBuffer: aeContext?.meteringPoint == nil ? nil" in renderer
      and "spotCounts: spotCounts" in flow and "spotCounts.flatMap { self.meter.mean($0) }" in ae,
      "same-frame ROI copied to owning CPU array before slot recycling")
check("uint weight = uint(round(1024.0f" in shader and "64u" in shader
      and "if (any(uv < 0.0f) || any(uv > 1.0f)) return" in shader,
      "Gaussian ROI has bounded integer accumulation and normalized edge support")
check("var s9ActiveTier: UInt32" in tier_policy
      and "case .s: 0" in tier_policy and "case .a, .b: 1" in tier_policy,
      "CaptureTier maps shader activeTier S=0 A/HLG=1 independent of idtMode")
check("s9ActiveTier" in probe and "lease.tier.idtMode" not in probe.split("makePass12Uniforms", 1)[1].split(")", 1)[0],
      "burst pass12 uses s9ActiveTier not idtMode")
check("allowPass1Desharp = true" in pass1_shader,
      "Pass1 desharp enabled for all baseplate modes in live preview")
check("decode_tier_a_hlg_to_aligned_linear_bt2020" in pass1_shader
      and "render_s9_vlog_lut_from_scene_linear_bt2020" in pass1_shader
      and "texVLogLut" in pass1_shader,
      "Pass1 S9 decodes to scene-linear once before optics and V-Log LUT")
check("sample_native_lumix_vlog_lut" in read("ios/Renderer/Shaders/S9PanasonicBackend.h"),
      "V-Log LUT sampling uses normalized texel centers")
check("vignetteStrength" in read("ios/Renderer/Shaders/S9BurstMergePass3.metal"),
      "burst pass3 applies user vignette in scene-linear")
check("setS9RealtimeVLogLutEnabled" in transport and "streamTarget" in read("ios/App/M5Live/LiveCapturePolicy.swift"),
      "live transport gates S9 LUT; photo stream target comes from capture policy")
policy_route = read("ios/App/M5Live/LiveCapturePolicy.swift")
check("captureRouteAttempts" in policy_route and "photoUsesS9Pipeline" in policy_route,
      "route policy derives S9 photo stream without stale negotiation")
check("requestedTier == .s" in policy_route and "(30, .uhd4k, .a)" in policy_route,
      "release route falls back to explicit HLG tier instead of nil Apple Log scan")
check("fpsOrder.append(30)" in policy_route and policy_route.index("fpsOrder.append(30)") < policy_route.index("fpsOrder.append(24)"),
      "video fps fallback prefers 30 before 24 at the same resolution")
probe_src = read("ios/Camera/CapabilityProbe.swift")
check("meetsProductionTierBaseline" in probe_src and "meetsProductionTierBaseline" in transport
      and "LiveProductionHardwareGate" in probe_src and "meetsMinimumMetalGPU" in transport,
      "production capability gate enforces A15+ Metal Apple8 and 10-bit HLG 4K30")
check("setPreviewDeliverySuspended" in read("ios/Camera/CameraSessionManager.swift")
      and "pauseCaptureStream" in transport and "setViewfinderActive" in transport,
      "gallery overlay pauses preview delivery without session stop or try restart")
check("nativePreviewFrameRate" in read("ios/Camera/CameraSessionManager.swift")
      and "nativePreviewFPS" in transport,
      "thermal preview policy keys off native stream fps not UI preference alone")
check("previewSuspended" in read("ios/Camera/StreamPowerState.swift"),
      "overlay pause has dedicated admission state distinct from deep sleep")
fair_policy = read("ios/Camera/PreviewPowerPolicyResolver.swift")
check("case .fair:" in fair_policy and "fps >= 30 ? 2" in fair_policy,
      "fair thermal halves preview cadence before serious rendering cuts")
lumix = read("ios/UI/Resources/LUTs/lumix-standard.cube")
check("#LUMIXPHOTOSTYLE VLOG" in lumix and "V-Log" in lumix,
      "lumix-standard cube is V-Log domain with Lumix style marker")
print(f"S9 AE integration contracts PASS {checks} checks (not Swift compilation/device evidence)")
