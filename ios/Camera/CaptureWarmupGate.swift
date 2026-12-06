import Foundation

struct CaptureWarmupObservation: Codable {
    let uptime: Double
    let configuration: Int
    let running: Bool
    let captureFrames: Int
    let previewFrames: Int
    let lastVideoPTS: Double?
    let iso: Double?
    let exposureSeconds: Double?
    let adjustingExposure: Bool
    let adjustingWhiteBalance: Bool
}

// Prepare while still in PREVIEW. Never trim, rebase or replace a recorded IDR.
// A dark but steady scene is valid: no absolute image brightness threshold.
struct CaptureWarmupGate {
    static let minimumSeconds = 0.5
    static let stableSeconds = 0.25
    private var first: CaptureWarmupObservation?
    private var previous: CaptureWarmupObservation?
    private var stableSince: Double?
    private var anchorEV: Double?

    mutating func observe(_ value: CaptureWarmupObservation) -> Bool {
        if first == nil || first?.configuration != value.configuration {
            first = value; previous = nil; stableSince = nil; anchorEV = nil
        }
        defer { previous = value }
        guard let first, let previous, value.running, value.uptime > previous.uptime,
              value.captureFrames > previous.captureFrames, value.previewFrames > previous.previewFrames,
              let pts = value.lastVideoPTS, let oldPTS = previous.lastVideoPTS, pts > oldPTS,
              let iso = value.iso, let exposure = value.exposureSeconds,
              iso.isFinite, exposure.isFinite, iso > 0, exposure > 0,
              !value.adjustingExposure, !value.adjustingWhiteBalance else {
            stableSince = nil; anchorEV = nil; return false
        }
        let ev = log2(iso * exposure)
        if !ev.isFinite { stableSince = nil; anchorEV = nil; return false }
        if anchorEV == nil || abs(ev - anchorEV!) > 0.03 {
            anchorEV = ev; stableSince = value.uptime
        }
        return value.uptime - first.uptime >= Self.minimumSeconds &&
            value.captureFrames - first.captureFrames >= 12 && value.previewFrames - first.previewFrames >= 6 &&
            value.uptime - (stableSince ?? value.uptime) >= Self.stableSeconds
    }
}
