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
check(near(AEInputMode.hlg.linearize(0.5), 3.7741181 / 12), "HLG split with BT.2408 kappa")
check(near(AEInputMode.hlg.linearize(1), 3.7741181, 1e-7), "HLG peak with BT.2408 kappa")
check(near(AEInputMode.hlg.linearize(0.75), 1, 1e-7), "HLG diffuse white")
check(near(AEInputMode.hlg.linearize(0.378), 0.18, 0.0003), "HLG middle gray")
check(near(AEInputMode.bt1886.linearize(0.5), pow(0.5, 2.2) * 1.283), "8-bit shared scene-linear scale")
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
    check(p.p25 == meter.binToLinearLUT[20] && p.p75 == meter.binToLinearLUT[140] &&
          p.p98 == meter.binToLinearLUT[240], "nearest-rank p25/p75/p98")
    bins = [UInt32](repeating: 0, count: 256)
    for (index, count) in [(10, 25), (20, 25), (30, 25), (40, 20), (50, 3), (60, 1), (70, 1)] {
        bins[index] = UInt32(count)
    }
    let six = meter.percentiles(bins)!
    check([six.p25, six.p50, six.p75, six.p95, six.p98, six.p99] ==
          [10, 20, 30, 40, 50, 60].map { meter.binToLinearLUT[$0] }, "six distinct percentile boundaries")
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

