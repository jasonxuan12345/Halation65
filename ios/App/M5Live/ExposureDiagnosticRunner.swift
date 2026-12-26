#if os(iOS)
import AVFoundation
import Foundation
import UIKit

@MainActor
final class ExposureDiagnosticRunner {
    struct SavedState {
        var grade: GradeSettings
        var exposure: ExposureSettings
        var preferences: CameraPreferences
        var lens: FocalLengthOption
    }

    struct GroupSpec: Sendable {
        let id: String
        let title: String
        let lumix: Bool
        let nativeAE: Bool
        let nativeWB: Bool
        let lockAE: CameraSessionManager.DiagnosticHardwareSnapshot?
        let lockWB: CameraSessionManager.DiagnosticHardwareSnapshot?
        let fps: Int
        let effectsOn: Bool
        let waitAWB: Bool
    }

    private struct GroupRecord: Codable {
        var id: String
        var title: String
        var converged: Bool
        var movieFile: String
        var hardware: CameraSessionManager.DiagnosticHardwareSnapshot?
        var motionPeakRotation: Double
        var droppedFrames: Int
        var lutBaseID: String
        var lutLookID: String
        var lutBaseStrength: Double
        var lutLookStrength: Double
        var softToeF: Double
        var frameSamples: [AEDiagnosticFrameSample]
    }

    private struct ExposureDiagReport: Codable {
        var runID: UUID
        var gitCommit: String
        var startedAt: Date
        var finishedAt: Date?
        var groups: [GroupRecord]
        var comparisons: [String: String]
    }

    private weak var transport: LiveCameraTransport?
    private var task: Task<Void, Never>?
    private var cancelRequested = false
    private var currentSamples: [AEDiagnosticFrameSample] = []
    private var n1Hardware: CameraSessionManager.DiagnosticHardwareSnapshot?
    private var n4Hardware: CameraSessionManager.DiagnosticHardwareSnapshot?

    func bind(_ transport: LiveCameraTransport) { self.transport = transport }

    func start() {
        cancelRequested = false
        task?.cancel()
        task = Task { await self.run() }
    }

    func cancel() { cancelRequested = true; task?.cancel() }

    private func publishProgress(step: Int, title: String, detail: String, progress: Double, remaining: Int) {
        let payload = ExposureDiagnosticProgress(stepIndex: step, totalSteps: 6, title: title,
            detail: detail, progress: progress, estimatedRemainingSeconds: remaining)
        transport?.emitExposureDiagnosticProgress(payload)
    }

    private func finish(archive: URL?, error: String?) {
        transport?.emitExposureDiagnosticFinished(archiveURL: archive, error: error)
        transport?.emitExposureDiagnosticProgress(nil)
    }

