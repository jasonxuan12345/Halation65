import Foundation

enum M2GateStatus: String, Codable { case passed, failed, notMeasured }
struct M2ExitGate: Codable {
    let id: Int
    let name: String
    let status: M2GateStatus
    let reason: String
}

struct M2SuiteFacts: Codable {
    var complete = false
    var routesCompleted = 0
    var syntheticPassed = false
    var completedFrames = 0
    var auditedFrames = 0
    var errors = 0
    var opticalViolations = 0
    var encodeViolations = 0
    var switches = 0
    var successfulWakes = 0
    var liveMappingsAfterDrain: UInt64 = 0
    var worstCommandP95MS = 0.0
    var captureDrops = 0
    var inFlightDrops = 0
    var stressRoutes = 0
}

enum M2ExitGatePolicy {
    static func evaluate(_ facts: M2SuiteFacts) -> [M2ExitGate] {
        let leakFailure = facts.liveMappingsAfterDrain != 0
        let mathFailure = facts.errors != 0 || facts.opticalViolations != 0 || facts.encodeViolations != 0
        let timingFailure = facts.worstCommandP95MS >= 5 || facts.captureDrops != 0 || facts.inFlightDrops != 0
        return [
            M2ExitGate(id: 1, name: "零拷贝/分配/泄漏", status: leakFailure ? .failed : .notMeasured,
                reason: "Mapped wrapper drain is a proxy; 10000 frames, 50 switches/wakes and Allocations/Leaks zero-allocation evidence remain required."),
            M2ExitGate(id: 2, name: "GPU性能/SLC", status: timingFailure ? .failed : .notMeasured,
                reason: "Command intervals/drop counts retained; exclusive Pass0<0.5/Pass1<3.8/Pass2<0.3ms, total<5ms and SLC>90% need System Trace. Step5 Pass2<0.25ms remains separate."),
            M2ExitGate(id: 3, name: "光学/数学/观感", status: mathFailure || (facts.complete && !facts.syntheticPassed) ? .failed : .notMeasured,
                reason: "Synthetic and sampled live audits are recorded; high-contrast scenes, moire/banding and mode-switch appearance need visual signoff."),
            M2ExitGate(id: 4, name: "睡眠/fair/功耗", status: facts.complete && facts.successfulWakes != 50 ? .failed : .notMeasured,
                reason: "50 accelerated wakes do not certify real 8s/45s thresholds, zero flashes, 59.94fps ten-minute pacing or >0.5W saving."),
            M2ExitGate(id: 5, name: "单机三轨底片", status: mathFailure ? .failed : .notMeasured,
                reason: "S/A/forceTierBMock coverage and 120Hz attempts are recorded; missing routes/cadence and Resolve reference matching cannot be inferred.")
        ]
    }

    static func automatedChecksPassed(_ f: M2SuiteFacts) -> Bool {
        f.complete && f.routesCompleted == 3 && f.syntheticPassed && f.completedFrames >= 10_000 &&
        f.auditedFrames > 0 && f.errors == 0 && f.opticalViolations == 0 && f.encodeViolations == 0 &&
        f.switches >= 50 && f.successfulWakes == 50 && f.liveMappingsAfterDrain == 0 && f.stressRoutes == 3
    }
}
