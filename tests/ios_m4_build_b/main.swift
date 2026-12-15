import Foundation
import Dispatch

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1; if !value() { fatalError(message) }
}
for fps in [24, 30, 60] {
    for thermal in CameraThermalState.allCases {
        for tripod in [false, true] {
            let p = PreviewPowerPolicyResolver.resolve(fps: fps, thermal: thermal, tripod: tripod)
            check(fps % p.divisor == 0, "integer frame division")
            check(!tripod || p.dim == 0.3, "dark always dominates")
            check(p.recordingAllowed == (thermal != .critical), "critical gate")
            check(p.serious1Tap == (thermal >= .serious), "one tap")
            if p.divisor > 1 { check(p.minimumPresentDuration < Double(p.divisor) / Double(fps), "present minimum below exact cadence") }
        }
    }
}
let expected: [(Int, CameraThermalState, Bool, Int, Double)] = [
    (60, .fair, false, 2, 0.030), (60, .serious, false, 3, 0.046), (60, .serious, true, 4, 0.062),
    (30, .fair, false, 2, 0.062), (30, .serious, false, 2, 0.062), (24, .fair, false, 1, 0), (24, .serious, true, 2, 0.078)]
for (fps, state, dark, divisor, duration) in expected {
    let p = PreviewPowerPolicyResolver.resolve(fps: fps, thermal: state, tripod: dark)
    check(p.divisor == divisor && p.minimumPresentDuration == duration, "ADR exact table")
    let admitted = (0..<600).filter { $0 % p.divisor == 0 }
    check(admitted.count == 600 / divisor, "no cross-frequency or wall clock drift")
}
var governor = ThermalPowerGovernor()
governor.update(.serious, at: 0)
governor.update(.fair, at: 1)
governor.update(.fair, at: 15.999)
check(governor.state == .serious, "hysteresis not early")
governor.update(.fair, at: 16)
check(governor.state == .fair, "15 seconds sustained")
governor.update(.nominal, at: 17); governor.update(.fair, at: 20); governor.update(.nominal, at: 21)
governor.update(.nominal, at: 35)
check(governor.state == .fair, "bounce resets recovery")
governor.update(.critical, at: 35.01)
check(governor.state == .critical, "critical immediate")
governor.update(.nominal, at: 36, hysteresis: 3); governor.update(.nominal, at: 39, hysteresis: 3)
check(governor.state == .nominal, "debug acceleration")
var tripod = TripodCinemaDimController()
tripod.wake(at: 0)
for i in 0...119 { let t = Double(i) / 4; tripod.update(recording: true, at: t, sampleTime: t, magnitude: 0) }
check(!tripod.dimmed, "30 seconds required")
tripod.update(recording: true, at: 30, sampleTime: 30, magnitude: 0)
check(tripod.dimmed, "4Hz fused motion enters dark")
tripod.update(recording: true, at: 30.25, sampleTime: 30.25, magnitude: 0.2)
check(tripod.dimmed, "single motion sample cannot wake")
tripod.update(recording: true, at: 30.3, sampleTime: 30.25, magnitude: 0.2)
check(tripod.dimmed, "duplicate sample cannot count twice")
tripod.update(recording: true, at: 30.5, sampleTime: 30.5, magnitude: 0.2)
check(!tripod.dimmed, "two distinct samples wake")
tripod.update(recording: true, at: 90, sampleTime: nil, magnitude: nil)
check(!tripod.dimmed, "missing sensor never fabricates stationary")
tripod.update(recording: false, at: 91, sampleTime: nil, magnitude: nil)
check(!tripod.dimmed, "stopping resets dark")
var gate = ShutterButtonGate()
check(gate.ended(at: 1, dimmed: true) == .wake, "first physical ended wakes only")
check(gate.ended(at: 1.249, dimmed: false) == .ignored, "250ms wake shield")
check(gate.ended(at: 1.299, dimmed: false) == .ignored, "300ms debounce")
check(gate.ended(at: 1.301, dimmed: false) == .trigger, "second ended triggers")
check(gate.ended(at: 2, dimmed: true, directStop: true) == .trigger, "optional direct stop")
var ramp = PreviewPowerRamp()
let dark = PreviewPowerPolicyResolver.resolve(fps: 60, thermal: .serious, tripod: true)
ramp.update(dark, at: 0)
check(abs(ramp.values(at: 1.5).y - 0.3) < 1e-6, "1.5 second dark ramp")
let wake = PreviewPowerPolicyResolver.resolve(fps: 60, thermal: .serious, tripod: false)
ramp.update(wake, at: 2)
check(abs(ramp.values(at: 2.25).y - 0.75) < 1e-6, "wake stops at thermal cap in 250ms")
check(wake.divisor == 3 && wake.hudOpacity == 0.75 && wake.edrCap == 1, "cross arbitration survives wake")
check(!RecordingPreviewGate.shouldDropCameraFrame(recording: true, admitted: false),
      "recording master is not dropped when the preview gate is full")
check(RecordingPreviewGate.shouldDropCameraFrame(recording: false, admitted: false),
      "preview-only still fails closed at zero timeout")
