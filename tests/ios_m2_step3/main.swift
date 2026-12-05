import Foundation

// Run only in a child process: demonstrate the former Darwin libdispatch trap.
if CommandLine.arguments.contains("--reproduce-unbalanced-semaphore") {
    autoreleasepool {
        let semaphore = DispatchSemaphore(value: 3)
        for _ in 0..<3 { semaphore.wait() }
        withExtendedLifetime(semaphore) {}
    }
    exit(0) // A regression in the reproducer is detected by the Python runner.
}

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    checks += 1
    if !condition() { fatalError(label) }
}
func summarize(_ bins: [UInt32]) -> HistogramPercentiles {
    bins.withUnsafeBufferPointer { HistogramStatistics.evaluate($0) }
}
var bins = [UInt32](repeating: 0, count: 256)
check(summarize(bins).total == 0 && summarize(bins).values == [0,0,0,0], "empty histogram")
bins[255] = 1
check(summarize(bins).values == [1,1,1,1], "single bright pixel must not select empty bin zero")
bins[0] = 1
check(summarize(bins).values == [0,1,1,1], "nearest ranks for two samples")
bins = [UInt32](repeating: 0, count: 256)
bins[10] = 98; bins[200] = 1; bins[255] = 1
check(summarize(bins).values[2] == Float(200)/255, "99th sample of 100")
check(summarize(bins).values[3] == 1, "P999 retains bright tail")
bins = [UInt32](repeating: .max, count: 256)
check(summarize(bins).total == UInt64(UInt32.max)*256, "64-bit total must not truncate")
for code in 0..<256 {
    bins = [UInt32](repeating: 0, count: 256)
    bins[code] = 8_294_400
    let result = summarize(bins)
    check(result.total == 8_294_400 && result.values.allSatisfy { $0 == Float(code)/255 }, "constant field \(code)")
}
// Independent sorted-sample oracle for a deterministic nonuniform distribution.
let samples = (0..<2003).map { ($0 * 73 + ($0/11) * 19) % 256 }.sorted()
bins = [UInt32](repeating: 0, count: 256)
for sample in samples { bins[sample] += 1 }
let actual = summarize(bins)
for (index, p) in [0.5, 0.95, 0.99, 0.999].enumerated() {
    let expected = Float(samples[Int(ceil(Double(samples.count)*p))-1])/255
    check(actual.values[index] == expected, "independent empirical quantile \(p)")
}
check(PyramidHistogramStrategy.diagnosticCases.map(\.rawValue) == [1,3,4,5,6], "expert diagnostic strategy IDs")
check(Set(PyramidHistogramStrategy.diagnosticCases.map(\.label)).count == 5 && !PyramidHistogramStrategy.diagnosticCases.contains(.baseline), "five diagnostic candidates exclude unchanged production route")
let goodTimes = [Double](repeating: 0.3, count: 120)
check(PyramidDiagnosticMath.passes(goodTimes), "120 positive sub-limit samples")
check(!PyramidDiagnosticMath.passes(Array(goodTimes.dropLast())), "missing samples cannot pass")
for bad in [0.0, -0.1, 0.45, 0.451, Double.nan, Double.infinity] {
    var times = goodTimes; times[119] = bad
    check(!PyramidDiagnosticMath.passes(times), "no trimming of invalid/slow sample \(bad)")
}
let clockScale = PyramidDiagnosticMath.millisecondsPerTick(cpuStart: 5_000, cpuEnd: 2_005_000,
    gpuStart: 100, gpuEnd: 1100)
