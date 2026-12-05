import Foundation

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
check(PyramidHistogramStrategy.allCases.map(\.rawValue) == [0,1,2,3,4], "host strategy IDs are stable")
check(Set(PyramidHistogramStrategy.allCases.map(\.label)).count == 5, "unique exported strategies")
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
print("M2 Step 3: \(checks) histogram/reference/diagnostic gate and clock checks PASS")