check(RecordingPreviewGate.shouldSkipPreview(recording: true, previewDue: true, occupiedSlots: 2,
      pendingPresentations: 0, previousDivisor: 1, currentDivisor: 1),
      "start-of-record in-flight pressure skips preview, not the master")
check(!RecordingPreviewGate.shouldSkipPreview(recording: true, previewDue: true, occupiedSlots: 0,
      pendingPresentations: 1, previousDivisor: 1, currentDivisor: 1),
      "single pending presentation is normal VSync backpressure at 60fps")
check(RecordingPreviewGate.shouldSkipPreview(recording: true, previewDue: true, occupiedSlots: 0,
      pendingPresentations: 2, previousDivisor: 1, currentDivisor: 1),
      "drawable backpressure skips preview during recording")
check(RecordingPreviewGate.shouldSkipPreview(recording: true, previewDue: true, occupiedSlots: 0,
      pendingPresentations: 0, previousDivisor: 3, currentDivisor: 1),
      "divisor 3->1 skips preview for that recording frame")
check(!RecordingPreviewGate.shouldSkipPreview(recording: true, previewDue: true, occupiedSlots: 0,
      pendingPresentations: 0, previousDivisor: 1, currentDivisor: 1),
      "steady recording with a free pipeline may still preview")
check(!RecordingPreviewGate.shouldSkipPreview(recording: false, previewDue: true, occupiedSlots: 2,
      pendingPresentations: 2, previousDivisor: 3, currentDivisor: 1),
      "non-recording frames do not take the recording skip path")
let gateRenderer = MetalRenderer()
for _ in 0..<3 { check(gateRenderer.tryBeginFrame(), "three preview permits") }
check(!gateRenderer.tryBeginFrame(), "preview fourth drops immediately")
let workerStarted = DispatchSemaphore(value: 0)
let slotReturned = DispatchSemaphore(value: 0)
DispatchQueue.global(qos: .userInteractive).async {
    workerStarted.signal()
    Thread.sleep(forTimeInterval: 0.002)
    gateRenderer.endFrame()
    slotReturned.signal()
}
_ = workerStarted.wait(timeout: .now() + .seconds(1))
check(gateRenderer.waitForRecordingSlot(), "recording waits for a GPU slot instead of dropping")
_ = slotReturned.wait(timeout: .now() + .seconds(1))
for _ in 0..<3 { gateRenderer.endFrame() }
print("M4 Build B PASS \(checks) logic/state-machine checks")

// These use production math and the SAME epoch admission and unfair lock as iOS.
for mode in AEInputMode.allCases {
    var previous = Double.infinity
    for i in -200...200 {
        let scale = exp2(Double(i) / 25)
        let error = AEMeter.error(AELinearPercentiles(p50: 0.005 * scale, p95: 0.03 * scale, p99: 3 * scale), target: mode.highlightTarget)
        check(error <= previous + 1e-10, "linear night AE monotonicity")
        previous = error
    }
}
let warm = CameraIlluminanceSample(aperture: 2, shutterSeconds: 1/50, iso: 800, cctKelvin: 2700)
check(abs(IlluminanceCCTGate.sceneEV100(warm, ndStops: 4)! - IlluminanceCCTGate.sceneEV100(warm, ndStops: 0)! - 4) < 1e-8, "ND EV100")
var sanitizer = CameraWhiteBalanceSanitizer()
let gains = CameraWhiteBalanceSanitizer.Gains(red: 2, green: 1.1, blue: 1.8)
check(sanitizer.sanitize(.init(red: .nan, green: .infinity, blue: 0), maximum: 4, calibration5500K: { gains }) == gains, "physical WB fallback")
#if canImport(os)
import os
let epoch = OSAllocatedUnfairLock(initialState: AEControlAdmission())
epoch.withLock { $0.active = true }
let original = epoch.withLock { $0.context! }
DispatchQueue.concurrentPerform(iterations: 10000) { _ in _ = epoch.withLock { $0.transition(recording: true) } }
check(epoch.withLock { $0.epoch } == original.epoch + 1, "concurrent duplicate triggers spend exactly one epoch")
check(epoch.withLock { $0.context == nil && $0.recordingToken != nil }, "record lock invalidates every old context")
_ = epoch.withLock { $0.transition(recording: false) }
check(epoch.withLock { $0.context!.epoch != original.epoch && $0.recordingToken == nil }, "stop never revives stale targets")
epoch.withLock { $0.recordingLocksExposure = false }
let autoPreview = epoch.withLock { $0.context! }
DispatchQueue.concurrentPerform(iterations: 10000) { _ in _ = epoch.withLock { $0.transition(recording: true) } }
check(epoch.withLock { $0.context?.recording == true && $0.epoch == autoPreview.epoch + 1 }, "auto recording stays admitted under concurrent duplicate triggers")
_ = epoch.withLock { $0.transition(recording: false) }
check(epoch.withLock { $0.context != nil && $0.recordingToken == nil }, "auto stop stays admitted")
#endif
print("M4 Step6 PASS \(checks) combined production logic checks")
