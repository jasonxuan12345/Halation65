import Foundation

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !value() { fatalError(message) }
}
func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-8) -> Bool { abs(a - b) < tolerance }
typealias Gains = CameraWhiteBalanceSanitizer.Gains
var sanitizer = CameraWhiteBalanceSanitizer()
var calibrations = 0
let calibrated = Gains(red: 2.4, green: 1.3, blue: 1.9)
func calibration() -> Gains { calibrations += 1; return calibrated }
let invalid = Gains(red: .nan, green: 2, blue: .infinity)
check(sanitizer.sanitize(invalid, maximum: 4, calibration5500K: calibration) == calibrated, "cold invalid gains use physical 5500K calibration")
check(calibrations == 1, "cold calibration called once")
let valid = Gains(red: 2.9, green: 1.2, blue: 1.7)
check(sanitizer.sanitize(valid, maximum: 4, calibration5500K: calibration) == valid, "valid gains cached")
check(sanitizer.sanitize(invalid, maximum: 4, calibration5500K: calibration) == valid && calibrations == 1, "abnormal sample reuses last valid gains")
check(sanitizer.sanitize(invalid, maximum: 2, calibration5500K: calibration)?.red == 2, "cache reclamped to new limit")
check(sanitizer.sanitize(Gains(red: -1, green: 0.5, blue: 8), maximum: 4, calibration5500K: calibration) ==
      Gains(red: 1, green: 1, blue: 4), "finite values hard clamped")
var broken = CameraWhiteBalanceSanitizer()
check(broken.sanitize(invalid, maximum: 4, calibration5500K: { invalid }) == nil, "invalid calibration never falls back to unity")
check(broken.sanitize(valid, maximum: .nan, calibration5500K: calibration) == nil, "invalid hardware bound rejected")
check(broken.sanitize(valid, maximum: 0.5, calibration5500K: calibration) == nil, "inverted hardware range rejected")
var anotherLens = CameraWhiteBalanceSanitizer()
check(anotherLens.sanitize(invalid, maximum: 4, calibration5500K: calibration) == calibrated, "new lens has independent cache")

