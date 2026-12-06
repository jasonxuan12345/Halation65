import Foundation

// Immutable per-session controls. Used only by the explicit diagnostic runner.
struct MediaDiagnosticConfiguration: Codable, Equatable {
    var id = "baseline"
    var seconds: Double = 30
    var poolCapacity = 6
    var ledgerCapacity = 6
    var useVTSourcePool = false
    var bitRate = 90_000_000
    var dataRateLimits = true
    var oneSecondGOP = true
    var initialSpeed: Bool? = false
    var requestIDROnce = false
    var releaseRendererEarly = false
    var auditEveryFrame = true
    var repeatAttachments = true
    var cacheFlushInterval = 60
    var withAudio = true
    var fragmented = true
    var bits = 10
    var seriousPreview = false
    var traceFrames = true
    static var enabled: Bool {
        #if DEBUG || M4_VALIDATION
        return true
        #else
        return false
        #endif
    }
    static let plan: [Self] = {
        let base = Self()
        func variant(_ id: String, _ seconds: Double = 30, _ change: (inout Self) -> Void) -> Self {
            var c = base; c.id = id; c.seconds = seconds; change(&c); return c
        }
        return [base,
            variant("uninstrumented_baseline", 30) { $0.traceFrames = false },
            variant("pool8_only", 30) { $0.poolCapacity = 8 },
            variant("ledger10_only", 30) { $0.ledgerCapacity = 10 },
            variant("pool8_ledger8", 60) { $0.poolCapacity = 8; $0.ledgerCapacity = 8 },
            variant("pool10_ledger10", 60) { $0.poolCapacity = 10; $0.ledgerCapacity = 10 },
            variant("vt_pool6", 30) { $0.useVTSourcePool = true },
            variant("vt_pool8_ledger8", 60) { $0.useVTSourcePool = true; $0.poolCapacity = 8; $0.ledgerCapacity = 8 },
            variant("bitrate60_only") { $0.bitRate = 60_000_000 },
            variant("no_data_rate_limits") { $0.dataRateLimits = false },
            variant("default_gop") { $0.oneSecondGOP = false },
            variant("default_speed_property") { $0.initialSpeed = nil },
            variant("speed_true") { $0.initialSpeed = true },
            variant("single_idr_request") { $0.requestIDROnce = true },
            variant("release_renderer_early") { $0.releaseRendererEarly = true },
            variant("no_frame_dictionary_audit") { $0.auditEveryFrame = false },
            variant("attachments_once") { $0.repeatAttachments = false },
            variant("no_render_texture_cache_flush") { $0.cacheFlushInterval = 0 },
            variant("audio_off") { $0.withAudio = false },
            variant("unfragmented_writer") { $0.fragmented = false },
            variant("8bit_output") { $0.bits = 8 },
            variant("serious_preview") { $0.seriousPreview = true },
            variant("m2_like_combined", 60) {
                $0.useVTSourcePool = true; $0.poolCapacity = 8; $0.ledgerCapacity = 8
                $0.bitRate = 60_000_000; $0.dataRateLimits = false; $0.oneSecondGOP = false
                $0.initialSpeed = nil; $0.requestIDROnce = true; $0.withAudio = false; $0.fragmented = false
                $0.releaseRendererEarly = true; $0.auditEveryFrame = false; $0.repeatAttachments = false
            },
            variant("baseline_repeat", 30) { _ in }
        ]
    }()
    static var estimatedMovieBytes: Int64 {
        Int64(plan.reduce(0.0) { $0 + $1.seconds * Double($1.bitRate) / 8 * 1.35 })
    }
}

struct MediaLatencySummary: Codable {
    let count: Int
    let p50MS: Double
    let p95MS: Double
    let maxMS: Double
    init(_ values: [Double]) {
        let a = values.filter { $0.isFinite && $0 >= 0 }.sorted()
        count = a.count
        p50MS = a.isEmpty ? 0 : a[min(a.count - 1, Int(ceil(Double(a.count) * 0.50)) - 1)]
        p95MS = a.isEmpty ? 0 : a[min(a.count - 1, Int(ceil(Double(a.count) * 0.95)) - 1)]
        maxMS = a.last ?? 0
    }
}

