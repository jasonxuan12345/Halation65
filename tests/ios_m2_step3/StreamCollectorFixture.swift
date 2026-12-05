import Foundation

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
