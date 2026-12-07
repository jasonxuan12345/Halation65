import Foundation

struct HistogramPercentiles {
    let total: UInt64
    let values: [Float]
}

enum HistogramStatistics {
    static let bins = 256
    // Nearest-rank empirical quantiles. Floor(total*p) incorrectly selects an
    // empty leading bin for small samples and biases percentile boundaries.
    static func evaluate(_ counts: UnsafeBufferPointer<UInt32>) -> HistogramPercentiles {
        precondition(counts.count == bins)
        let total = counts.reduce(UInt64(0)) { $0 + UInt64($1) }
        guard total > 0 else { return HistogramPercentiles(total: 0, values: [0, 0, 0, 0]) }
        let ranks = [0.50, 0.95, 0.99, 0.999].map { max(1, UInt64(ceil(Double(total) * $0))) }
        var values = [Float](repeating: 0, count: ranks.count)
        var cumulative: UInt64 = 0
        var next = 0
        for i in 0..<bins {
            cumulative += UInt64(counts[i])
            while next < ranks.count && cumulative >= ranks[next] {
                values[next] = Float(i) / 255
                next += 1
            }
            if next == ranks.count { break }
        }
        return HistogramPercentiles(total: total, values: values)
    }
}