func scaled(_ l: AELinearPercentiles, _ scale: Double) -> AELinearPercentiles {
    AELinearPercentiles(p25: l.p25 * scale, p50: l.p50 * scale, p75: l.p75 * scale,
                        p95: l.p95 * scale, p98: l.p98 * scale, p99: l.p99 * scale)
}
let daylight = AELinearPercentiles(p25: 0.09, p50: 0.18, p75: 0.23, p95: 0.50, p98: 0.70, p99: 0.90)
let night = AELinearPercentiles(p25: 0.005, p50: 0.01, p75: 0.02, p95: 0.10, p98: 0.20, p99: 5)
let bright = AELinearPercentiles(p25: 0.08, p50: 0.20, p75: 0.30, p95: 1.2, p98: 1.6, p99: 2)
let backlit = AELinearPercentiles(p25: 0.005, p50: 0.01, p75: 0.03, p95: 20, p98: 60, p99: 100)
for mode in AEInputMode.allCases {
    for p50 in [0.0, -0.05641088] {
        let dark = AELinearPercentiles(p25: -0.05, p50: p50, p75: 0.001, p95: 0.01, p98: 0.02, p99: 0.05)
        let error = AEMeter.s9Error(dark, mode: mode)
        check(error.isFinite && error > 0 && error < 45, "black/negative Log toe has bounded positive EV")
    }
    let black = AELinearPercentiles(p50: 0, p95: 0, p99: 0)
    let blackError = AEMeter.s9Error(black, mode: mode)
    check(blackError.isFinite && blackError > 0 && blackError < 45, "all-black histogram has bounded positive EV")
    for target in [0.0, -1] {
        check(AEMeter.error(black, target: target).isFinite, "legacy nonpositive target remains finite")
    }
    let normalError = AEMeter.s9Error(daylight, mode: mode)
    check(normalError > -0.8 && normalError < 0.1, "daylight stays near middle gray")
    let withoutPoint = AELinearPercentiles(p25: night.p25, p50: night.p50, p75: night.p75,
                                         p95: night.p95, p98: night.p98, p99: night.p98)
    check(AEMeter.s9Error(night, mode: mode) > 0, "night is lifted despite point lights")
    check(near(AEMeter.s9Error(night, mode: mode), AEMeter.s9Error(withoutPoint, mode: mode)), "p99 point lights do not meter")
    check(AEMeter.s9Error(bright, mode: mode) < -0.4, "area highlights brake exposure")
    for scene in [daylight, night, bright, backlit] {
        let keyLog = 0.65 * log2(scene.p50) + 0.35 * log2(scene.p75)
        let error = AEMeter.s9Error(scene, mode: mode)
        check(error >= log2(mode.keyTarget) - keyLog - mode.maxPullDownEV, "backlight pull-down is bounded")
        check(error >= log2(mode.darkFloorP50 / scene.p50), "dark subject floor is protected")
        for bias in [-0.45, 0, 0.15] {
            var previous = Double.infinity
            for i in -800...800 {
                let ev = Double(i) / 40
                let value = AEMeter.s9Error(scaled(scene, exp2(ev)), mode: mode, biasEV: bias)
                check(value.isFinite && value < previous, "S9 strictly decreasing over +/-20EV")
                check(near(value, AEMeter.s9Error(scene, mode: mode, biasEV: bias) - ev, 1e-10), "S9 slope is -1 EV/EV")
                previous = value
            }
            for smooth in [false, true] {
                for initialEV in [-6.0, 0, 6] {
                    var scale = exp2(initialEV), sign = 0.0, flips = 0
                    for _ in 0..<400 {
                        let value = AEMeter.s9Error(scaled(scene, scale), mode: mode, biasEV: bias)
                        let step = smooth ? AEMeter.smoothStep(value, dt: 1 / 30) : AEMeter.step(value)
                        if sign * step < 0 { flips += 1 }
                        if step != 0 { sign = step }
                        scale *= exp2(step)
                    }
                    let residual = AEMeter.s9Error(scaled(scene, scale), mode: mode, biasEV: bias)
                    check(abs(residual) < (smooth ? 0.03 : 0.08) && flips == 0, "S9 closes without a limit cycle")
                }
            }
        }
    }
    check(AEMeter.s9Error(daylight, mode: mode, biasEV: -0.3) < normalError, "negative LUT bias lowers target")
    check(AEMeter.s9Error(daylight, mode: mode, biasEV: 0.15) > normalError, "positive user bias raises target")
}
for (fps, hz50, hz60) in [(24, 50.0, 60.0), (30, 50.0, 60.0), (60, 100.0, 120.0)] {
    check(near(AEShutterPolicy.defaultSeconds(fps: fps, mains: .hz50), 1 / hz50), "50Hz table")
    check(near(AEShutterPolicy.defaultSeconds(fps: fps, mains: .hz60), 1 / hz60), "60Hz table")
}
check(near(AEShutterPolicy.defaultSeconds(fps: 30, mains: .hz50, professional50Hz: true), 0.01), "50Hz professional shutter")
let limits = AEHardwareLimits(minISO: 25, maxISO: 1600, minSeconds: 1 / 20000, maxSeconds: 1 / 30)
for mains in [AEMainsFrequency.hz50, .hz60] { for fps in [24, 25, 30, 60] {
    let rungs = AEShutterPolicy.safeRungs(mains: mains, limits: limits, fps: fps)
    let preferred = AEShutterPolicy.defaultSeconds(fps: fps, mains: mains)
    for rung in rungs {
        let multiple = 1 / rung / (mains == .hz50 ? 50.0 : 60.0)
        check(near(multiple, multiple.rounded()), "integer mains denominator")
        check(rung <= min(limits.maxSeconds, 1 / Double(fps)) + 1e-12, "frame and hardware cap")
    }
    for ev in stride(from: -12.0, through: 12.0, by: 0.125) {
        let target = AEShutterPolicy.target(current: AEExposure(seconds: preferred, iso: 100), step: ev,
            limits: limits, preferredSeconds: preferred, mains: mains, fps: fps)
        check(rungs.contains { near($0, target.seconds) }, "normal AE never divides off the mains rungs")
        check(target.seconds <= preferred && target.iso >= 25 && target.iso <= 1600, "normal limits")
        let product = preferred * 100 * exp2(ev)
        if product >= rungs.last! * 25 && product <= preferred * 1600 {
            check(near(target.seconds * target.iso, product), "rung allocation preserves EV with ISO")
        }
    }
    var dark = AEUltraDarkGate()
    let lowISO = AEExposure(seconds: preferred, iso: 1000)
    check(!dark.update(current: lowISO, error: 4, defaultSeconds: preferred, maxISO: 1600), "dark cannot extend before maxISO")
    let atMax = AEExposure(seconds: preferred, iso: 1600)
    check(!dark.update(current: atMax, error: 0.25, defaultSeconds: preferred, maxISO: 1600), "strict entry EV threshold")
    check(dark.update(current: atMax, error: 0.3, defaultSeconds: preferred, maxISO: 1600), "ultra-dark entry at ISO ceiling")
    var exposure = atMax
    for _ in 0..<30 {
        exposure = AEShutterPolicy.target(current: exposure, step: 0.1, limits: limits,
            preferredSeconds: preferred, mains: mains, fps: fps, ultraDark: dark.active)
    }
    check(near(exposure.seconds, min(limits.maxSeconds, 1 / Double(fps))) && near(exposure.iso, 1600), "fallback reaches frame cap at maxISO")
    if exposure.seconds > preferred {
        check(dark.update(current: exposure, error: -4, defaultSeconds: preferred, maxISO: 1600), "bright recovery ramps long shutter before leaving fallback")
    }
    check(dark.update(current: atMax, error: -0.1, defaultSeconds: preferred, maxISO: 1600), "hysteresis retains fallback near boundary")
    check(!dark.update(current: atMax, error: -0.2, defaultSeconds: preferred, maxISO: 1600), "recovered light returns to safe shutter")
    let recovered = AEShutterPolicy.target(current: atMax, step: -0.2, limits: limits,
        preferredSeconds: preferred, mains: mains, fps: fps, ultraDark: dark.active)
    check(near(recovered.seconds, preferred) && recovered.iso < 1600, "ISO can drop after safe-shutter recovery")
} }
// A hardware duration cap can make the nominal default rung unavailable.
let shortLimits = AEHardwareLimits(minISO: 25, maxISO: 1600, minSeconds: 1/10000, maxSeconds: 1/150)
let shortTarget = AEShutterPolicy.target(current: .init(seconds: 1/200, iso: 100), step: 0,
    limits: shortLimits, preferredSeconds: 1/50, mains: .hz50)
