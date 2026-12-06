import Foundation

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ reason: String) {
    checks += 1
    if !value() { fatalError(reason) }
}
var facts = M2SuiteFacts()
check(!M2ExitGatePolicy.automatedChecksPassed(facts),"Empty report cannot pass")
facts.complete = true; facts.routesCompleted = 3; facts.syntheticPassed = true
facts.completedFrames = 10_000; facts.auditedFrames = 1
facts.switches = 50; facts.successfulWakes = 50; facts.stressRoutes = 3
check(M2ExitGatePolicy.automatedChecksPassed(facts),"Complete automated evidence")
check(M2ExitGatePolicy.evaluate(facts).allSatisfy { $0.status == .notMeasured },"External gates remain pending")
for i in 0..<12 {
    var invalid = facts
    switch i {
    case 0: invalid.complete = false
    case 1: invalid.routesCompleted = 2
    case 2: invalid.syntheticPassed = false
    case 3: invalid.completedFrames = 9_999
    case 4: invalid.auditedFrames = 0
    case 5: invalid.errors = 1
    case 6: invalid.opticalViolations = 1
    case 7: invalid.encodeViolations = 1
    case 8: invalid.switches = 49
    case 9: invalid.successfulWakes = 49
    case 10: invalid.liveMappingsAfterDrain = 1
    default: invalid.stressRoutes = 2
    }
    check(!M2ExitGatePolicy.automatedChecksPassed(invalid),"Missing/failed evidence must fail automated checks")
}
facts.liveMappingsAfterDrain = 1
check(M2ExitGatePolicy.evaluate(facts)[0].status == .failed,"Retained wrapper is a failure, not pending")
facts.liveMappingsAfterDrain = 0
facts.worstCommandP95MS = 11.6
check(M2ExitGatePolicy.evaluate(facts)[1].status == .notMeasured,"Mock timing cannot certify actual recording")
facts.saturatedGPUmaxMS = 3.5
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Saturated GPU strict boundary")
facts.saturatedGPUmaxMS = 2.9
check(M2ExitGatePolicy.evaluate(facts)[1].status == .notMeasured,"Recording evidence required")
facts.recordingGPUP95MS = 12.5; facts.recordingFrames = 603
facts.recordingCaptureDrops = 0; facts.recordingRenderDrops = 0
facts.recordingEncoderDrops = 0; facts.recordingThermalStable = true
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Recording P95 strict boundary")
facts.recordingGPUP95MS = 12.14
check(M2ExitGatePolicy.evaluate(facts)[1].status == .passed,"Both DR-012 budgets and recording checks pass")
facts.recordingThermalStable = false
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Thermal stability required")
facts.recordingThermalStable = true; facts.recordingEncoderDrops = 1
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Encoder drops cannot pass")
facts.recordingEncoderDrops = 0; facts.recordingFrames = 0
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Nonempty recording required")
facts.recordingFrames = 603; facts.saturatedGPUmaxMS = .nan
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Nonfinite saturation timing rejected")
facts.saturatedGPUmaxMS = 2.9
let legacy = try JSONDecoder().decode(M2SuiteFacts.self, from: Data("""
{"complete":false,"routesCompleted":0,"syntheticPassed":false,"completedFrames":0,"auditedFrames":0,
"errors":0,"opticalViolations":0,"encodeViolations":0,"switches":0,"successfulWakes":0,
"liveMappingsAfterDrain":0,"worstCommandP95MS":0,"captureDrops":0,"inFlightDrops":0,"stressRoutes":0}
""".utf8))
check(M2ExitGatePolicy.evaluate(legacy)[1].status == .notMeasured,"Legacy reports preserve missing-evidence status")
facts.captureDrops = 1
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Capture drops retained")
facts.captureDrops = 0; facts.inFlightDrops = 1
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Render drops retained")
let data = try JSONEncoder().encode(M2ExitGatePolicy.evaluate(facts))
let decoded = try JSONDecoder().decode([M2ExitGate].self,from:data)
check(decoded.count == 5,"Five explicit gates serialized")
print("M2 Step6: \(checks) exit-gate evidence checks PASS")
