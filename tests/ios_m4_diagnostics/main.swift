import Foundation

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1; if !value() { fatalError(message) }
}
let plan = MediaDiagnosticConfiguration.plan
check(plan.count == 24 && Set(plan.map(\.id)).count == plan.count, "complete uniquely labelled plan")
check(plan.first!.id == "baseline" && plan.last!.id == "baseline_repeat", "bracketed baseline")
check(plan.filter { $0.poolCapacity == 8 && $0.ledgerCapacity == 8 }.count >= 2, "independent/VT eight-slot experiments")
check(plan.contains { $0.poolCapacity == 10 && $0.seconds >= 60 }, "sustained ten-slot test")
check(plan.contains { !$0.traceFrames }, "instrumentation control")
check(plan.contains { !$0.dataRateLimits } && plan.contains { $0.initialSpeed == nil }, "explicitly omitted codec properties")
check(plan.allSatisfy { $0.poolCapacity <= 10 && $0.ledgerCapacity <= 10 && $0.seconds >= 30 }, "bounded memory and meaningful duration")
check(!MediaThroughputGate.passed(frames: 1099, span: 24.465839, fps: 60, maxGap: 0.033349,
    preDrops: 368, lateDrops: 0), "known device regression must FAIL")
check(MediaThroughputGate.passed(frames: 1800, span: 30, fps: 60, maxGap: 1/60,
    preDrops: 0, lateDrops: 0), "true 60fps control")
check(!MediaThroughputGate.passed(frames: 1800, span: 30, fps: 60, maxGap: 1/30,
    preDrops: 0, lateDrops: 0), "average alone cannot hide gaps")
check(!MediaThroughputGate.passed(frames: 1800, span: .nan, fps: 60, maxGap: 1/60,
    preDrops: 0, lateDrops: 0), "missing/invalid timing cannot pass")
let recorder = MediaDiagnosticRecorder()
recorder.acquired(surface: 4)
let token = recorder.token(surface: 4)
check(token == 1, "acquire correlates surface to token")
recorder.gpuCompleted(token)
recorder.mark(token) { $0.encodeEnterNS = MediaDiagnosticRecorder.now; $0.pts = 0 }
recorder.mark(token) { $0.encodeCallStartNS = MediaDiagnosticRecorder.now }
recorder.output(token, status: 0, idr: true)
recorder.mark(token) { $0.encodeReturnNS = MediaDiagnosticRecorder.now }
recorder.dropped("poolExhausted"); recorder.dropped("ledgerFull"); recorder.dropped("gate", writerPending: 6)
let snapshot = recorder.snapshot()
check(snapshot.frames.count == 1 && snapshot.frames[0].outputIDR == true, "output trace")
check(snapshot.drops.values.reduce(0,+) == 3 && snapshot.writerPendingHighWaterMark == 6, "split drops and writer pressure")
check(snapshot.latency["VTCallbackResidence"]?.count == 1, "measured callback timing")
let latency = MediaLatencySummary([1,2,3,4,5, .nan, -.infinity])
check(latency.count == 5 && latency.p50MS == 3 && latency.p95MS == 5, "finite latency percentiles")
recorder.acquired(surface: 4)
check(recorder.token(surface: 4) == 2 && recorder.snapshot().frames[0].token == 1, "recycled surface does not overwrite old frame")
for i in 0..<MediaDiagnosticRecorder.maximumFrames { recorder.acquired(surface: UInt32(i + 100)) }
check(recorder.snapshot().traceOverflow == 2, "hard trace bound reports overflow")
print("M4 media diagnostics PASS \(checks) production plan/trace/false-pass regression checks")