check(clockScale != nil && abs(clockScale! - 0.002) < 1e-12, "paired clocks use CPU nanoseconds")
check(PyramidDiagnosticMath.millisecondsPerTick(cpuStart: 5, cpuEnd: 5, gpuStart: 1, gpuEnd: 2) == nil, "zero CPU span")
check(PyramidDiagnosticMath.millisecondsPerTick(cpuStart: 5, cpuEnd: 4, gpuStart: 1, gpuEnd: 2) == nil, "reversed CPU span")
check(PyramidDiagnosticMath.millisecondsPerTick(cpuStart: 1, cpuEnd: 2, gpuStart: 5, gpuEnd: 5) == nil, "zero GPU span")
check(PyramidDiagnosticMath.millisecondsPerTick(cpuStart: 1, cpuEnd: 2, gpuStart: 5, gpuEnd: 4) == nil, "reversed GPU span")
check(PyramidDiagnosticMath.passes([Double](repeating: 0.3, count: 360), expectedSamples: 360), "stream plain expects 360 samples")
check(!PyramidDiagnosticMath.passes([Double](repeating: 0.3, count: 359), expectedSamples: 360), "missing stream sample fails")
check(!PyramidDiagnosticMath.passes([], expectedSamples: 0), "empty stream cannot pass")
for ten in [false, true] {
    let maximum = ten ? 1023 : 255, black = ten ? 64 : 16, white = ten ? 940 : 235
    for code in 0...maximum {
        let normalized = min(1.0, max(0.0, Double(code - black) / Double(white - black)))
        let expected = Int(floor(normalized * 255 + 0.5))
        let c = min(white, max(black, code)) - black
        let fast = ten ? (c * 305237 + 524288) >> 20 : (c * 1220945 + 521895) >> 20
        check(fast == expected, "fixed-point matches independent Double bin for \(maximum)/\(code)")
    }
}
let leases = PyramidStreamCollector()
let s0 = leases.acquire(frame: 0)!, s1 = leases.acquire(frame: 1)!, s2 = leases.acquire(frame: 2)!
check(Set([s0,s1,s2]).count == 3, "three distinct input/histogram leases")
leases.finish(frame: 1, slot: s1, histogram: false, start: 1, end: 1.0003, error: nil)
let s3 = leases.acquire(frame: 3)!
check(s3 == s1 && s3 != s0, "out-of-order callback returns actual slot, not frame modulo")
for (frame, slot) in [(0,s0),(2,s2),(3,s3)] {
    leases.finish(frame: frame, slot: slot, histogram: frame == 3, start: 1, end: 1.0003, error: nil)
}
let snapshot = leases.snapshot()
check(snapshot.samples.map(\.frame) == [0,1,2,3] && snapshot.active == 0 && snapshot.leaseErrors == 0 && snapshot.highWater == 3, "drained ordered results with capacity three")
leases.finish(frame: 3, slot: s3, histogram: true, start: 1, end: 1.0003, error: nil)
check(leases.snapshot().leaseErrors == 1 && leases.snapshot().samples.count == 4, "duplicate completion cannot duplicate a free slot")
let failed = PyramidStreamCollector(), failureSlot = failed.acquire(frame: 0)!
failed.finish(frame: 0, slot: failureSlot, histogram: true, start: .nan, end: .infinity, error: "GPU error")
let failureSample = failed.snapshot().samples[0]
check(failureSample.gpuMS == nil && failureSample.error == "GPU error" && failed.snapshot().active == 0, "GPU failure retained and slot returned")
check((try? JSONEncoder().encode(failureSample)) != nil, "invalid timestamps cannot poison JSON encoding")
// Exercise the actual production drain helper, including pending completions.
func verifyBalancedDrain(_ acquired: Int) {
    let semaphore = DispatchSemaphore(value: 3)
    for _ in 0..<acquired { semaphore.wait() }
    DispatchQueue.global().async {
        for _ in 0..<acquired { semaphore.signal() }
    }
    PyramidDiagnosticMath.drain(semaphore, capacity: 3)
    for _ in 0..<3 {
        check(semaphore.wait(timeout: .now()) == .success, "drain restores all initial permits")
    }
    check(semaphore.wait(timeout: .now()) == .timedOut, "drain does not over-signal")
    for _ in 0..<3 { semaphore.signal() }
    // Scope exit must release a balanced semaphore without trapping.
}
for pending in 0...3 { verifyBalancedDrain(pending) }
print("M2 Step 3: \(checks) histogram/reference/diagnostic gate and clock checks PASS")
