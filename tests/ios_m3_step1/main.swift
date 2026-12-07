import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    guard condition() else { fatalError("FAIL: \(message)") }
}
func checked(_ status: OSStatus) { check(status == noErr, "fixture status \(status)") }

let profile = VideoEncodingProfile.hevc8BitSDR_1_1_1(width: 320, height: 240, fps: 30)
let duration = CMTime(value: 1, timescale: 30)
var createdBuffer: CVPixelBuffer?
checked(CVPixelBufferCreate(nil, 320, 240, profile.pixelFormat,
    [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &createdBuffer))
let buffer = createdBuffer!
check(CVPixelBufferGetIOSurface(buffer) != nil, "real fixture IOSurface")

func sample(pts: CMTime) -> CMSampleBuffer {
    var format: CMVideoFormatDescription?
    checked(CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC,
        width: 320, height: 240, extensions: nil, formatDescriptionOut: &format))
    var block: CMBlockBuffer?
    checked(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 4,
        blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: 4, flags: 0, blockBufferOut: &block))
    var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: pts, decodeTimeStamp: pts)
    var size = 4
    var result: CMSampleBuffer?
    checked(CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format!,
        sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &result))
    return result!
}

enum FailureMode: CaseIterable { case synchronous, callbackDuringFlush, silentUntilFlush, droppedWithoutError }
final class FakeDriver: VideoCompressionSessionDriver {
    let mode: FailureMode
    let failHealthyEncode: Bool
    let unsupportedSpeed: Bool
    var invalidated = false
    var submissions: [(UnsafeMutableRawPointer, CMTime, Bool)] = []
    var callbacks: [VTCompressionOutputHandler] = []
    var bitRate = 0
    init(mode: FailureMode, failHealthyEncode: Bool = false, unsupportedSpeed: Bool = false) {
        self.mode = mode; self.failHealthyEncode = failHealthyEncode; self.unsupportedSpeed = unsupportedSpeed
    }
    func create(profile: VideoEncodingProfile) -> OSStatus { noErr }
    func setProperty(_ key: CFString, _ value: CFTypeRef) -> OSStatus {
        if invalidated { return kVTInvalidSessionErr }
        if key == kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality && unsupportedSpeed {
            return kVTPropertyNotSupportedErr
        }
        if key == kVTCompressionPropertyKey_AverageBitRate { bitRate = (value as! NSNumber).intValue }
        return noErr
    }
    func copyProperty(_ key: CFString) -> (OSStatus, CFTypeRef?) {
        if invalidated { return (kVTInvalidSessionErr, nil) }
        if key == kVTCompressionPropertyKey_AverageBitRate { return (noErr, NSNumber(value: bitRate)) }
        return (noErr, kCFBooleanTrue)
    }
    func prepare() -> OSStatus { noErr }
    func encode(_ buffer: CVPixelBuffer, pts: CMTime, duration: CMTime,
                keyFrame: Bool, output: @escaping VTCompressionOutputHandler) -> OSStatus {
        submissions.append((Unmanaged.passUnretained(buffer).toOpaque(), pts, keyFrame))
        if failHealthyEncode { return kVTInvalidSessionErr }
        if !invalidated { output(noErr, [], sample(pts: pts)); return noErr }
        switch mode {
        case .synchronous: return kVTInvalidSessionErr
        case .callbackDuringFlush: callbacks.append(output); return noErr
        case .silentUntilFlush: return noErr
        case .droppedWithoutError: output(noErr, .frameDropped, nil); return noErr
        }
    }
    func complete(until pts: CMTime) -> OSStatus {
        guard invalidated else { return noErr }
        if mode == .callbackDuringFlush {
            let pending = callbacks; callbacks.removeAll()
            // The encode queue remains occupied by CompleteFrames while VT's
            // worker returns a callback. Dispatching only a failure flag back
            // to the occupied queue cannot make the current flush see it.
            for output in pending {
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.global().async { output(kVTInvalidSessionErr, [], nil); done.signal() }
                check(done.wait(timeout: .now() + 3) == .success, "callback never synchronously locks encode queue")
            }
            return noErr // The callback is the ONLY invalid-session signal.
        }
        return kVTInvalidSessionErr
    }
    func invalidate() { invalidated = true }
}

