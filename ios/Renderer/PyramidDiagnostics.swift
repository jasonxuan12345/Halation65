import Foundation

// Diagnostic PSOs only. Live rendering keeps .baseline until device review.
enum PyramidHistogramStrategy: UInt32, CaseIterable, Codable {
    case baseline = 0
    case runLength = 1
    case bankedRunLength = 2
    case cooperative = 3
    case cooperativeRunLength = 4

    var label: String {
        switch self {
        case .baseline: return "baseline"
        case .runLength: return "runLength"
        case .bankedRunLength: return "bankedRunLength4"
        case .cooperative: return "cooperative"
        case .cooperativeRunLength: return "cooperativeRunLength"
        }
    }
}

enum PyramidDiagnosticMath {
    static func passes(_ times: [Double]) -> Bool {
        times.count == 120 && times.allSatisfy { $0.isFinite && $0 > 0 && $0 < 0.45 }
    }

    // sampleTimestamps().cpu is nanoseconds, not CACurrentMediaTime seconds.
    static func millisecondsPerTick(cpuStart: UInt64, cpuEnd: UInt64,
                                    gpuStart: UInt64, gpuEnd: UInt64) -> Double? {
        guard cpuEnd > cpuStart, gpuEnd > gpuStart else { return nil }
        let scale = Double(cpuEnd - cpuStart) / Double(gpuEnd - gpuStart) / 1_000_000
        return scale.isFinite && scale > 0 ? scale : nil
    }
}