    private func run() async {
        guard let transport else { finish(archive: nil, error: "相机不可用"); return }
        guard transport.exposureDiagnosticCanStart() else {
            finish(archive: nil, error: "请先停止录制，并等待相机就绪。"); return
        }
        let saved = SavedState(grade: transport.exposureDiagnosticGrade(),
                                 exposure: transport.exposureDiagnosticExposure(),
                                 preferences: transport.exposureDiagnosticPreferences(),
                                 lens: transport.exposureDiagnosticLens())
        let lensPosition = await transport.exposureDiagnosticLensPosition()
        let runID = UUID()
        let workFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("exposure_diag_\(runID.uuidString)", isDirectory: true)
        var records: [GroupRecord] = []
        let gitCommit = Bundle.main.object(forInfoDictionaryKey: "GitCommitHash") as? String ?? "unknown"
        var report = ExposureDiagReport(runID: runID, gitCommit: gitCommit, startedAt: Date(),
                                        finishedAt: nil, groups: [], comparisons: [:])
        defer {
            Task { await transport.exposureDiagnosticRestore(saved: saved) }
            transport.exposureDiagnosticDetachDiagnosticSamples()
        }
        do {
            try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: true)
            try await transport.exposureDiagnosticPrepare(lensPosition: lensPosition)
            let groups = diagnosticGroups()
            let totalSeconds = Double(groups.count) * 4.5
            var elapsedGroups = 0
            for (index, spec) in groups.enumerated() {
                try Task.checkCancellation()
                if cancelRequested { throw CancellationError() }
                currentSamples = []
                let groupStart = ProcessInfo.processInfo.systemUptime
                publishProgress(step: index + 1, title: spec.title, detail: "正在配置 \(spec.id)…",
                    progress: Double(index) / 6.0, remaining: max(1, Int(ceil(totalSeconds - Double(index) * 4.5))))
                try await transport.exposureDiagnosticApply(spec: spec, n1: n1Hardware, n4: n4Hardware)
                if spec.id == "N1" {
                    n1Hardware = await transport.exposureDiagnosticHardwareSnapshot()
                }
                let converged = try await waitConvergence(spec: spec, startedAt: groupStart)
                if spec.waitAWB {
                    try await Task.sleep(for: .milliseconds(400))
                    n4Hardware = await transport.exposureDiagnosticHardwareSnapshot()
                }
                let motionPeak = await transport.exposureDiagnosticMotionPeak(since: groupStart)
                let dropped = await transport.exposureDiagnosticDroppedFrames()
                let movie = try await transport.exposureDiagnosticRecord(seconds: 1.5, directory: workFolder, name: spec.id)
                let hw = await transport.exposureDiagnosticHardwareSnapshot(droppedFrames: dropped)
                let softToe = await transport.exposureDiagnosticSoftToeF()
                let grade = transport.exposureDiagnosticGrade()
                records.append(GroupRecord(id: spec.id, title: spec.title, converged: converged, movieFile: movie.lastPathComponent,
                    hardware: hw, motionPeakRotation: motionPeak, droppedFrames: dropped,
                    lutBaseID: grade.baseID, lutLookID: grade.lookID, lutBaseStrength: grade.baseStrength,
                    lutLookStrength: grade.lookStrength, softToeF: softToe, frameSamples: currentSamples))
                elapsedGroups += 1
                publishProgress(step: index + 1, title: spec.title, detail: "已完成 \(spec.id)",
                    progress: Double(elapsedGroups) / 6.0,
                    remaining: max(0, Int(ceil(totalSeconds - Double(elapsedGroups) * 4.5))))
            }
            report.groups = records
            report.comparisons = buildComparisons(records)
            report.finishedAt = Date()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let reportURL = workFolder.appendingPathComponent("exposure_diag_report.json")
            try await M4QuickFiles.write(encoder.encode(report), to: reportURL)
            let zip = workFolder.deletingLastPathComponent().appendingPathComponent("exposure_diag_\(runID.uuidString).zip")
            let archive = try await M4QuickFiles.archive(directory: workFolder, to: zip)
            finish(archive: archive, error: nil)
        } catch is CancellationError {
            finish(archive: nil, error: cancelRequested ? "已取消" : "已中断")
        } catch {
            finish(archive: nil, error: error.localizedDescription)
        }
    }

    private func diagnosticGroups() -> [GroupSpec] {
        [
            GroupSpec(id: "N1", title: "标准原色 · 原生 AE/WB", lumix: false, nativeAE: true, nativeWB: true,
                      lockAE: nil, lockWB: nil, fps: 60, effectsOn: false, waitAWB: false),
            GroupSpec(id: "N2", title: "松下标准 · 锁 N1 曝光/白平衡", lumix: true, nativeAE: false, nativeWB: false,
                      lockAE: nil, lockWB: nil, fps: 60, effectsOn: false, waitAWB: false),
            GroupSpec(id: "N3", title: "松下标准 · 自研 AE", lumix: true, nativeAE: false, nativeWB: false,
                      lockAE: nil, lockWB: nil, fps: 60, effectsOn: false, waitAWB: false),
            GroupSpec(id: "N4", title: "松下标准 · 自研 AE/AWB", lumix: true, nativeAE: false, nativeWB: false,
                      lockAE: nil, lockWB: nil, fps: 60, effectsOn: false, waitAWB: true),
            GroupSpec(id: "N5", title: "松下标准 · 锁 N4 · 特效开", lumix: true, nativeAE: false, nativeWB: false,
                      lockAE: nil, lockWB: nil, fps: 60, effectsOn: true, waitAWB: false),
            GroupSpec(id: "N6", title: "松下标准 · 自研 AE/AWB · 30fps", lumix: true, nativeAE: false, nativeWB: false,
                      lockAE: nil, lockWB: nil, fps: 30, effectsOn: false, waitAWB: false)
        ]
    }

    private func waitConvergence(spec: GroupSpec, startedAt: Double) async throws -> Bool {
        let timeout = 6.0
        var stableSince: Double?
        var lastProduct: Double?
        while ProcessInfo.processInfo.systemUptime - startedAt < timeout {
            try Task.checkCancellation()
            if let product = currentSamples.last?.actualExposureProduct, product.isFinite {
                if let last = lastProduct, abs(log2(max(product, 1e-12) / max(last, 1e-12))) < 0.03 {
                    stableSince = stableSince ?? ProcessInfo.processInfo.systemUptime
                    if let stableSince, ProcessInfo.processInfo.systemUptime - stableSince > 0.45 { return true }
                } else {
                    stableSince = nil
                }
                lastProduct = product
            }
            try await Task.sleep(for: .milliseconds(80))
        }
        return false
    }

    private func buildComparisons(_ groups: [GroupRecord]) -> [String: String] {
        func summary(_ a: GroupRecord?, _ b: GroupRecord?) -> String {
            guard let a, let b else { return "missing group" }
            let aEV = a.frameSamples.last?.targetExposureProduct ?? 0
            let bEV = b.frameSamples.last?.targetExposureProduct ?? 0
            let delta = log2(max(bEV, 1e-12) / max(aEV, 1e-12))
            return String(format: "ΔEV %.3f · converged %@ vs %@", delta, a.converged ? "yes" : "no", b.converged ? "yes" : "no")
        }
        let keyed = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        return [
            "N1_vs_N2": summary(keyed["N1"], keyed["N2"]),
            "N2_vs_N3": summary(keyed["N2"], keyed["N3"]),
            "N3_vs_N4": summary(keyed["N3"], keyed["N4"]),
            "N4_vs_N5": summary(keyed["N4"], keyed["N5"]),
            "N4_vs_N6": summary(keyed["N4"], keyed["N6"])
        ]
    }

    func appendSample(_ sample: AEDiagnosticFrameSample) { currentSamples.append(sample) }
}
#endif