for mode in FailureMode.allCases {
    let queue = DispatchQueue(label: "test.recovery.\(mode)")
    var drivers: [FakeDriver] = []
    let sink = VTPrewarmEncoderSink(queue: queue, sessionFactory: {
        let driver = FakeDriver(mode: mode); drivers.append(driver); return driver
    })
    var delivered: [(CMTime, Bool)] = [], errors: [Error] = []
    try queue.sync {
        sink.onEncodedSampleBuffer = { delivered.append((CMSampleBufferGetPresentationTimeStamp($0), $1)) }
        sink.onEncodingError = { errors.append($0) }
        try sink.prewarm(profile: profile)
        try sink.encode(pixelBuffer: buffer, pts: .zero, duration: duration, forceKeyFrame: false)
        try sink.flushPendingFrames(until: .invalid)
        check(delivered.count == 1 && sink.pendingFrameCount == 0, "first output releases its source")
        sink.invalidateSessionForValidation()
        try sink.encode(pixelBuffer: buffer, pts: duration, duration: duration, forceKeyFrame: false)
        try sink.flushPendingFrames(until: .invalid)
        check(sink.sessionGeneration == 2 && drivers.count == 2, "one rebuild for \(mode)")
        check(delivered.count == 2 && errors.isEmpty, "no lost recovery frame for \(mode)")
        check(CMTimeCompare(delivered[1].0, duration) == 0 && delivered[1].1, "original PTS and forced IDR")
        check(drivers[1].submissions.count == 1 && drivers[1].submissions[0].2, "exactly one IDR retry")
        check(drivers[1].submissions[0].0 == Unmanaged.passUnretained(buffer).toOpaque(), "same buffer, no pixel copy")
        check(sink.pendingFrameCount == 0, "no retained pool slot after recovery")
        check(sink.setPrioritizeEncodingSpeed(true), "thermal setter uses rebuilt session")
        check(sink.lastSpeedStatus == noErr && sink.lastBitRateStatus == noErr, "no stale -12903 in properties")
    }
    queue.sync {} // Stale repair blocks must not rebuild or deliver again.
    queue.sync {
        check(sink.sessionGeneration == 2 && delivered.count == 2 && errors.isEmpty, "stale callback ignored")
        sink.invalidate()
    }
}

// A second invalid session must fail within one retry, not recurse forever.
do {
    let queue = DispatchQueue(label: "test.retry.exhausted")
    var drivers: [FakeDriver] = []
    let sink = VTPrewarmEncoderSink(queue: queue, sessionFactory: {
        let driver = FakeDriver(mode: .synchronous, failHealthyEncode: !drivers.isEmpty)
        drivers.append(driver); return driver
    })
    queue.sync {
        do {
            try sink.prewarm(profile: profile)
            try sink.encode(pixelBuffer: buffer, pts: .zero, duration: duration, forceKeyFrame: false)
            sink.invalidateSessionForValidation()
            try sink.encode(pixelBuffer: buffer, pts: duration, duration: duration, forceKeyFrame: false)
            check(false, "second invalid must throw")
        } catch { check(drivers.count == 2, "retry bounded to one rebuild") }
        sink.invalidate()
        check(sink.pendingFrameCount == 0, "terminal failure releases retained source")
    }
}

// Healthy output must free leases immediately; waiting for the next encode to
// release them would deadlock once the independent pool's six slots are full.
do {
    let queue = DispatchQueue(label: "test.ownership")
    let sink = VTPrewarmEncoderSink(queue: queue, sessionFactory: { FakeDriver(mode: .synchronous) })
    try queue.sync {
        try sink.prewarm(profile: profile)
        for n in 0..<100 {
            try sink.encode(pixelBuffer: buffer, pts: CMTime(value: Int64(n), timescale: 30),
                duration: duration, forceKeyFrame: false)
            check(sink.pendingFrameCount == 0, "completed frame releases lease immediately")
        }
        sink.invalidate()
    }
}