check(near(shortTarget.seconds, 1/200), "restricted hardware selects next legal rung")
let fixedLimits = AEHardwareLimits(minISO: 25, maxISO: 1600, minSeconds: 1/75, maxSeconds: 1/75)
check(near(AEShutterPolicy.target(current: .init(seconds: 1/75, iso: 100), step: 1,
    limits: fixedLimits, preferredSeconds: 1/50, mains: .hz50).seconds, 1/75), "manual shutter priority remains exact")
for dt in [1.0/60, 1.0/30, 1.0/15] {
    let recordingStep = AEMeter.smoothStep(4, dt: dt, recording: true)
    check(recordingStep > 0 && recordingStep <= 2.4 * dt, "recording damping independent of metering cadence")
    let smallRecStep = AEMeter.smoothStep(0.3, dt: dt, recording: true)
    check(smallRecStep > 0 && smallRecStep <= 0.6 * dt, "recording small-error damping")
    check(recordingStep < AEMeter.smoothStep(4, dt: dt), "recording is gentler than preview")
}
check(near(AEInputMode.hlg.keyTarget, 0.160) && near(AEInputMode.hlg.ceilP95, 0.76)
    && near(AEInputMode.hlg.ceilP98, 1.00), "brighter HLG indoor profile")
for mode in AEInputMode.allCases {
    let spotDark = AEMeter.s9Error(daylight, mode: mode, spotMean: 0.04)
    let spotBright = AEMeter.s9Error(daylight, mode: mode, spotMean: 0.6)
    check(spotDark > AEMeter.s9Error(daylight, mode: mode) && spotBright < spotDark, "tap region steers metering")
    check(near(AEMeter.s9Error(daylight, mode: mode, spotMean: .nan), AEMeter.s9Error(daylight, mode: mode)), "invalid ROI uses global key")
    check(near(AEMeter.s9Error(scaled(daylight, 2), mode: mode, spotMean: 0.08), spotDark - 1), "ROI retains -1 EV/EV covariance")
    var roiBins = [UInt32](repeating: 0, count: 256)
    roiBins[64] = 3; roiBins[128] = 1
    let meter = AEMeter(mode: mode)
    check(near(meter.mean(roiBins)!, (3 * max(0, mode.linearize(64.0/255)) + max(0, mode.linearize(128.0/255))) / 4), "weighted linear ROI mean")
    check(meter.mean([]) == nil && meter.mean([UInt32](repeating: 0, count: 256)) == nil, "missing ROI falls back")
    let highlights = AELinearPercentiles(p25: 0.1, p50: 0.18, p75: 0.23, p95: 5, p98: 10, p99: 20)
    check(AEMeter.s9Error(highlights, mode: mode, spotMean: 0.1) < spotDark, "global highlights still constrain dark tap")
}
var admission = AEControlAdmission()
admission.active = true; admission.recordingLocksExposure = false
let beforeRecord = admission.context!
_ = admission.transition(recording: true)
check(admission.context?.recording == true && admission.context?.epoch != beforeRecord.epoch, "auto AE admitted while old epochs expire")
admission.recordingLocksExposure = true
check(admission.context == nil, "manual recording blocks metering")
admission.recordingLocksExposure = false; admission.waking = true
check(admission.context == nil, "wake blocks auto recording AE")
admission.waking = false; admission.active = false
check(admission.context == nil, "inactive auto recording blocks AE")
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
