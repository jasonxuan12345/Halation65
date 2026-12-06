import Foundation

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() { fatalError(message) }
}
func csv(_ rows: [[String: String]]) -> String {
    M4TelemetryRow.columns.joined(separator: ",") + "\n" + rows.map { M4TelemetryRow(values: $0).csv }.joined()
}
let rows: [[String: String]] = (0..<10).map { i in
    ["event": "sample", "scenario": "fixture,\"quoted\"\nscene", "pts": String(100 + i), "hostUptime": String(i),
     "iso": "100", "shutter": "0.0166667", "wbR": "2", "wbG": "1", "wbB": "1.5", "maxWhiteBalanceGain": "4",
     "focalScale": "1", "autofocusSupported": "false", "activeStabilizationMode": "1", "ringDroppedRows": "0",
     "stepEV": "0.1", "d_eff": "0.15", "recording": "true"]
}
let parsed = try M4QuickCSVReview.parse(csv(rows))
check(parsed.count == 10 && parsed[0]["scenario"] == rows[0]["scenario"], "CSV quote/newline round trip")
let good = try M4QuickCSVReview.review(csv(rows))
check(good.count >= 8 && good.allSatisfy { $0.status == "PASS" }, "valid sampled hardware fixture")
func rejects(_ field: String, _ value: String, _ name: String) throws {
    var bad = rows; bad[5][field] = value
    let reviewed = try M4QuickCSVReview.review(csv(bad))
    check(reviewed.contains { $0.name == name && $0.status == "FAIL" }, "counterexample: \(field)")
}
try rejects("wbR", "nan", "白平衡合法范围")
try rejects("focalScale", "1.11", "镜头倍率与定焦短路")
try rejects("focalScale", "1.04", "镜头倍率与定焦短路")
try rejects("activeStabilizationMode", "0", "防抖实际回读")
try rejects("ringDroppedRows", "1", "CSV零溢出")
try rejects("stepEV", "0.5", "AE步进保护")
try rejects("d_eff", "0.4", "暖光门控范围")
try rejects("shutter", "0.033333", "录中锁参采样")
var noRecording = rows
for i in noRecording.indices { noRecording[i]["recording"] = "false" }
let noRecordingReview = try M4QuickCSVReview.review(csv(noRecording))
check(noRecordingReview.contains { $0.name == "录中锁参采样" && $0.status == "NOT_MEASURED" }, "missing measurement cannot pass")
for bad in ["event,pts\nsample,1\n", M4TelemetryRow.columns.joined(separator: ",") + "\n\"unterminated", csv([])] {
    do { _ = try M4QuickCSVReview.review(bad); fatalError("invalid CSV passed") }
    catch { checks += 1 }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?
    func set(_ value: Result<T, Error>) { lock.lock(); result = value; lock.unlock() }
    func get() throws -> T { lock.lock(); defer { lock.unlock() }; return try result!.get() }
}
let completed = DispatchSemaphore(value: 0)
let result = Box<URL>()
let directory = FileManager.default.temporaryDirectory.appendingPathComponent("m4-oneclick-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let recorder = M4TelemetryRecorder(directory: directory.appendingPathComponent("raw"))
var oldRunSample = rows[0]; oldRunSample["scenario"] = "old_run"
recorder.sampleHardware(oldRunSample)
Task.detached {
    do {
        try await recorder.beginScope(id: UUID())
        var newRunSample = rows[1]; newRunSample["scenario"] = "new_run"
        recorder.sampleHardware(newRunSample)
        let payload = directory.appendingPathComponent("results")
        let exported = try await recorder.export(to: payload)
        let data = try String(contentsOf: exported, encoding: .utf8)
        guard data.contains("new_run"), !data.contains("old_run") else { throw M4QuickCSVReview.failure("scoped CSV leaked prior run") }
        try await M4QuickFiles.write(Data("{\"fixture\":true}".utf8), to: payload.appendingPathComponent("report.json"))
        let zip = try await M4QuickFiles.archive(directory: payload, to: directory.appendingPathComponent("results.zip"))
        let moved = try await M4QuickFiles.archive(directory: payload, to: directory.appendingPathComponent("results-moved.zip"), moveSnapshot: true)
        let movedBytes = try Data(contentsOf: moved)
        guard movedBytes.prefix(2) == Data([0x50,0x4b]), FileManager.default.fileExists(atPath: payload.appendingPathComponent("report.json").path) else {
            throw M4QuickCSVReview.failure("moving upload snapshot must preserve the original results")
        }
        result.set(.success(zip))
    } catch { result.set(.failure(error)) }
    completed.signal()
}
check(completed.wait(timeout: .now() + 15) == .success, "scope/export/archive completes asynchronously")
let archive = try result.get()
let zipData = try Data(contentsOf: archive)
check(zipData.prefix(2) == Data([0x50, 0x4b]), "real system ZIP signature")
#if os(macOS)
let unzip = Process(); unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
unzip.arguments = ["-tq", archive.path]; unzip.standardOutput = FileHandle.nullDevice; unzip.standardError = FileHandle.nullDevice
try unzip.run(); unzip.waitUntilExit()
check(unzip.terminationStatus == 0, "system ZIP integrity")
#endif
#if canImport(os)
let sync = StabilizationOpticalSync()
let before = UserDefaults.standard.data(forKey: "M4LensBreathingProfiles")
sync.configure(deviceID: "fixture_\(UUID().uuidString)", autofocusSupported: true)
sync.useValidationProfile(true)
check(sync.snapshot.profileSource == "validation_fixture", "transient fixture explicitly labelled")
sync.useValidationProfile(false)
check(sync.snapshot.profileSource == "uncalibrated_identity", "stored profile restored")
check(UserDefaults.standard.data(forKey: "M4LensBreathingProfiles") == before, "validation never overwrites physical calibration")
#endif
print("M4 one-click PASS \(checks) scope/CSV/counterexample/real-ZIP checks")