// Ledger capacity and stale callbacks are independently checked with ordinary
// reference-counted frames, including the lifetime after callbacks complete.
final class OwnedFrame {}
do {
    let ledger = EncoderSubmissionLedger<OwnedFrame>()
    weak var weakFrame: OwnedFrame?
    var tickets: [EncoderSubmissionLedger<OwnedFrame>.Ticket] = []
    for _ in 0..<6 {
        let frame = OwnedFrame(); weakFrame = frame
        tickets.append(ledger.register(frame, generation: 1, attempt: 0)!)
    }
    check(ledger.register(OwnedFrame(), generation: 1, attempt: 0) == nil, "hard six-entry bound")
    check(weakFrame != nil, "in-flight frame retained")
    ledger.finish(tickets.last!)
    check(weakFrame == nil, "successful completion releases frame")
    ledger.markInvalid(tickets.last!)
    check(!ledger.isInvalid(generation: 1), "finished ticket cannot invalidate session")
    ledger.markInvalid(tickets.first!)
    let replay = ledger.takePending(generation: 1)
    check(replay.count == 5 && replay.map { $0.0.id } == replay.map { $0.0.id }.sorted(), "pending order preserved")
    check(!ledger.finish(tickets.first!), "retired callback cannot duplicate output")
    check(ledger.count == 0, "all old tickets retired")
}

