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
facts.worstCommandP95MS = 5
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Strict total boundary")
facts.worstCommandP95MS = 0; facts.captureDrops = 1
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Capture drops retained")
facts.captureDrops = 0; facts.inFlightDrops = 1
check(M2ExitGatePolicy.evaluate(facts)[1].status == .failed,"Render drops retained")
let data = try JSONEncoder().encode(M2ExitGatePolicy.evaluate(facts))
let decoded = try JSONDecoder().decode([M2ExitGate].self,from:data)
check(decoded.count == 5,"Five explicit gates serialized")
print("M2 Step6: \(checks) exit-gate evidence checks PASS")
