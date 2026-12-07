import Foundation

// Writer-queue telemetry. Constant space even for multi-hour recordings; no
// sample buffer or per-frame array is retained by the audit.
struct MediaTimingAudit: Codable {
    var videoFrames: UInt64 = 0
    var firstVideoPTS: Double?
    var lastVideoPTS: Double?
    var videoEndPTS: Double?
    var videoNonMonotonic: UInt64 = 0
    var maxVideoGapSeconds = 0.0
    var audioPackets: UInt64 = 0
    var audioFrames: UInt64 = 0
    var sampleRate: Double?
    var firstAudioPTS: Double?
    var audioEndPTS: Double?
    var audioDiscontinuities: UInt64 = 0
    var maxAudioContinuityErrorSeconds = 0.0
    var invalidTiming: UInt64 = 0

    var videoSpanSeconds: Double {
        guard let firstVideoPTS, let videoEndPTS else { return 0 }
        return videoEndPTS - firstVideoPTS
    }
    // This measures PCM timestamp/sample-count consistency, NOT optical/acoustic
    // phase drift. Only an independent test source can certify the latter.
    var audioSampleClockErrorSeconds: Double? {
        guard let firstAudioPTS, let audioEndPTS, let sampleRate else { return nil }
        return audioEndPTS - firstAudioPTS - Double(audioFrames) / sampleRate
    }
    mutating func video(pts: Double, duration: Double) {
        guard pts.isFinite, duration.isFinite, duration > 0 else { invalidTiming += 1; return }
        if let lastVideoPTS {
            if pts <= lastVideoPTS { videoNonMonotonic += 1 }
            maxVideoGapSeconds = max(maxVideoGapSeconds, pts - lastVideoPTS)
        } else { firstVideoPTS = pts }
        lastVideoPTS = pts; videoEndPTS = pts + duration; videoFrames += 1
    }
    mutating func audio(pts: Double, frames: Int, rate: Double) {
        guard pts.isFinite, frames > 0, rate.isFinite, rate >= 8_000, rate <= 192_000 else {
            invalidTiming += 1; return
        }
        if let sampleRate, sampleRate != rate { invalidTiming += 1 }
        if let audioEndPTS {
            let error = abs(pts - audioEndPTS)
            maxAudioContinuityErrorSeconds = max(maxAudioContinuityErrorSeconds, error)
            if error > 0.5 / rate + 1e-7 { audioDiscontinuities += 1 }
        } else { firstAudioPTS = pts; sampleRate = rate }
        audioEndPTS = pts + Double(frames) / rate
        audioFrames += UInt64(frames); audioPackets += 1
    }
}
