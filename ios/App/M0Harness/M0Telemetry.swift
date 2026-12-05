import Foundation

struct TimingDistribution: Codable {
    let samples: Int
    let mean: Double
    let p50: Double
    let p95: Double
    let p99: Double
    let max: Double

    init(_ values: [Double]) {
        let sorted = values.sorted()
        samples = sorted.count
        mean = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
        func percentile(_ p: Double) -> Double {
            sorted.isEmpty ? 0 : sorted[Int((Double(sorted.count - 1) * p).rounded(.up))]
        }
        p50 = percentile(0.50)
        p95 = percentile(0.95)
        p99 = percentile(0.99)
        max = sorted.last ?? 0
    }
}

enum PipelineWorkMode: Int, CaseIterable, Codable, Identifiable {
    case idle1080p = 0
    case recDualOut = 1
    case recNoPreviewWrite = 2

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .idle1080p: return "IDLE 1080p"
        case .recDualOut: return "REC DualOut"
        case .recNoPreviewWrite: return "REC NoPreview"
        }
    }
}

enum DebugViewMode: UInt32, CaseIterable, Codable, Identifiable {
    case normal = 0
    case stripes10Bit = 1
    case pyr0A = 2
    case pyr0CHalation = 3
    case nanOverlay = 4
    case mockEncodeReadback = 5

    var id: UInt32 { rawValue }
    var label: String {
        switch self {
        case .normal: return "正常取景"
        case .stripes10Bit: return "10-bit 条纹"
        case .pyr0A: return "Pass 0A 金字塔"
        case .pyr0CHalation: return "Pass 0C 红晕"
        case .nanOverlay: return "NaN 标红"
        case .mockEncodeReadback: return "4K 编码回读"
        }
    }
}

struct PyramidAuditSummary: Codable {
    var auditedFrames = 0
    var nanCount: UInt64 = 0
    var infCount: UInt64 = 0
    var negCount: UInt64 = 0
    var maxHalation: Float = 0
}

struct MockEncodeAuditSummary: Codable {
    var auditedFrames = 0
    var samplesChecked: UInt64 = 0
    var rangeViolations: UInt64 = 0
    var lsbAlignmentViolations: UInt64 = 0
    var nonZeroLumaFrames = 0
}

struct GpuTimingSummary: Codable {
    var counterSamplingSupported = false
    var pass0MS = TimingDistribution([])
    var pass1MS = TimingDistribution([])
    var pass2MS = TimingDistribution([])
    var totalGpuMS = TimingDistribution([])
}

struct QuadShuffleSelfTestResult: Codable {
    let passed: Bool
    let quadsChecked: Int
    let maxError: Float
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
    var histogramErrors = 0
    var lastGeneration: UInt32 = 0
    var inFlightHighWaterMark = 0
    var counterSamplingSupported = false
    var lastPass0MS: Double = 0
    var lastPass1MS: Double = 0
    var lastPass2MS: Double = 0
    var lastTotalGpuMS: Double = 0
    var lastHistogram: HistogramSnapshot?
    var pyramidAudit = PyramidAuditSummary()
    var mockEncodeAudit = MockEncodeAuditSummary()
    var lastAudit: [String: String] = [:]
    var attachmentValues: [String: String] = [:]
    var errors: [String] = []
    var dropReasons: [String: Int] = [:]
    var droppedFrames: Int { captureDrops + inFlightDrops + noDrawableDrops }
}

struct WindowTelemetry: Codable {
    let windowId: UInt64
    let startTimestamp: Date
    let endTimestamp: Date
    let captureWindowSeconds: Double
    let drainTailSeconds: Double
    let submitted: Int
    let completed: Int
    let captureDrops: Int
    let inFlightDrops: Int
    let noDrawableDrops: Int
    let mappingErrors: Int
    let formatErrors: Int
    let gpuErrors: Int
    let tearingErrors: Int
    let checksumFrames: Int
    let gpuTimings: GpuTimingSummary
    let pyramidAudit: PyramidAuditSummary
    let mockEncodeAudit: MockEncodeAuditSummary
    let lastHistogram: HistogramSnapshot?
    let baselineSnapshot: RenderTelemetry
    let endSnapshot: RenderTelemetry
    var liveProfileFrames: [M2LiveGPUFrame]? = nil
    var liveProfileDrops: [M2LiveGPUDrop]? = nil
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
    var window: WindowTelemetry?
}

struct GpuBenchmarkRun: Codable {
    let label: String
    let selection: CaptureSelection
    let workMode: PipelineWorkMode
    let diagnosticsEnabled: Bool
    let seriousThermal1Tap: Bool
    let calibration: OpticalControlParams
    let thermalState: String
    let window: WindowTelemetry
}
