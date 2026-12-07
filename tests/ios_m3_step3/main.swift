import Foundation
import AVFoundation
let report = try M3Step3AudioValidation.run()
let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(report), as: UTF8.self))
guard report.passed && report.cycles == 50 else { exit(1) }
print("PASS CoreMedia pool ownership/failure/fallback, native PCM capture, ceil trim, bounded SPSC, heartbeat, AAC layouts")

// Exercise the real platform AAC converter with the production settings and
// owned canonical PCM. Compilation alone cannot catch an unsupported bitrate.
let url = FileManager.default.temporaryDirectory.appendingPathComponent("m3-aac-\(UUID().uuidString).mov")
let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
let input = AVAssetWriterInput(mediaType: .audio, outputSettings: AudioCaptureTiming.aacSettings(rate: 48000, channels: 1))
input.expectsMediaDataInRealTime = true
guard writer.canAdd(input) else { fatalError("AAC input not supported") }
writer.add(input)
guard writer.startWriting() else { fatalError("AAC start: \(String(describing: writer.error))") }
writer.startSession(atSourceTime: CMTime(value: 10, timescale: 1))
let box = try AudioBlockPoolBox()
let tap = H65AudioCaptureTap(limiter: box.limiter, owner: Unmanaged.passRetained(box).toOpaque(),
    factory: audioPoolFactory, releaseOwner: audioPoolReleaseOwner)
let pcm = try M3Step3AudioValidation.makePCM()
for index in 0..<100 {
    tap.consumeSample(pcm)
    guard let owned = tap.copyNextSample() else { fatalError("AAC owned PCM missing: \(tap.statistics())") }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000),
        presentationTimeStamp: CMTime(value: 480000 + Int64(index)*480, timescale: 48000), decodeTimeStamp: .invalid)
    var adjusted: CMSampleBuffer?
    guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: owned,
        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &adjusted) == noErr,
        let adjusted else { fatalError("AAC fixture timing") }
    let deadline = Date().addingTimeInterval(2)
    while !input.isReadyForMoreMediaData && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
    guard input.isReadyForMoreMediaData, input.append(adjusted) else { fatalError("AAC append: \(String(describing: writer.error))") }
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
guard done.wait(timeout: .now() + 20) == .success, writer.status == .completed else {
    fatalError("AAC finish: \(String(describing: writer.error))")
}
print("PASS real AVAssetWriter AAC-LC mono 48kHz/160kbps, 48000 PCM frames, MOV bytes=\((try FileManager.default.attributesOfItem(atPath: url.path)[.size]) ?? 0), pool fallback=\(box.fallbackCount)")
try FileManager.default.removeItem(at: url)
