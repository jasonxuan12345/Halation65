import Foundation

struct M4TelemetryRow {
    var values: [String: String]
    static let columns = ["event", "scenario", "pts", "hostUptime", "meterPTS", "inputMode", "controlEpoch", "meterEpoch",
        "Y_p99", "Y_p95", "Y_p50", "L_p99", "L_p95", "L_p50", "deltaEV", "stepEV", "userExposureBiasEV",
        "iso", "shutter", "aperture", "EV100", "rawCCT", "d_eff", "requestedDamp", "equivalentCCT",
        "ndStops", "preserveAmbientWarmth", "baseOpacity", "lookOpacity", "wbAB", "wbGM", "wbR", "wbG", "wbB", "maxWhiteBalanceGain",
        "focalScale", "lensPosition", "physicalDeviceID", "autofocusSupported", "profileSource", "activeStabilizationMode",
        "thermalState", "actualThermalState", "injectedThermalState", "injectedGyroMag", "validationAccelerated", "previewDivisor", "previewDim", "hudOpacity", "edrCap", "tripodDimmed", "serious1Tap", "recordingAllowed", "idleTimerDisabled", "cameraControlSupported", "hardwareEV", "hardwareSource", "gyroMag", "buttonLatencyMs", "screenStartLatencyMs", "recording",
        "syncPTS", "aeSyncTimeouts", "aePreSyncDrops", "ringDroppedRows", "gitCommit",
        "L_p25", "L_p75", "L_p98", "lutBiasEV", "rawTint"]
    static func escape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
    var csv: String { Self.columns.map { Self.escape(values[$0] ?? "") }.joined(separator: ",") + "\n" }
}

// Bounded even if storage is unavailable. The drop count is explicit in CSV.
struct M4TelemetryRing {
    private var rows: [M4TelemetryRow?]
    private var head = 0
    private(set) var count = 0
    private(set) var dropped = 0
    init(capacity: Int) { precondition(capacity > 0); rows = Array(repeating: nil, count: capacity) }
    mutating func append(_ row: M4TelemetryRow) {
        var row = row
        if count == rows.count { dropped += 1 }
        row.values["ringDroppedRows"] = String(dropped)
        if count == rows.count { rows[head] = row; head = (head + 1) % rows.count }
        else { rows[(head + count) % rows.count] = row; count += 1 }
    }
    var pending: [M4TelemetryRow] { (0..<count).compactMap { rows[(head + $0) % rows.count] } }
    mutating func removeFlushed() { rows = Array(repeating: nil, count: rows.count); head = 0; count = 0 }
}

final class M4TelemetryRecorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.halation65.m4.telemetry", qos: .utility)
    private var ring = M4TelemetryRing(capacity: 256)
    private var latest: [String: String] = [:]
    private var file: FileHandle?
    private var lastError: String?
    private var timer: DispatchSourceTimer?
    private(set) var url: URL // mutated only by queue; callers use returned scope/export URLs
    init(directory: URL? = nil) {
        let root = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("M4Telemetry")
        url = root.appendingPathComponent("m4_buildA_\(UUID().uuidString).csv")
        latest["gitCommit"] = Bundle.main.object(forInfoDictionaryKey: "GitCommitHash") as? String ?? "unknown"
        latest["scenario"] = "unlabelled"
        latest["recording"] = "false"
        queue.async { [self] in
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 5, repeating: 5, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.flushNow() }
            self.timer = timer; timer.resume()
        }
    }
    deinit { timer?.cancel(); try? file?.close() }
    func beginScope(id: UUID) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                self.flushNow()
                if let error = self.lastError {
                    c.resume(throwing: NSError(domain: "M4.Telemetry", code: 1, userInfo: [NSLocalizedDescriptionKey: error])); return
                }
                do {
                    try self.file?.close(); self.file = nil
                    self.url = self.url.deletingLastPathComponent().appendingPathComponent("m4_oneclick_\(id.uuidString).csv")
                    self.ring = M4TelemetryRing(capacity: 256)
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }
    func update(_ values: [String: String]) { queue.async { self.latest.merge(values) { _, new in new } } }
    func sampleHardware(_ values: [String: String]) {
        queue.async {
            self.latest.merge(values) { _, new in new }
            if let n = Double(self.latest["aperture"] ?? ""), let t = Double(self.latest["shutter"] ?? ""),
               let iso = Double(self.latest["iso"] ?? ""), let cct = Double(self.latest["rawCCT"] ?? "") {
                let sample = CameraIlluminanceSample(aperture: n, shutterSeconds: t, iso: iso, cctKelvin: cct)
                self.latest["EV100"] = IlluminanceCCTGate.sceneEV100(sample, ndStops: Int(self.latest["ndStops"] ?? "0") ?? 0).map { String($0) } ?? ""
            }
            self.append(event: "sample")
        }
    }
    func event(_ name: String, flush: Bool = false) {
        queue.async { self.append(event: name); if flush { self.flushNow() } }
    }
    private func append(event: String) {
        var values = latest
        values["event"] = event; values["hostUptime"] = String(ProcessInfo.processInfo.systemUptime)
        values["ringDroppedRows"] = String(ring.dropped)
        ring.append(M4TelemetryRow(values: values))
    }
    private func flushNow() {
        guard ring.count > 0 else { return }
        do {
            if file == nil {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: url.path) {
                    guard FileManager.default.createFile(atPath: url.path, contents: Data((M4TelemetryRow.columns.joined(separator: ",") + "\n").utf8)) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
                file = try FileHandle(forWritingTo: url); _ = try file?.seekToEnd()
            }
            let data = Data(ring.pending.map(\.csv).joined().utf8)
            let offset = try file!.offset()
            do { try file!.write(contentsOf: data); try file!.synchronize() }
            catch { try? file!.truncate(atOffset: offset); try? file!.seek(toOffset: offset); throw error }
            ring.removeFlushed(); lastError = nil
        } catch { lastError = String(describing: error) }
    }
    func flush(completion: (() -> Void)? = nil) { queue.async { self.flushNow(); completion?() } }
    func export(to directory: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            queue.async {
                self.append(event: "export"); self.flushNow()
                if let error = self.lastError { c.resume(throwing: NSError(domain: "M4.Telemetry", code: 1, userInfo: [NSLocalizedDescriptionKey: error])); return }
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let target = directory.appendingPathComponent("m4_buildA_export_\(UUID().uuidString).csv")
                    try FileManager.default.copyItem(at: self.url, to: target)
                    c.resume(returning: target)
                } catch { c.resume(throwing: error) }
            }
        }
    }
}

#if os(iOS)
import UIKit

final class M4TelemetryLifecycle {
    private var observers: [NSObjectProtocol] = []
    init(recorder: M4TelemetryRecorder) {
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
            object: nil, queue: .main) { [weak recorder] _ in
            guard let recorder else { return }
            let budget = UIApplication.shared.beginBackgroundTask(withName: "M4 CSV flush", expirationHandler: nil)
            recorder.event("willResignActive", flush: true)
            recorder.flush {
                DispatchQueue.main.async { if budget != .invalid { UIApplication.shared.endBackgroundTask(budget) } }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil, queue: nil) { [weak recorder] _ in
            if ProcessInfo.processInfo.thermalState == .critical {
                recorder?.update(["thermalState": String(ProcessInfo.ThermalState.critical.rawValue)])
                recorder?.event("thermalCritical", flush: true)
            }
        })
    }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
}
#endif
