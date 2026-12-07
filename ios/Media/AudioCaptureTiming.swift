import AVFoundation

enum AudioCaptureTiming {
    static func aacSettings(rate: Double, channels: Int) -> [String: Any] {
        let ch = max(1, min(2, channels))
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = ch == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        let data = withUnsafeBytes(of: &layout) { Data($0) }
        return [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: ch, AVEncoderBitRateKey: min(320_000, 160_000 * ch), AVChannelLayoutKey: data]
    }

    // Integer rational ceil avoids floating-point off-by-one at exact boundaries.
    static func trim(_ sample: CMSampleBuffer, firstVideoPTS: CMTime) throws -> CMSampleBuffer? {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isNumeric, firstVideoPTS.isNumeric,
              let format = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format),
              asbd.pointee.mSampleRate >= 8_000, asbd.pointee.mSampleRate <= 192_000 else {
            throw NSError(domain: "M3.AudioTiming", code: 1)
        }
        if CMTimeCompare(pts, firstVideoPTS) >= 0 { return sample }
        let rate = Int32(asbd.pointee.mSampleRate.rounded())
        let count = CMSampleBufferGetNumSamples(sample)
        let delta = CMTimeSubtract(firstVideoPTS, pts)
        let skip = CMTimeConvertScale(delta, timescale: rate, method: .roundAwayFromZero).value
        guard skip < Int64(count) else { return nil }
        var result: CMSampleBuffer?
        let status = CMSampleBufferCopySampleBufferForRange(allocator: kCFAllocatorDefault, sampleBuffer: sample,
            sampleRange: CFRange(location: Int(skip), length: count - Int(skip)), sampleBufferOut: &result)
        guard status == noErr, let result else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        let offset = CMTimeGetSeconds(CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(result), firstVideoPTS))
        guard offset >= 0, offset < 0.001 else { throw NSError(domain: "M3.AudioTrimCeil", code: 2) }
        return result
    }
}
