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

let warmupStartChecks = checks
func observation(_ t: Double, iso: Double? = 100, adjusting: Bool = false, wb: Bool = false,
                 running: Bool = true, configuration: Int = 1, frames: Int? = nil,
                 previews: Int? = nil) -> CaptureWarmupObservation {
    CaptureWarmupObservation(uptime: t, configuration: configuration, running: running,
        captureFrames: frames ?? Int(t * 60), previewFrames: previews ?? Int(t * 30),
        lastVideoPTS: t, iso: iso, exposureSeconds: 1.0 / 60,
        adjustingExposure: adjusting, adjustingWhiteBalance: wb)
}
var startup = CaptureWarmupGate()
for tick in 0..<5 { check(!startup.observe(observation(Double(tick) / 10)), "startup cannot arm recording immediately") }
check(startup.observe(observation(0.5)), "fresh steady preview prepares recording")
check(!startup.observe(observation(0.6, adjusting: true)), "AE adjustment revokes readiness")
for tick in 7...9 { check(!startup.observe(observation(Double(tick) / 10)), "exposure quiet interval must elapse") }
check(startup.observe(observation(1.0)), "AE settled again")
check(!startup.observe(observation(1.1, wb: true)), "AWB adjustment revokes readiness")
check(!startup.observe(observation(1.2)), "AWB quiet interval restarts")
check(startup.observe(observation(1.5)), "AWB settled again")
check(!startup.observe(observation(1.6, iso: 400)), "large EV jump resets anchor even if adjusting flag is false")
check(startup.observe(observation(1.9, iso: 400)), "new exposure can settle")
check(!startup.observe(observation(2.0, configuration: 2)), "format change restarts preparation")
check(!startup.observe(observation(2.1, configuration: 2)), "old preview frames cannot certify new format")
check(startup.observe(observation(2.6, configuration: 2)), "new format has enough fresh frames")
check(!startup.observe(observation(2.7, configuration: 2, frames: 156, previews: 78)), "stalled capture/preview cannot pass")
check(!startup.observe(observation(2.8, running: false, configuration: 2)), "stopped camera cannot pass")
check(!startup.observe(observation(2.9, iso: nil, configuration: 2)), "unknown exposure cannot pass")
check(!startup.observe(observation(3.0, iso: .nan, configuration: 2)), "invalid exposure cannot pass")
var noFrames = CaptureWarmupGate()
for tick in 0..<10 {
    check(!noFrames.observe(observation(Double(tick), frames: 0, previews: 0)), "wall-clock delay alone is insufficient")
}
var darkScene = CaptureWarmupGate()
_ = darkScene.observe(observation(0, iso: 0.0001))
_ = darkScene.observe(observation(0.1, iso: 0.0001))
check(darkScene.observe(observation(0.6, iso: 0.0001)), "dark steady scene is not filtered by image brightness")
print("M3 Step5 preview readiness PASS \(checks - warmupStartChecks) checks; total \(checks)")
