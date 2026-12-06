import Foundation

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ name: String) {
    checks += 1
    if !value() { fatalError(name) }
}
func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-8) -> Bool { abs(a - b) < tolerance }

// Independent reference anchors from M1/OCIO, not a second implementation.
check(near(AEInputMode.appleLog.linearize(0.488272459), 0.18, 1e-8), "Apple Log 18% anchor")
check(near(AEInputMode.appleLog.linearize(0), -0.05641088), "Apple Log negative toe")
let toe = 47.28711236 * pow(0.01 + 0.05641088, 2)
check(near(AEInputMode.appleLog.linearize(toe - 1e-9), 0.01, 1e-7), "toe lower branch")
check(near(AEInputMode.appleLog.linearize(toe + 1e-9), 0.01, 1e-7), "toe upper branch")
check(near(AEInputMode.hlg.linearize(0.5), 1 / 12), "HLG split")
check(near(AEInputMode.hlg.linearize(1), 1, 1e-7), "HLG white")
check(near(AEInputMode.bt1886.linearize(0.5), 0.1894645708, 1e-9), "BT1886 2.4")
for mode in AEInputMode.allCases {
    let meter = AEMeter(mode: mode)
    check(meter.binToLinearLUT.count == 256, "256-entry table")
    for i in 1..<256 { check(meter.binToLinearLUT[i] > meter.binToLinearLUT[i - 1], "monotonic table") }
    check(meter.percentiles([]) == nil, "wrong buffer size rejected")
    check(meter.percentiles([UInt32](repeating: 0, count: 256)) == nil, "empty histogram rejected")
    var bins = [UInt32](repeating: 0, count: 256)
    bins[20] = 50; bins[140] = 45; bins[240] = 5
    let p = meter.percentiles(bins)!
    check(p.p50 == meter.binToLinearLUT[20] && p.p95 == meter.binToLinearLUT[140] &&
          p.p99 == meter.binToLinearLUT[240], "nearest-rank p50/p95/p99")
    bins = [UInt32](repeating: UInt32.max, count: 256)
    check(meter.percentiles(bins)?.p50 == meter.binToLinearLUT[127], "UInt64 accumulation avoids overflow")
}
// Positive scene scaling should move the EV error downward without jumps,
// including pinpoint mixtures and values around the epsilon floor.
for ratio in [1.0, 2.0, exp2(1.5), 4.0, 8.0, 64.0] {
    for median in [0.00001, 0.001, 0.01, 0.045, 0.18] {
        var previous = Double.infinity
        for i in -400...400 {
            let scale = exp2(Double(i) / 40)
            let l = AELinearPercentiles(p50: median * scale, p95: 0.25 * scale, p99: 0.25 * ratio * scale)
            let error = AEMeter.error(l, target: 0.18 * exp2(3.5))
            check(error.isFinite && error <= previous + 1e-10, "night-scene EV error monotonic")
            previous = error
        }
    }
}
for scene in [AELinearPercentiles(p50: 0.0045, p95: 0.08, p99: 4),
              AELinearPercentiles(p50: 0.18, p95: 0.5, p99: 1),
              AELinearPercentiles(p50: 0.01, p95: 0.1, p99: 0.3)] {
    var scale = 1.0, flips = 0, sign = 0.0
    for _ in 0..<200 {
        let l = AELinearPercentiles(p50: scene.p50 * scale, p95: scene.p95 * scale, p99: scene.p99 * scale)
        let step = AEMeter.step(AEMeter.error(l, target: 0.18 * exp2(3.5)))
        if step != 0 && sign * step < 0 { flips += 1 }
        if step != 0 { sign = step }
        scale *= exp2(step)
    }
    let settled = AELinearPercentiles(p50: scene.p50 * scale, p95: scene.p95 * scale, p99: scene.p99 * scale)
    check(abs(AEMeter.error(settled, target: 0.18 * exp2(3.5))) < 0.08 && flips == 0, "closed-loop convergence, no limit cycle")
}
check(AEMeter.step(0.07999) == 0 && AEMeter.step(-0.07999) == 0, "EV deadband")
check(AEMeter.step(0.08) == 0.08 && AEMeter.step(8) == 0.25 && AEMeter.step(-8) == -0.25, "EV step clamp")
check(AEMeter.step(.nan) == 0 && AEMeter.step(.infinity) == 0, "nonfinite step rejected")
for (fps, hz50, hz60) in [(24, 50.0, 48.0), (30, 50.0, 60.0), (60, 100.0, 120.0)] {
    check(near(AEShutterPolicy.defaultSeconds(fps: fps, mains: .hz50), 1 / hz50), "50Hz table")
    check(near(AEShutterPolicy.defaultSeconds(fps: fps, mains: .hz60), 1 / hz60), "60Hz table")
}
check(near(AEShutterPolicy.defaultSeconds(fps: 30, mains: .hz50, professional50Hz: true), 0.01), "50Hz professional shutter")
check(near(AEShutterPolicy.motionAdjustedSeconds(0.02, rotationMagnitude: 0.6), 0.02), "pan threshold")
check(near(AEShutterPolicy.motionAdjustedSeconds(0.02, rotationMagnitude: 0.9), 0.02 / 1.5), "continuous pan shutter")
check(near(AEShutterPolicy.motionAdjustedSeconds(0.02, rotationMagnitude: 2), 0.01), "bounded pan shutter")
let limits = AEHardwareLimits(minISO: 25, maxISO: 1600, minSeconds: 1 / 20000, maxSeconds: 1 / 30)
for mains in [AEMainsFrequency.hz50, .hz60] {
    let boundary = AEShutterPolicy.flickerLimit(mains)
    var previous = Double.infinity
    for i in 0...100 {
        let seconds = boundary * exp2(-Double(i) / 100)
        let target = AEShutterPolicy.target(current: AEExposure(seconds: seconds, iso: 25), step: -0.1,
            limits: limits, preferredSeconds: 1 / 50, mains: mains)
        check(near(target.iso, 25) && near(target.seconds, seconds * exp2(-0.1)), "continuous minISO shutter, no 1/200 rung")
        check(target.seconds < previous, "continuous bright-scene shortening")
        previous = target.seconds
    }
}
for ev in stride(from: -10.0, through: 10.0, by: 0.125) {
    let target = AEShutterPolicy.target(current: AEExposure(seconds: 1 / 60, iso: 100), step: ev,
        limits: limits, preferredSeconds: 1 / 50, mains: .hz50)
    check(target.iso >= 25 && target.iso <= 1600 && target.seconds >= limits.minSeconds && target.seconds <= 1 / 50,
          "hardware limits")
    let product = 100.0 / 60 * exp2(ev)
    if product >= 25 * limits.minSeconds && product <= 1600 / 50 {
        check(near(target.iso * target.seconds, product), "shutter/ISO reallocation preserves EV")
    }
}
var gate = AESyncGate()
let a = gate.begin(at: 10)
check(!gate.admits(pts: 10, now: 10.1), "wait for completion")
gate.complete(serial: a, syncPTS: 11)
check(!gate.admits(pts: 10.99, now: 10.2), "discard pre-sync histogram")
check(gate.admits(pts: 11, now: 10.21), "first synchronized frame admitted")
let b = gate.begin(at: 20)
check(!gate.admits(pts: 20, now: 20.299), "timeout not early")
check(gate.admits(pts: 20, now: 20.301), "missing callback releases after 300ms")
let c = gate.begin(at: 21)
gate.complete(serial: b, syncPTS: 0)
check(!gate.admits(pts: 21, now: 21.1), "late callback cannot release newer request")
gate.complete(serial: c, syncPTS: .infinity)
check(gate.admits(pts: 21, now: 21.1), "nonnumeric sync releases safely")
_ = gate.begin(at: 30); gate.complete(serial: gate.serial, syncPTS: 1000)
check(gate.admits(pts: 30, now: 30.301), "unreachable sync timestamp timeout")
check(!gate.admits(pts: .nan, now: 31), "invalid PTS rejected")
var nd = AENDRecommendationGate()
for i in 0..<15 { check(!nd.update(shortAtMinISO: true, now: Double(i) / 10), "ND suggestion waits 1.5s") }
check(nd.update(shortAtMinISO: true, now: 1.5), "nonblocking ND suggestion at 1.5s")
check(!nd.update(shortAtMinISO: false, now: 1.6), "ND suggestion clears")
_ = nd.update(shortAtMinISO: true, now: 2)
check(!nd.update(shortAtMinISO: true, now: 4), "metering gap resets sustained-bright proof")
print("M4 Step1 PASS \(checks) production Swift checks")