do {
    let queue = DispatchQueue(label: "test.speed.fallback")
    let driver = FakeDriver(mode: .synchronous, unsupportedSpeed: true)
    let sink = VTPrewarmEncoderSink(queue: queue, sessionFactory: { driver })
    try queue.sync {
        try sink.prewarm(profile: profile)
        check(!sink.setPrioritizeEncodingSpeed(true), "unsupported hint returns false")
        check(driver.bitRate == Int(Double(profile.baseBitRate) * 0.75), "thermal 0.75 bitrate fallback")
        check(sink.lastSpeedStatus == kVTPropertyNotSupportedErr && sink.lastBitRateStatus == noErr, "fallback status")
        let probe = sink.probePrioritizeEncodingSpeed(true)
        check(probe.passed && probe.observedBitRate == Int(Double(profile.baseBitRate) * 0.75), "live fallback readback")
        let restore = sink.probePrioritizeEncodingSpeed(false)
        check(restore.passed && restore.observedBitRate == profile.baseBitRate && restore.generation == probe.generation, "restore same live session")
        sink.invalidate()
        check(!sink.probePrioritizeEncodingSpeed(true).passed, "invalidated session cannot pass live probe")
    }
}
// Reuse the real fixture IOSurface with a driver that withholds all six
// callbacks, reproducing ledger exhaustion independently of pool allocation.
// Production must also handle delayed callbacks after render admission.
final class DeferredDriver: VideoCompressionSessionDriver {
    var pending: [(CMTime, VTCompressionOutputHandler)] = []
    var submissions = 0
    var bitRate = 0
    var propertyKeys: [String] = []
    func create(profile: VideoEncodingProfile) -> OSStatus { noErr }
    func setProperty(_ key: CFString, _ value: CFTypeRef) -> OSStatus {
        propertyKeys.append(key as String)
        if key == kVTCompressionPropertyKey_AverageBitRate { bitRate = (value as! NSNumber).intValue }
        return noErr
    }
    func copyProperty(_ key: CFString) -> (OSStatus, CFTypeRef?) {
        key == kVTCompressionPropertyKey_AverageBitRate ? (noErr, NSNumber(value: bitRate)) : (noErr, kCFBooleanTrue)
    }
    func prepare() -> OSStatus { noErr }
    func encode(_ buffer: CVPixelBuffer, pts: CMTime, duration: CMTime,
                keyFrame: Bool, output: @escaping VTCompressionOutputHandler) -> OSStatus {
        submissions += 1; pending.append((pts, output)); return noErr
    }
    func emitOne() {
        let (pts, output) = pending.removeFirst()
        output(noErr, [], sample(pts: pts))
    }
    func complete(until pts: CMTime) -> OSStatus {
        while !pending.isEmpty { emitOne() }; return noErr
    }
    func invalidate() { pending.removeAll() }
}
do {
    let queue = DispatchQueue(label: "test.live.backpressure")
    let driver = DeferredDriver()
    let sink = VTPrewarmEncoderSink(queue: queue, sessionFactory: { driver })
    var delivered: [CMTime] = [], errors: [Error] = []
    try queue.sync {
        sink.onEncodedSampleBuffer = { sample, _ in delivered.append(CMSampleBufferGetPresentationTimeStamp(sample)) }
        sink.onEncodingError = { errors.append($0) }
        try sink.prewarm(profile: profile)
        for round in 0..<100 {
            let offset = Int64(round * 10)
            for n in 0..<6 {
                let admitted = try sink.encodeIfReady(pixelBuffer: buffer, pts: CMTime(value: offset + Int64(n), timescale: 30),
                    duration: duration, forceKeyFrame: false)
                check(admitted, "six delayed submissions admitted")
            }
            check(sink.pendingFrameCount == 6 && !sink.canAcceptFrame, "full ledger visible before GPU")
            let calls = driver.submissions
            for n in 6..<9 {
                let admitted = try sink.encodeIfReady(pixelBuffer: buffer, pts: CMTime(value: offset + Int64(n), timescale: 30),
                    duration: duration, forceKeyFrame: true)
                check(!admitted, "capacity is a pre-VT drop, not recording failure")
            }
            check(driver.submissions == calls && errors.isEmpty, "no VT submit/error for raw admission drops")
            do {
                _ = try sink.encodeIfReady(pixelBuffer: buffer, pts: .invalid, duration: duration, forceKeyFrame: false)
                check(false, "backpressure must not hide bad timing")
            } catch { check(true, "bad timing still throws while full") }
            driver.emitOne()
            check(sink.canAcceptFrame, "one callback immediately restores admission")
            let resumed = try sink.encodeIfReady(pixelBuffer: buffer, pts: CMTime(value: offset + 9, timescale: 30),
                duration: duration, forceKeyFrame: false)
            check(resumed, "encoding resumes on original PTS")
            try sink.flushPendingFrames(until: .invalid)
            check(sink.pendingFrameCount == 0, "drain releases all admitted sources")
        }
        check(driver.submissions == 700 && delivered.count == 700 && sink.admissionDroppedFrames == 300,
            "100 sustained capacity/recovery cycles retain every submitted output")
        check(sink.pendingFrameHighWaterMark == 6, "hard ticket bound unchanged")
        check(CMTimeCompare(delivered[6], CMTime(value: 9, timescale: 30)) == 0, "raw drops leave real VFR gap")
        check(zip(delivered, delivered.dropFirst()).allSatisfy { CMTimeCompare($0.0, $0.1) < 0 }, "output PTS strictly increasing")
        check(errors.isEmpty, "no mediaError on saturation")
        sink.invalidate()
    }
}
print("M3 recovery PASS \(checks) checks: synchronous, callback-during-flush, flush-only, dropped-output, bounded retry, source ownership, stale callbacks, thermal fallback, 100 delayed-output saturation cycles")

