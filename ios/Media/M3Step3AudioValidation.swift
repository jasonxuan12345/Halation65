import AVFoundation

// Shared by native macOS CI and the phone harness. Real CoreMedia ownership,
// factory failures and asynchronous retained buffers, not a mock pool.
enum M3Step3AudioValidation {
    struct Report: Codable { var checks = 0; var cycles = 0; var failures: [String] = []; var passed: Bool { failures.isEmpty && checks > 0 } }
    static func run() throws -> Report {
        var report = Report()
        func check(_ value: Bool, _ name: String) {
            report.checks += 1; if !value { report.failures.append(name) }
        }
        let live = H65AudioLimiterLiveCount()
        for cycle in 0..<50 {
            try autoreleasepool {
                var box: AudioBlockPoolBox? = try AudioBlockPoolBox()
                weak var weakBox = box
                var blocks: [CMBlockBuffer] = []
                for _ in 0..<33 {
                    var block: CMBlockBuffer?; var pointer: UnsafeMutableRawPointer?
                    check(box!.makeBlock(bytes: 1920, block: &block, data: &pointer) == noErr && pointer != nil, "pool acquire")
                    if let block { blocks.append(block) }
                }
                check(box!.freeMask == 0 && box!.fallbackCount == 1, "32 slots + fallback")
                box = nil
                check(weakBox != nil, "CM buffers retain owner")
                blocks.removeAll()
                check(weakBox == nil, "FreeBlock releases owner")
                weakBox = nil
                let failed = try AudioBlockPoolBox(simulateCreationFailure: true)
                var block: CMBlockBuffer?; var pointer: UnsafeMutableRawPointer?
                check(failed.makeBlock(bytes: 1920, block: &block, data: &pointer) != noErr &&
                    failed.freeMask == UInt32.max, "creation failure rollback")
                let oversized = try AudioBlockPoolBox()
                check(oversized.makeBlock(bytes: 40_000, block: &block, data: &pointer) == noErr &&
                    oversized.fallbackCount == 1 && oversized.freeMask == UInt32.max, "oversized system payload")
            }
            check(H65AudioLimiterLiveCount() == live, "cycle \(cycle) no retained C owner")
            report.cycles += 1
        }
        try autoreleasepool {
            let pool = try AudioBlockPoolBox()
            var tap: H65AudioCaptureTap? = H65AudioCaptureTap(limiter: pool.limiter,
                owner: Unmanaged.passRetained(pool).toOpaque(), factory: audioPoolFactory, releaseOwner: audioPoolReleaseOwner)
            let input = try makePCM()
            var preroll = AudioPrerollQueue()
            for _ in 0..<200 { preroll.append(input) }
            check(preroll.bytes == 97_920 && preroll.peakBytes < 100*1024 && preroll.evictedPackets == 149,
                "preroll retains latest packets strictly below100KiB")
            check(preroll.takeAll().count == 51 && preroll.bytes == 0, "preroll drain returns all admitted packets")
            var initial = AudioStreamBasicDescription()
            check(!tap!.copyLatestASBD(&initial), "cold latestASBD nil")
            tap!.beginRecording(atUptimeNS: 10_000_000_000)
            check(!tap!.heartbeatExpired(atUptimeNS: 10_500_000_000), "heartbeat reset at start")
            check(tap!.heartbeatExpired(atUptimeNS: 11_500_000_001), "heartbeat threshold")
            tap!.beginRecording(atUptimeNS: 20_000_000_000)
            check(!tap!.heartbeatExpired(atUptimeNS: 20_500_000_000), "next recording resets stale heartbeat")
            tap!.endRecording()
            check(!tap!.heartbeatExpired(atUptimeNS: 99_000_000_000), "videoOnly watchdog disabled")
            tap!.consumeSample(input)
            check(tap!.copyLatestASBD(&initial) && initial.mSampleRate == 48000 && initial.mChannelsPerFrame == 1, "actual ASBD")
            var held = tap!.copyNextSample()
            check(held != nil, "native capture -> owned PCM: \(tap!.statistics())")
            if let sample = held {
                check(CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(sample), CMTime(value: 10, timescale: 1)) == 0, "original PTS")
                var memory: UnsafeMutablePointer<Int8>?
                _ = CMBlockBufferGetDataPointer(CMSampleBufferGetDataBuffer(sample)!, atOffset: 0,
                    lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &memory)
                check(memory!.withMemoryRebound(to: Float.self, capacity: 480) { $0[0] > 0.24 && $0[0] < 0.25 }, "+6dB canonical output")
                let start = CMTime(value: 10_001_005, timescale: 1_000_000)
                let trimmed = try AudioCaptureTiming.trim(sample, firstVideoPTS: start)
                check(trimmed != nil && CMSampleBufferGetNumSamples(trimmed!) == 431, "fractional ceil 49 samples")
                if let trimmed {
                    let offset = CMTimeGetSeconds(CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(trimmed), start))
                    check(offset >= 0 && offset < 0.001, "trim offset <1ms")
                }
                check(try AudioCaptureTiming.trim(sample, firstVideoPTS: CMTime(value: 1001, timescale: 100)) == nil, "whole early packet discarded")
                let exact = try AudioCaptureTiming.trim(sample, firstVideoPTS: CMTime(value: 10001, timescale: 1000))
                check(exact != nil && CMSampleBufferGetNumSamples(exact!) == 432, "exact boundary 48 samples")
            }
            tap!.setPad(true)
            tap!.consumeSample(input)
            if let pad = tap!.copyNextSample() {
                var memory: UnsafeMutablePointer<Int8>?
                _ = CMBlockBufferGetDataPointer(CMSampleBufferGetDataBuffer(pad)!, atOffset: 0,
                    lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &memory)
                check(memory!.withMemoryRebound(to: Float.self, capacity: 480) { $0[0] == 0.125 }, "PAD 0dB")
            } else { check(false, "PAD packet") }
            var original: UnsafeMutablePointer<Int8>?
            _ = CMBlockBufferGetDataPointer(CMSampleBufferGetDataBuffer(input)!, atOffset: 0,
                lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &original)
            check(original!.withMemoryRebound(to: Float.self, capacity: 480) { $0[0] == 0.125 && $0[479] == 0.125 }, "system PCM source untouched")
            for _ in 0..<33 { tap!.consumeSample(input) }
            check(tap!.statistics()["overflow"]?.intValue == 1, "SPSC bound 32")
            tap = nil // held PCM must remain valid after capture owner is destroyed
            check(held != nil && pool.freeMask != UInt32.max, "outstanding PCM survives tap teardown")
            held = nil
            check(pool.freeMask == UInt32.max, "all slots returned")
        }
        check(H65AudioLimiterLiveCount() == live, "tap destruction returns owner")
        for integer in [false, true] { for planar in [false, true] {
            try autoreleasepool {
                let pool = try AudioBlockPoolBox()
                let tap = H65AudioCaptureTap(limiter: pool.limiter, owner: Unmanaged.passRetained(pool).toOpaque(),
                    factory: audioPoolFactory, releaseOwner: audioPoolReleaseOwner)
                tap.setPad(true)
                let input = try makePCM(channels: 2, planar: planar, integer: integer)
                tap.consumeSample(input)
                if let sample = tap.copyNextSample() {
                    var pointer: UnsafeMutablePointer<Int8>?
                    _ = CMBlockBufferGetDataPointer(CMSampleBufferGetDataBuffer(sample)!, atOffset: 0,
                        lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &pointer)
                    check(pointer!.withMemoryRebound(to: Float.self, capacity: 960) {
                        $0[0] == 0.125 && $0[1] == -0.125 && $0[958] == 0.125 && $0[959] == -0.125
                    }, "native integer=\(integer) planar=\(planar) exact canonical output")
                } else { check(false, "native layout integer=\(integer) planar=\(planar): \(tap.statistics())") }
            }
        } }
        check(H65AudioLimiterLiveCount() == live, "all native layout owners returned")
        let mono = AudioCaptureTiming.aacSettings(rate: 48000, channels: 1)
        let stereo = AudioCaptureTiming.aacSettings(rate: 44100, channels: 2)
        check(mono[AVEncoderBitRateKey] as? Int == 160_000 && stereo[AVEncoderBitRateKey] as? Int == 320_000, "AAC dynamic bitrate")
        check((mono[AVChannelLayoutKey] as? Data)?.count == MemoryLayout<AudioChannelLayout>.size, "explicit channel layout")
        return report
    }

    static func makePCM(channels: Int = 1, planar: Bool = false, integer: Bool = false) throws -> CMSampleBuffer {
        let sampleBytes = integer ? 2 : 4
        let byteCount = 480 * channels * sampleBytes
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: (integer ? kAudioFormatFlagIsSignedInteger : kAudioFormatFlagIsFloat) | kAudioFormatFlagIsPacked |
                (planar ? kAudioFormatFlagIsNonInterleaved : 0),
            mBytesPerPacket: UInt32(sampleBytes * (planar ? 1 : channels)), mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(sampleBytes * (planar ? 1 : channels)), mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: UInt32(sampleBytes * 8), mReserved: 0)
        var format: CMAudioFormatDescription?; var block: CMBlockBuffer?; var result: CMSampleBuffer?
        var status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd,
            layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        guard status == noErr, let format else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: byteCount, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        var memory: UnsafeMutablePointer<Int8>?
        _ = CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &memory)
        for frame in 0..<480 { for ch in 0..<channels {
            let index = planar ? ch*480+frame : frame*channels+ch
            if integer { UnsafeMutableRawPointer(memory!).assumingMemoryBound(to: Int16.self)[index] = ch == 0 ? 4096 : -4096 }
            else { UnsafeMutableRawPointer(memory!).assumingMemoryBound(to: Float.self)[index] = ch == 0 ? 0.125 : -0.125 }
        } }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000),
            presentationTimeStamp: CMTime(value: 10, timescale: 1), decodeTimeStamp: .invalid)
        var size = sampleBytes * channels
        status = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 480, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &result)
        guard status == noErr, let result else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return result
    }
}
