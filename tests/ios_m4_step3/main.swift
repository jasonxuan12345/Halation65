import Foundation

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !value() { fatalError(message) }
}
let neutral = LensBreathingProfile()
check(neutral.scale(at: 0) == 1 && neutral.scale(at: 1) == 1, "unmeasured lens has neutral profile")
let table = LensBreathingProfile(points: [.init(position: 0, scale: 1.08), .init(position: 0.5, scale: 1.04)], source: "test_fixture")
check(abs(table.scale(at: 0.25) - 1.06) < 1e-6, "piecewise physical lens lookup")
check(table.scale(at: 1) == 1, "far reference normalized to one")
let malformed = LensBreathingProfile(points: [.init(position: .nan, scale: 9), .init(position: 0, scale: 4),
    .init(position: 0.5, scale: 0), .init(position: 1, scale: 9), .init(position: 0.5, scale: .infinity)])
check(malformed.scale(at: 0) == 1.1 && malformed.scale(at: 0.5) == 0.92 && malformed.scale(at: 1) == 1,
      "table clamps and forced far reference")
check(malformed.scale(at: .nan) == 1, "nonfinite lens metadata")
var filter = LensBreathingFilter()
_ = filter.update(position: 0, autofocusSupported: true, profile: table, uptime: 0)
let first = filter.update(position: 0, autofocusSupported: true, profile: table, uptime: 0.25)
check(abs(first - (1 + 0.08 * Float(1 - exp(-0.25 / 0.09)))) < 1e-6, "tau 0.09s low pass")
for i in 1...1000 {
    let value = filter.update(position: Float(i % 100) / 100, autofocusSupported: true, profile: table, uptime: Double(i) / 10)
    check(value >= 0.92 && value <= 1.10 && value.isFinite, "bounded breathing scale")
}
check(filter.update(position: 0, autofocusSupported: false, profile: table, uptime: 110) == 1, "fixed lens short circuits all compensation")
filter.reset(); check(filter.value == 1, "physical lens switch resets filter")
var ring = M4TelemetryRing(capacity: 3)
for i in 0..<100 { ring.append(M4TelemetryRow(values: ["pts": String(i)])) }
check(ring.count == 3 && ring.dropped == 97, "bounded telemetry under failed storage")
check(ring.pending.map { $0.values["pts"]! } == ["97", "98", "99"], "ring preserves latest ordered tail")
check(ring.pending.last?.values["ringDroppedRows"] == "97", "loss count includes final overwrite")
ring.removeFlushed(); check(ring.count == 0 && ring.dropped == 97, "flush clears rows but preserves loss count")
check(M4TelemetryRow.escape("warm,\"lamp\"\nnext") == "\"warm,\"\"lamp\"\"\nnext\"", "CSV quoting")

let directory = FileManager.default.temporaryDirectory.appendingPathComponent("m4-telemetry-\(UUID().uuidString)")
let recorder = M4TelemetryRecorder(directory: directory)
recorder.update(["scenario": "fixture,not_device", "ndStops": "4", "d_eff": "0.1"])
recorder.sampleHardware(["pts": "12", "iso": "100", "shutter": "0.01", "aperture": "2", "rawCCT": "3000"])
let flushed = DispatchSemaphore(value: 0)
recorder.flush { flushed.signal() }
check(flushed.wait(timeout: .now() + 5) == .success, "async disk flush")
let firstFile = try String(contentsOf: recorder.url, encoding: .utf8)
check(firstFile.contains("\"fixture,not_device\"") && firstFile.contains("sample,"), "production CSV writer emits quoted data")
recorder.event("thermalCritical", flush: true)
recorder.flush { flushed.signal() }
check(flushed.wait(timeout: .now() + 5) == .success, "forced event flush")
let secondFile = try String(contentsOf: recorder.url, encoding: .utf8)
check(secondFile.contains("thermalCritical") && secondFile.components(separatedBy: "event,scenario,").count == 2,
      "append preserves header and forced tail")
// Fixture uses a unique temporary directory. No real device telemetry is used.
print("M4 Step3 PASS \(checks) profile/filter/ring/CSV checks")
