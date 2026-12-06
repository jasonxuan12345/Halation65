import Foundation

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ name: String) {
    checks += 1
    if !value() { fatalError(name) }
}

var audit = MediaTimingAudit()
let origin = 100_000.0
for frame in 0..<72_000 {
    // Deliberate raw frame drops retain the original timeline, not frame-count
    // renumbering. The final duration is still exactly 1200 seconds.
    if frame % 1800 < 15 && frame >= 1800 { continue }
    audit.video(pts: origin + Double(frame) / 60, duration: 1 / 60)
}
for packet in 0..<120_000 {
    audit.audio(pts: origin + Double(packet) / 100, frames: 480, rate: 48000)
}
check(abs(audit.videoSpanSeconds - 1200) < 1e-8, "VFR preserves media clock")
check(audit.videoFrames < 72_000 && audit.maxVideoGapSeconds > 0.25, "VFR drops observed")
check(audit.audioFrames == 57_600_000 && audit.audioDiscontinuities == 0, "20min continuous sample count")
check(abs(audit.audioSampleClockErrorSeconds ?? 1) < 1e-8, "PCM clock consistency")
check(audit.videoNonMonotonic == 0 && audit.invalidTiming == 0, "valid monotonic timeline")
audit.video(pts: origin, duration: 1 / 60)
check(audit.videoNonMonotonic == 1, "reordered video detected")
audit.audio(pts: origin + 1200.002, frames: 480, rate: 48000)
check(audit.audioDiscontinuities == 1, "2ms missing PCM detected")
check(abs(audit.audioSampleClockErrorSeconds ?? 0) >= 0.0019, "sample drift retained")
audit.audio(pts: .nan, frames: 480, rate: 48000)
audit.video(pts: origin, duration: .infinity)
audit.audio(pts: origin, frames: 480, rate: 44100)
check(audit.invalidTiming == 3, "nonfinite/rate change rejected")
let data = try JSONEncoder().encode(audit)
let decoded = try JSONDecoder().decode(MediaTimingAudit.self, from: data)
check(decoded.audioFrames == audit.audioFrames && data.count < 2048, "bounded serialized telemetry after 192000 events")
print("M3 Step5 timing PASS \(checks) checks, 20min VFR and sample-clock counterexamples")
