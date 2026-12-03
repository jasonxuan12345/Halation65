import Foundation

struct TimingDistribution: Codable {
    let samples: Int
    let p50: Double
    let p95: Double
    let max: Double
    init(_ values: [Double]) {
        let sorted = values.sorted()
        samples = sorted.count
        func percentile(_ p: Double) -> Double {
            sorted.isEmpty ? 0 : sorted[Int((Double(sorted.count-1)*p).rounded(.up))]
        }
        p50 = percentile(0.5)
        p95 = percentile(0.95)
        max = sorted.last ?? 0
    }
}

struct RenderTelemetry: Codable {
    var received = 0
    var rendered = 0
    var captureDrops = 0
    var inFlightDrops = 0
    var noDrawableDrops = 0
    var mappingErrors = 0
    var formatErrors = 0
    var gpuErrors = 0
    var tearingErrors = 0
    var checksumFrames = 0
    var lastGeneration: UInt32 = 0
    var lastAudit: [String: String] = [:]
    var attachmentValues: [String: String] = [:]
    var errors: [String] = []
    var dropReasons: [String: Int] = [:]
    var droppedFrames: Int { captureDrops + inFlightDrops + noDrawableDrops }
}

struct StressTelemetry: Codable {
    var running = false
    var completed = false
    var requestedHz = 60
    var requestedDurationSeconds = 10
    var elapsedSeconds: Double = 0
    var ticks = 0
    var published = 0
    var slotContentionAttempts = 0
    var bakeErrors = 0
    var bakeMS = TimingDistribution([])
    var tickIntervalMS = TimingDistribution([])
    var renderBaseline = RenderTelemetry()
    var renderEnd = RenderTelemetry()
}
