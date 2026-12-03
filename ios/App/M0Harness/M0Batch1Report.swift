import UIKit
import Metal

struct ScreenshotEvidence: Codable {
    let filename: String
    let selection: CaptureSelection
    let viewMode: DebugViewMode
    let sampling: String
    let timestamp: Date
}

struct RouteEvidence: Codable {
    let selection: CaptureSelection
    let configuration: [String: String]
    let render: RenderTelemetry
    let stressRuns: [StressTelemetry]
    let gpuBenchmarks: [GpuBenchmarkRun]
}

struct BuildConfigurationAudit: Codable {
    let cxxOptimizationLevel: String
    let ltoMode: String
}

struct M0Batch2Report: Encodable {
    let schemaVersion = 2
    let batch = 2
    let timestamp = Date()
    let deviceModel: String
    let iOSVersion: String
    let gitCommit: String
    let buildConfig: BuildConfigurationAudit
    let metalDevice: String
    let gpuFamily: String
    let thermalState: String
    let quadShuffleSelfTest: QuadShuffleSelfTestResult
    let capability: CapabilityReport
    let routes: [String: [CaptureSelection]]
    let routePolicy = "S AppleLog x420 -> A HLG x420 -> B explicit sRGB 420v; requested tier never silently falls back"
    let edr: [String: Double]
    let currentCalibration: OpticalControlParams
    let current: RouteEvidence
    let history: [RouteEvidence]
    let screenshots: [ScreenshotEvidence]
    let auditMethod = "Window-bounded frame & GPU timestamp telemetry; Pass 0-2 production timings exclude trailing diagnostic kernels when diagnosticsEnabled=false"
    let slotContentionMeaning = "Nonblocking reserve failures (skipped update); no thread waits or overwriting GPU-owned slots"
    let scopeNote = "Covers Batch 1 follow-ups (M0-B1-01/02/03) + Batch 2 PoC 3-4 (3-level micro-pyramid, 15Hz 256-bin histogram, Pass 1 spatial 3-band + quad_shuffle_xor SLC dual-output, Pass 2 1-Tap display)"
}

enum M0ReportStore {
    static func directory() throws -> URL {
        let directory = URL.documentsDirectory.appendingPathComponent("M0Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func write<T: Encodable>(_ value: T, name: String) throws -> URL {
        let url = try directory().appendingPathComponent(name)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: url, options: .atomic)
        return url
    }
}

struct M0SmokeReport: Encodable {
    let deviceName: String
    let deviceModel: String
    let iOSVersion: String
    let gitCommit: String
    let metalDeviceName: String
    let gpuFamily: String
    let colorCoreBakeOK: Bool
}

func hardwareModel() -> String {
    var system = utsname()
    uname(&system)
    return withUnsafeBytes(of: &system.machine) { bytes in
        String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}

func appleGPUFamily(_ gpu: MTLDevice) -> String {
    if #available(iOS 26.0, *), gpu.supportsFamily(.apple10) { return "Apple10" }
    let families: [(MTLGPUFamily, String)] = [
        (.apple9, "Apple9"), (.apple8, "Apple8"), (.apple7, "Apple7"),
        (.apple6, "Apple6"), (.apple5, "Apple5"), (.apple4, "Apple4"),
        (.apple3, "Apple3"), (.apple2, "Apple2"), (.apple1, "Apple1")
    ]
    return families.first { gpu.supportsFamily($0.0) }?.1 ?? "Unknown"
}

func thermalStateString(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
}
