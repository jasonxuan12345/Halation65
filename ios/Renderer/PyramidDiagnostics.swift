import Foundation

// Diagnostic PSOs only. Live rendering keeps .baseline until device review.
enum PyramidHistogramStrategy: UInt32, CaseIterable, Codable {
    case baseline = 0
    case orig873 = 1
    case cooperative = 3
    case coopGather1Bank = 4
    case coopGather4Bank = 5
    case splitConcurrentHist = 6

    static let diagnosticCases: [Self] = [.orig873, .cooperative, .coopGather1Bank, .coopGather4Bank, .splitConcurrentHist]

    var label: String {
        switch self {
        case .baseline: return "baseline"
        case .orig873: return "orig_873"
        case .cooperative: return "cooperative"
        case .coopGather1Bank: return "coop_gather_1bank"
        case .coopGather4Bank: return "coop_gather_4bank"
        case .splitConcurrentHist: return "split_concurrent_hist"
        }
    }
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

struct PyramidStreamSample: Codable {
    let frame: Int
    let slot: Int
    let histogram: Bool
    let gpuStart: Double?
    let gpuEnd: Double?
    let gpuMS: Double?
    let error: String?
}

// Capacity and ownership are separate. A callback returns its actual slot;
// no assumption about completion order or f%3 reuse. Also protects Swift arrays.
final class PyramidStreamCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var free = [0, 1, 2]
    private var owners: [Int: Int] = [:]
    private var samples: [PyramidStreamSample] = []
    private var violations = 0
    private var highWater = 0

    func acquire(frame: Int) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard let slot = free.popLast() else { violations += 1; return nil }
        owners[slot] = frame
        highWater = max(highWater, owners.count)
        return slot
    }

    func finish(frame: Int, slot: Int, histogram: Bool, start: Double, end: Double, error: String?) {
        lock.lock(); defer { lock.unlock() }
        guard owners[slot] == frame else { violations += 1; return }
        let elapsed = (end - start) * 1000
        let valid = start.isFinite && end.isFinite && start > 0 && end > start && elapsed.isFinite
        samples.append(PyramidStreamSample(frame: frame, slot: slot, histogram: histogram,
            gpuStart: start.isFinite ? start : nil, gpuEnd: end.isFinite ? end : nil,
            gpuMS: valid && error == nil ? elapsed : nil,
            error: error ?? (valid ? nil : "Invalid GPU timestamps")))
        owners.removeValue(forKey: slot)
        free.append(slot)
    }

    func snapshot() -> (samples: [PyramidStreamSample], leaseErrors: Int, highWater: Int, active: Int) {
        lock.lock(); defer { lock.unlock() }
        return (samples.sorted { $0.frame < $1.frame }, violations, highWater, owners.count)
    }
}
