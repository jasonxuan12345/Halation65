import Foundation

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    checks += 1
    if !condition() { fatalError(label) }
}
func close(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 0.00001 }
var state = DisplayPowerState()
check(state.values(at: 10) == SIMD2(2, 1), "normal monitor")
state.update(limited: true, cinema: false, at: 10)
check(state.values(at: 10) == SIMD2(2, 1), "transition starts continuously")
check(close(state.values(at: 10.75).x, 1.5), "halfway headroom")
check(state.values(at: 11.5) == SIMD2(1, 1), "converges in 1.5 seconds")
state.update(limited: true, cinema: true, at: 12)
check(close(state.values(at: 12.75).y, 0.65), "cinema halfway")
check(close(state.values(at: 13.5).y, 0.3), "cinema converges")
state.update(limited: false, cinema: false, at: 14)
let interrupted = state.values(at: 14.6)
state.update(limited: true, cinema: true, at: 14.6)
check(state.values(at: 14.6) == interrupted, "interrupted ramp has no jump")
state.update(limited: true, cinema: true, at: 14.7)
check(state.values(at: 16.1) == SIMD2(1, 0.3), "repeated policies do not restart ramp")
for i in 0..<36_000 {
    let sequence = UInt32(i)
    check(state.skipsRecordingPreview(sequence: sequence, captureFPS: 60) == (i % 2 == 1), "strict parity for ten minutes")
    check(!state.skipsRecordingPreview(sequence: sequence, captureFPS: 30), "never halve 30fps recording")
    check(!state.skipsRecordingPreview(sequence: sequence, captureFPS: 24), "never halve 24fps recording")
}
// Jittered NTSC arrival times must not change which 18,000 previews survive.
var admitted = 0
for i in 0..<36_000 {
    let time = Double(i) * 1001 / 60_000 + (i % 3 == 0 ? 0.001 : -0.001)
    check(state.values(at: time + 20).x == 1, "settled state independent of arrival jitter")
    if !state.skipsRecordingPreview(sequence: UInt32(i), captureFPS: 60) { admitted += 1 }
}
check(admitted == 18_000, "NTSC parity preserves every even input frame")
check(state.skipsRecordingPreview(sequence: UInt32.max, captureFPS: 60), "wrap odd")
check(!state.skipsRecordingPreview(sequence: 0, captureFPS: 60), "wrap even")
state.update(limited: false, cinema: false, at: 1000)
check(!state.skipsRecordingPreview(sequence: 1, captureFPS: 60), "normal restores full cadence")
check(DisplayPowerState.minimumDuration == 0.032, "NTSC presentation tolerance")
print("M2 Step5: \(checks) display policy checks PASS")