func scene(ev: Double, cct: Double = 2700) -> CameraIlluminanceSample {
    CameraIlluminanceSample(aperture: 2, shutterSeconds: 4 / exp2(ev), iso: 100, cctKelvin: cct)
}
var controls = CameraColorControls()
check(near(IlluminanceCCTGate.sceneEV100(scene(ev: 7), ndStops: 0)!, 7), "EV100 formula")
let outdoor = CameraIlluminanceSample(aperture: 1.8, shutterSeconds: 1 / 100, iso: 50, cctKelvin: 3000)
let filtered = CameraIlluminanceSample(aperture: 1.8, shutterSeconds: 1 / 100, iso: 800, cctKelvin: 3000)
check(near(IlluminanceCCTGate.sceneEV100(outdoor, ndStops: 0)!, IlluminanceCCTGate.sceneEV100(filtered, ndStops: 4)!), "ND restores physical scene illuminance")
check(near(IlluminanceCCTGate.effectiveDamp(scene(ev: 7), controls: controls)!, 0.30), "indoor warm-light maximum")
check(IlluminanceCCTGate.effectiveDamp(scene(ev: 8.5), controls: controls) == 0, "bright warm sunset bypass")
check(IlluminanceCCTGate.effectiveDamp(scene(ev: 6, cct: 3800), controls: controls) == 0, "cool illuminant bypass")
var previous = 1.0
for i in 0...1500 {
    let damp = IlluminanceCCTGate.effectiveDamp(scene(ev: 7 + Double(i) / 1000), controls: controls)!
    check(damp >= 0 && damp <= 0.30 && damp <= previous, "smooth monotonic EV gate")
    previous = damp
}
controls.ndCompensationStops = 4
check(IlluminanceCCTGate.effectiveDamp(scene(ev: 5), controls: controls) == 0, "ND prevents outdoor warmth suppression")
controls.preserveAmbientWarmth = true
check(IlluminanceCCTGate.effectiveDamp(scene(ev: 0), controls: controls) == 0, "manual preserve warmth bypass")
let badScene = CameraIlluminanceSample(aperture: 0, shutterSeconds: .nan, iso: .infinity, cctKelvin: .nan)
check(IlluminanceCCTGate.sceneEV100(badScene, ndStops: 0) == nil, "invalid metering rejected")
check(IlluminanceCCTGate.sceneEV100(scene(ev: 7), ndStops: 1) == nil, "unsupported ND stop rejected")
for i in 0...3000 {
    let damp = Double(i) / 10000
    let kelvin = IlluminanceCCTGate.equivalentCCT(for: damp)
    let forward = 0.55 * IlluminanceCCTGate.smoothstep((4200 - kelvin) / 1500)
    check(near(forward, damp), "frozen M1 scalar/SIMD inverse damping equivalence")
}
check(IlluminanceCCTGate.equivalentCCT(for: .nan).isFinite, "inverse finite fallback")
var gate = IlluminanceCCTGate()
check(gate.shouldRequestAutomatic(damp: 0.10, now: 0, recording: false), "initial automatic request")
gate.published(damp: 0.10, at: 0)
check(!gate.shouldRequestAutomatic(damp: 0.13, now: 0.249, recording: false), "250ms limiter")
check(!gate.shouldRequestAutomatic(damp: 0.119, now: 0.250, recording: false), "0.02 damping deadband")
check(gate.shouldRequestAutomatic(damp: 0.12, now: 0.250, recording: false), "automatic threshold inclusive")
gate.published(damp: 0.29, at: 1)
check(gate.shouldRequestAutomatic(damp: 0.30, now: 1.25, recording: false), "maximum endpoint ignores delta deadband")
gate.published(damp: 0.30, at: 1.25)
check(!gate.shouldRequestAutomatic(damp: 0.30, now: 2, recording: false), "unchanged endpoint never rebakes continuously")
gate.published(damp: 0.01, at: 2)
check(gate.shouldRequestAutomatic(damp: 0, now: 2.25, recording: false), "zero endpoint bypasses delta deadband")
check(!gate.shouldRequestAutomatic(damp: 0.30, now: 10, recording: true), "no automatic requests while recording")
var failed = IlluminanceCCTGate()
check(failed.shouldRequestAutomatic(damp: 0.1, now: 0, recording: false), "attempt before contended bake")
check(!failed.shouldRequestAutomatic(damp: 0.2, now: 0.1, recording: false), "failed attempts still bounded to 4Hz")
check(failed.lastPublishedDamp == nil, "unpublished bake cannot advance accepted damping")

#if canImport(os)
let queue = DispatchQueue(label: "test.m4.scene")
let controller = CameraColorController(queue: queue)
var requests: [CameraColorController.Request] = [] // control queue only
controller.onBakeRequest = { requests.append($0) }
controller.configure(mode: .appleLog); queue.sync {}
let configured = requests.last!
check(!configured.automatic, "cold recipe request")
controller.observe(scene(ev: 6)); queue.sync {}
let automatic = requests.last!
check(automatic.automatic && automatic.damp == 0.30, "warm scene automatic request")
controller.setRecording(true)
var published = 0
check(!controller.publish(automatic, action: { published += 1 }), "in-flight automatic bake cannot publish after record trigger")
let count = requests.count
controller.observe(scene(ev: 5)); queue.sync {}
check(requests.count == count, "recording metering freezes")
var manual = CameraColorControls(); manual.preserveAmbientWarmth = true
controller.setControls(manual); queue.sync {}
let warmBypass = requests.last!
check(!warmBypass.automatic && warmBypass.damp == 0, "manual request bypasses recording/250ms limiter")
check(controller.publish(warmBypass, action: { published += 1 }) && published == 1, "manual LUT publication remains responsive")
manual.ndCompensationStops = 4; manual.baseOpacity = 0.4; manual.lookOpacity = 0.6
manual.whiteBalanceAB = 0.2; manual.whiteBalanceGM = -0.2
controller.setControls(manual); queue.sync {}
check(!controller.publish(warmBypass, action: { published += 1 }), "old manual result cannot overwrite new controls")
let updated = requests.last!
check(updated.controls == manual && !updated.automatic, "ND, both LUT intensities and both WB axes use manual bypass")
controller.setRecording(false)
check(!controller.publish(updated, action: { published += 1 }), "old recording generation rejected on stop")
controller.setControls(manual); queue.sync {}
check(controller.publish(requests.last!, action: { published += 1 }), "new preview generation can publish")
#endif
print("M4 Step2 PASS \(checks) production Swift checks")
