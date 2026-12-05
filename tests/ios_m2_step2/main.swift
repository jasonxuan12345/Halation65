import Foundation

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    guard condition() else { fatalError(message) }
}
func desired(_ idle: Double, _ stationary: Double?, fps: Int = 60,
             state: StreamPowerState = .activeIdle, faceDown: Bool = false) -> StreamPowerState {
    StreamPowerPolicy.desiredState(current: state, fps: fps, idleSeconds: idle,
        stationarySeconds: stationary, faceDown: faceDown)
}
check(desired(7.99, 20) == .activeIdle, "light sleep before 8s")
check(desired(8, 7.99) == .activeIdle, "movement must reset stationarity")
check(desired(8, nil) == .activeIdle, "no gyro evidence must not imply stationary")
check(desired(8, 8) == .lightSleep30Hz, "8s stationary 60fps must enter light sleep")
check(desired(8, 8, fps: 30) == .activeIdle, "30fps must not be halved")
check(desired(44.99, 20) == .lightSleep30Hz, "deep sleep before 45s")
check(desired(45, nil) == .deepSleepStopped, "45s idle must park capture")
check(desired(0, nil, faceDown: true) == .deepSleepStopped, "face-down must park idle capture")
check(desired(100, 100, state: .recordingDualOut, faceDown: true) == .recordingDualOut, "recording must never auto-sleep")
check(desired(0, 0, state: .deepSleepStopped) == .deepSleepStopped, "deep sleep needs explicit wake")
check(desired(0, 0, state: .lightSleep30Hz) == .activeIdle, "touch/motion wakes light sleep")
check(StreamPowerPolicy.desiredState(current: .activeIdle, fps: 60, idleSeconds: 100,
    stationarySeconds: 100, faceDown: false, touchActive: true) == .activeIdle,
    "drag/long press must prevent idle sleep even without pointer movement")

var admission = CaptureFrameAdmission()
admission.fps = 60; admission.state = .lightSleep30Hz
let admitted = (0..<60).map { _ in admission.admit() }
check(admitted.filter { $0 }.count == 30, "60 capture frames must yield 30 preview frames")
check(zip(admitted, admitted.dropFirst()).allSatisfy { $0.0 != $0.1 }, "light sleep must alternate, not burst")
check(admission.audit.lightDropped == 30, "intentional light drops need separate accounting")
admission.state = .recordingDualOut
check((0..<60).allSatisfy { _ in admission.admit() }, "recording must retain every frame")
admission.state = .deepSleepStopped
check(!admission.admit(), "stopped state must reject late callback")
admission.state = .lightSleep30Hz; admission.fps = 30
check((0..<30).allSatisfy { _ in admission.admit() }, "non-60fps safety fallback")

check(CameraControlLimits.clamp(-2, lower: 1, upper: 4) == 1, "WB low bound")
check(CameraControlLimits.clamp(8, lower: 1, upper: 4) == 4, "WB high bound")
check(CameraControlLimits.clamp(.nan, lower: 1, upper: 4) == 1, "WB NaN")
check(CameraControlLimits.clamp(.infinity, lower: 1, upper: 4) == 1, "WB infinity")
check(CameraControlLimits.clamp(3, lower: 1, upper: .nan) == 1, "invalid device maximum")

var gate = WakePresentationGate()
check(!gate.snapshot.ready && gate.token() == nil, "unarmed gate")
_ = gate.begin()
let a = gate.token(), b = gate.token()
gate.completed(a, success: true); gate.presented(b, visible: true)
check(gate.snapshot.validPresentedFrames == 0, "different frames cannot combine")
gate.presented(a, visible: true)
check(gate.snapshot.validPresentedFrames == 1 && !gate.snapshot.ready, "first valid frame must stay masked")
gate.completed(a, success: true); gate.presented(a, visible: true)
check(gate.snapshot.validPresentedFrames == 1, "duplicate callbacks must not count twice")
gate.completed(b, success: true)
check(gate.snapshot.ready, "second valid frame with reversed callbacks must open gate")
_ = gate.begin()
let failed = gate.token()
gate.presented(failed, visible: true); gate.completed(failed, success: false)
check(!gate.snapshot.ready && gate.snapshot.validPresentedFrames == 0, "GPU failure cannot unveil")
let dropped = gate.token()
gate.completed(dropped, success: true); gate.presented(dropped, visible: false)
check(gate.snapshot.validPresentedFrames == 0, "dropped drawable cannot unveil")
let stale = gate.token()
gate.cancel(); _ = gate.begin()
gate.completed(stale, success: true); gate.presented(stale, visible: true)
check(gate.snapshot.validPresentedFrames == 0, "stale wake epoch cannot unveil")
for _ in 0..<2 {
    let token = gate.token()
    gate.completed(token, success: true); gate.presented(token, visible: true)
}
check(gate.snapshot.ready, "two fresh valid frames required after cancellation")

let renderer = MetalRenderer()
for _ in 0..<3 { check(renderer.tryBeginFrame(), "three frame permits") }
check(!renderer.tryBeginFrame(), "fourth frame must drop without blocking")
renderer.endFrame()
check(renderer.tryBeginFrame(), "completed frame permit reusable")
for _ in 0..<3 { renderer.endFrame() }
print("M2 Step 2: \(checks) power/admission/control/wake-gate checks PASS")
