import Foundation

// The only shipping histogram implementation. Historical candidates remain in Git.
enum PyramidHistogramStrategy: UInt32, Codable {
    case coopGather1Bank = 4
    var label: String { "coop_gather_1bank" }
}

enum PyramidDiagnosticMath {
    // Wait for every submitted frame to return its permit, then restore the
    // semaphore's initial value before releasing it. libdispatch traps when a
    // semaphore is destroyed with current value below its original value.
    static func drain(_ semaphore: DispatchSemaphore, capacity: Int) {
        precondition(capacity > 0)
        for _ in 0..<capacity { semaphore.wait() }
        for _ in 0..<capacity { semaphore.signal() }
    }

    static func passes(_ times: [Double], expectedSamples: Int = 120) -> Bool {
        expectedSamples > 0 && times.count == expectedSamples && times.allSatisfy { $0.isFinite && $0 > 0 && $0 < 0.45 }
    }

    // sampleTimestamps().cpu is nanoseconds, not CACurrentMediaTime seconds.
    static func millisecondsPerTick(cpuStart: UInt64, cpuEnd: UInt64,
                                    gpuStart: UInt64, gpuEnd: UInt64) -> Double? {
        guard cpuEnd > cpuStart, gpuEnd > gpuStart else { return nil }
        let scale = Double(cpuEnd - cpuStart) / Double(gpuEnd - gpuStart) / 1_000_000
        return scale.isFinite && scale > 0 ? scale : nil
    }
}
