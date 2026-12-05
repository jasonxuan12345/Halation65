import Foundation

var checks = 0
func check(_ result: @autoclosure () -> Bool, _ label: String) {
    checks += 1
    if !result() { fatalError(label) }
}
check(GrainPhaseSequence.unit(0) == 0, "phase origin")
check(GrainPhaseSequence.unit(.max) < 1, "UInt32 maximum must never round up to 1 in Float")
for boundary: UInt32 in [0, 1, 255, 256, 0x7FFF_FFFF, 0xFFFF_FF00, .max] {
    let actual = GrainPhaseSequence.unit(boundary)
    check(actual >= 0 && actual < 1, "closed-open phase domain")
    check(abs(Double(actual) - Double(boundary) / 4_294_967_296) < 1.0 / 16_777_216, "bounded Q32 conversion error")
}
var phase = GrainPhaseSequence()
var x: UInt64 = 0, y: UInt64 = 0
for i in 0..<1_000_000 {
    x = (x + 3_242_174_889) % 4_294_967_296
    y = (y + 2_447_445_414) % 4_294_967_296
    let p = phase.next()
    check(p.x >= 0 && p.x < 1 && p.y >= 0 && p.y < 1, "wrapped R2 domain at \(i)")
    check(abs(Double(p.x) - Double(x)/4_294_967_296) < 1.0/16_777_216 &&
          abs(Double(p.y) - Double(y)/4_294_967_296) < 1.0/16_777_216, "independent UInt64 modulo oracle")
}
var focal = FocalBreathingScale()
check(focal.update(focalPixels:nil) == 1, "no intrinsics fallback")
check(focal.update(focalPixels:2000) == 1, "first focal establishes reference")
check(abs(focal.update(focalPixels:2100)-1.05) < 0.00001, "focus breathing ratio")
check(focal.update(focalPixels:10000) == 1.15, "upper clamp")
check(focal.update(focalPixels:100) == 0.85, "lower clamp")
for bad: Float in [.nan, .infinity, -.infinity, 0, -10] {
    check(focal.update(focalPixels:bad) == 1, "invalid intrinsics cannot inject NaN")
}
check(focal.update(focalPixels:2000) == 1, "bad metadata does not change baseline")
focal.reset()
check(focal.update(focalPixels:3000) == 1, "new physical lens resets reference")
print("M2 Step4: \(checks) phase/focal checks PASS")