struct MediaFrameDiagnostic: Codable {
    let token: UInt64
    let surfaceID: UInt32
    let acquireNS: UInt64
    var gpuCompleteNS: UInt64?
    var encodeEnterNS: UInt64?
    var encodeCallStartNS: UInt64?
    var encodeReturnNS: UInt64?
    var outputNS: UInt64?
    var rendererReleaseNS: UInt64?
    var writerEnqueueNS: UInt64?
    var writerStartNS: UInt64?
    var writerEndNS: UInt64?
    var pts: Double?
    var requestedIDR: Bool?
    var outputIDR: Bool?
    var outputStatus: Int32?
    var submitStatus: Int32?
}

struct MediaDiagnosticCheckpoint: Codable {
    let uptimeNS: UInt64
    let acquired: Int
    let outputs: Int
    let drops: [String: Int]
    let gpuInFlightHighWaterMark: Int
    let writerPendingHighWaterMark: Int
    let footprintBytes: UInt64
    let actualThermalState: Int
}

// Preallocated, bounded traces; no per-frame file I/O or formatted strings.
final class MediaDiagnosticRecorder: @unchecked Sendable {
    static let maximumFrames = 12_000
    let frameTracingEnabled: Bool
    private let lock = NSLock()
    private var frames: [MediaFrameDiagnostic] = []
    private var surfaceTokens: [UInt32: UInt64] = [:]
    private var drops: [String: Int] = [:]
    private var properties: [String: String] = [:]
    private var outputs = 0, gpuInFlight = 0, gpuPeak = 0, writerPeak = 0, overflow = 0
    private var flushMS: [Double] = []
    init(captureFrames: Bool = true) {
        frameTracingEnabled = captureFrames
        if captureFrames { frames.reserveCapacity(Self.maximumFrames); flushMS.reserveCapacity(Self.maximumFrames) }
    }
    static var now: UInt64 { DispatchTime.now().uptimeNanoseconds }
    func acquired(surface: UInt32) {
        guard frameTracingEnabled else { return }
        lock.lock(); defer { lock.unlock() }
        guard frames.count < Self.maximumFrames else { overflow += 1; surfaceTokens.removeValue(forKey: surface); return }
        let token = UInt64(frames.count + 1)
        frames.append(MediaFrameDiagnostic(token: token, surfaceID: surface, acquireNS: Self.now))
        surfaceTokens[surface] = token; gpuInFlight += 1; gpuPeak = max(gpuPeak, gpuInFlight)
    }
    func token(surface: UInt32) -> UInt64? {
        guard frameTracingEnabled else { return nil }
        lock.lock(); defer { lock.unlock() }; return surfaceTokens[surface]
    }
    func mark(_ token: UInt64?, _ action: (inout MediaFrameDiagnostic) -> Void) {
        guard let token else { return }
        lock.lock(); defer { lock.unlock() }
        guard token > 0, token <= UInt64(frames.count) else { return }
        action(&frames[Int(token - 1)])
    }
    func gpuCompleted(_ token: UInt64?) {
        guard frameTracingEnabled else { return }
        mark(token) { $0.gpuCompleteNS = Self.now }
        lock.lock(); gpuInFlight = max(0, gpuInFlight - 1); lock.unlock()
    }
    func dropped(_ reason: String, writerPending: Int = 0) {
        lock.lock(); drops[reason, default: 0] += 1; writerPeak = max(writerPeak, writerPending); lock.unlock()
    }
    func output(_ token: UInt64?, status: Int32, idr: Bool?) {
        guard frameTracingEnabled else { return }
        mark(token) { $0.outputNS = Self.now; $0.outputStatus = status; $0.outputIDR = idr }
        lock.lock(); outputs += status == 0 ? 1 : 0; lock.unlock()
    }
    func writerPending(_ count: Int) { guard frameTracingEnabled else { return }; lock.lock(); writerPeak = max(writerPeak, count); lock.unlock() }
    func property(_ name: String, _ value: String) { lock.lock(); properties[name] = value; lock.unlock() }
    func cacheFlushed(ms: Double) { guard frameTracingEnabled else { return }; lock.lock(); if flushMS.count < Self.maximumFrames { flushMS.append(ms) }; lock.unlock() }
    func checkpoint(footprint: UInt64, thermal: Int = 0) -> MediaDiagnosticCheckpoint {
        lock.lock(); defer { lock.unlock() }
        return MediaDiagnosticCheckpoint(uptimeNS: Self.now, acquired: frames.count, outputs: outputs, drops: drops,
            gpuInFlightHighWaterMark: gpuPeak, writerPendingHighWaterMark: writerPeak, footprintBytes: footprint, actualThermalState: thermal)
    }
    struct Snapshot: Codable {
        let frameTracingEnabled: Bool
        let frames: [MediaFrameDiagnostic]
        let drops: [String: Int]
        let properties: [String: String]
        let traceOverflow: Int
        let gpuInFlightHighWaterMark: Int
        let writerPendingHighWaterMark: Int
        let latency: [String: MediaLatencySummary]
    }
    func snapshot() -> Snapshot {
        lock.lock()
        let saved = frames, reasons = drops, props = properties, excess = overflow, gp = gpuPeak, wp = writerPeak, flush = flushMS
        lock.unlock()
        func interval(_ a: UInt64?, _ b: UInt64?) -> Double? {
            guard let a, let b, b >= a else { return nil }; return Double(b - a) / 1_000_000
        }
        return Snapshot(frameTracingEnabled: frameTracingEnabled, frames: saved, drops: reasons, properties: props, traceOverflow: excess,
            gpuInFlightHighWaterMark: gp, writerPendingHighWaterMark: wp, latency: [
                "acquireToGPU": MediaLatencySummary(saved.compactMap { interval($0.acquireNS, $0.gpuCompleteNS) }),
                "encodeQueueWait": MediaLatencySummary(saved.compactMap { interval($0.gpuCompleteNS, $0.encodeEnterNS) }),
                "encodeSynchronousCall": MediaLatencySummary(saved.compactMap { interval($0.encodeCallStartNS, $0.encodeReturnNS) }),
                "VTCallbackResidence": MediaLatencySummary(saved.compactMap { interval($0.encodeCallStartNS, $0.outputNS) }),
                "acquireToOutput": MediaLatencySummary(saved.compactMap { interval($0.acquireNS, $0.outputNS) }),
                "rendererPostGPUHold": MediaLatencySummary(saved.compactMap { interval($0.gpuCompleteNS, $0.rendererReleaseNS) }),
                "writerQueueWait": MediaLatencySummary(saved.compactMap { interval($0.writerEnqueueNS, $0.writerStartNS) }),
                "writerAppend": MediaLatencySummary(saved.compactMap { interval($0.writerStartNS, $0.writerEndNS) }),
                "textureCacheFlush": MediaLatencySummary(flush)
            ])
    }
}

// A serious hint is latched only for the current clip. New nominal clips keep
// the encoder default; unsuccessful early delivery can be retried.
struct RecordingEncodingSpeedPolicy {
    private var recordingID: UUID?
    private var applied = false
    private var pending = false
    mutating func claim(recordingID: UUID?, serious: Bool) -> UUID? {
        if self.recordingID != recordingID { self.recordingID = recordingID; applied = false; pending = false }
        guard let recordingID, serious, !applied, !pending else { return nil }
        pending = true; return recordingID
    }
    mutating func complete(recordingID: UUID, delivered: Bool) {
        guard self.recordingID == recordingID else { return }
        pending = false; applied = delivered
    }
}

enum MediaThroughputGate {
    static func passed(frames: UInt64, span: Double, fps: Int, maxGap: Double,
                       preDrops: UInt64, lateDrops: UInt64) -> Bool {
        guard frames > 1, span.isFinite, span > 0, maxGap.isFinite, maxGap > 0, fps > 0 else { return false }
        return preDrops == 0 && lateDrops == 0 && maxGap <= 1.5 / Double(fps) &&
            abs(Double(frames) / span - Double(fps)) <= max(0.5, Double(fps) * 0.01)
    }
}