// Production defaults must leave speed and rate-limit properties unset, while
// retaining the hard six-ticket bound and the serious-only bitrate fallback.
do {
    let queue = DispatchQueue(label: "test.production.default.properties")
    let driver = DeferredDriver()
    let compact = MediaDiagnosticRecorder(captureFrames: false)
    let sink = VTPrewarmEncoderSink(queue: queue, sessionFactory: { driver }, diagnostics: compact)
    try queue.sync {
        try sink.prewarm(profile: profile)
        check(driver.bitRate == profile.baseBitRate, "production full AverageBitRate retained")
        check(!driver.propertyKeys.contains(kVTCompressionPropertyKey_DataRateLimits as String), "production has no DataRateLimits setter")
        check(!driver.propertyKeys.contains(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String), "production initial speed is untouched")
        for i in 0..<6 {
            let accepted = try sink.encodeIfReady(pixelBuffer: buffer, pts: CMTime(value: Int64(i), timescale: 30), duration: duration, forceKeyFrame: false)
            check(accepted, "production six-ticket admission")
        }
        let rejected = try sink.encodeIfReady(pixelBuffer: buffer, pts: CMTime(value: 6, timescale: 30), duration: duration, forceKeyFrame: false)
        check(!rejected && sink.pendingFrameHighWaterMark == 6, "production does not expand capacity")
        try sink.flushPendingFrames(until: .invalid)
        check(sink.recoveryDiagnostics.filter { $0.hasPrefix("submit ") }.isEmpty, "production has no successful per-frame log")
        check(compact.snapshot().frames.isEmpty, "production has no full frame trace")
        check(sink.setPrioritizeEncodingSpeed(true), "serious explicitly enables speed")
        sink.setTargetBitRateScale(0.75)
        check(!driver.propertyKeys.contains(kVTCompressionPropertyKey_DataRateLimits as String), "bitrate scale also avoids hard rate limits")
        sink.invalidate(); driver.propertyKeys.removeAll()
        try sink.prewarm(profile: profile)
        check(!driver.propertyKeys.contains(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String), "new session resets serious latch to default")
        sink.invalidate()
    }
}
print("M4 production encoder defaults PASS \(checks) accumulated checks")

#if M4_VALIDATION
for capacity in [6,8,10] {
    let queue = DispatchQueue(label: "diagnostic.capacity.\(capacity)")
    let driver = DeferredDriver()
    var config = MediaDiagnosticConfiguration()
    config.ledgerCapacity = capacity; config.bitRate = 60_000_000
    config.dataRateLimits = false; config.oneSecondGOP = false; config.initialSpeed = nil
    let diagnostics = MediaDiagnosticRecorder()
    let sink = VTPrewarmEncoderSink(queue: queue, sessionFactory: { driver }, diagnosticConfiguration: config, diagnostics: diagnostics)
    try queue.sync {
        try sink.prewarm(profile: profile)
        check(driver.bitRate == 60_000_000, "diagnostic bitrate is applied")
        check(!driver.propertyKeys.contains(kVTCompressionPropertyKey_DataRateLimits as String), "rate limit omitted")
        check(!driver.propertyKeys.contains(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration as String), "GOP override omitted")
        check(!driver.propertyKeys.contains(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String), "speed override omitted")
        for i in 0..<capacity {
            diagnostics.acquired(surface: UInt32(i+1))
            let admitted = try sink.encodeIfReady(pixelBuffer: buffer, pts: CMTime(value: Int64(i), timescale: 30),
                duration: duration, forceKeyFrame: false, diagnosticToken: UInt64(i+1))
            check(admitted, "configured capacity admitted")
        }
        let rejected = try sink.encodeIfReady(pixelBuffer: buffer, pts: CMTime(value: Int64(capacity), timescale: 30), duration: duration, forceKeyFrame: false)
        check(!rejected && sink.pendingFrameCount == capacity, "configured capacity is a hard bound")
        try sink.flushPendingFrames(until: .invalid)
        check(sink.pendingFrameCount == 0, "configured ledger drains")
        check(diagnostics.snapshot().frames.filter { $0.outputNS != nil }.count == capacity, "all callbacks correlated")
        sink.invalidate()
    }
}
print("M4 configurable production sink PASS \(checks) accumulated checks")
#endif
