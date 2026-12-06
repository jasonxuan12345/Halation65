import AVFoundation
import Metal

// Step 2's GPU/VT handoff with a diagnostic passthrough writer. The production
// recorder, audio, background budget, fragments and recovery belong to Step 4.
final class M3VideoRenderHandoff: @unchecked Sendable {
    struct AudioSnapshot: Codable {
        var appendedFrames = 0
        var discardedEarlyPackets = 0
        var prerollEvictedPackets = 0
        var prerollPeakBytes = 0
        var trimmedPackets = 0
        var trimOffsetSeconds: Double?
        var firstAudioOffsetSeconds: Double?
    }
    struct Snapshot: Codable {
        let movie: String
        let bitDepth: Int
        let chroma: String
        let orientation: RecordingOrientation
        let transform: [Double]
        let preEncodeDroppedFrames: UInt64
        let gpuScheduled: UInt64
        let gpuFailed: UInt64
        let vtSubmitted: UInt64
        let encoded: UInt64
        let appended: UInt64
        let identityViolations: UInt64
        let idrPreservedOnGPUFailure: UInt64
        let pendingWriter: UInt32
        let firstIDRConfirmed: Bool
        let formatAttachments: [String: String]
        let writerResult: String
        let errors: [String]
        var audio: AudioSnapshot? = nil
        var passed: Bool {
            encoded > 0 && encoded == appended && vtSubmitted == encoded &&
                gpuScheduled == vtSubmitted + gpuFailed && identityViolations == 0 &&
                pendingWriter == 0 && firstIDRConfirmed && writerResult == "COMPLETED" && errors.isEmpty
        }
    }
    let pool: BoundedIOSurfaceBufferPool
    let outputChromaLeft: Bool
    let inFlightRecordGpuGroup = DispatchGroup()
    private let sink: VTPrewarmEncoderSink
    private final class GateOwner {
        let pointer: OpaquePointer
        init() throws {
            guard let p=H65RecordingGateCreate() else { throw MediaEncoderError.invalidFrame }
            pointer=p
        }
        deinit { H65RecordingGateDestroy(pointer) }
    }
    private let gateOwner: GateOwner
    private var gate: OpaquePointer { gateOwner.pointer }
    private let writerQueue = DispatchQueue(label: "com.halation65.m3.step2.writer")
    private let movie: M3MovieProbeBridge
    private let url: URL
    private let orientation: RecordingOrientation
    private let lock = NSLock()
    private var errors: [String] = []
    private var attachments: [String: String] = [:]
    private var firstIDR = false
    private var simulateGPUFailure = false
    private let audioEnabled: Bool
    private var audioSnapshot = AudioSnapshot() // writer queue only
    private var firstVideoPTS: CMTime?
    private var audioPreroll: [CMSampleBuffer] = []
    private var audioPrerollBytes = 0
    // Reserve bounded admission before dispatch, so writer stalls cannot grow
    // unbounded retained PCM/closures outside the <100KiB preroll itself.
    private var audioPending = 0 // lock
    private var audioClosed = false // writer queue

    init(profile: VideoEncodingProfile, chroma: VideoChromaLocation, url: URL,
         orientation: RecordingOrientation, injectFirstGPUFailure: Bool = false,
         audioSettings: [String: Any]? = nil) throws {
        gateOwner = try GateOwner()
        self.url = url; self.orientation = orientation
        audioEnabled = audioSettings != nil
        outputChromaLeft = chroma == .left
        // All creation/prewarm is done by a worker, never on the main thread.
        pool = try BoundedIOSurfaceBufferPool(profile: profile, chromaLocation: chroma)
        sink = VTPrewarmEncoderSink(chromaLocation: chroma)
        let m = orientation.matrix()
        movie = try M3MovieProbeBridge(url: url, transform: CGAffineTransform(
            a:m[0],b:m[1],c:m[2],d:m[3],tx:m[4],ty:m[5]), audioSettings: audioSettings)
        simulateGPUFailure = injectFirstGPUFailure
        sink.onEncodedSampleBuffer = { [weak self] sample, idr in self?.received(sample, idr: idr) }
        sink.onEncodingError = { [weak self] error in self?.fail(error) }
        try sink.encodeDispatchQueue.sync { try sink.prewarm(profile: profile) }
    }
    func block() { H65RecordingGateBlock(gate) }
    func simulateWriterPending(_ value: Int32) { H65RecordingGateSimulatePending(gate, value) }
    private func count(_ index: UInt32) { H65RecordingGateCount(gate, index) }
    private func fail(_ error: Error) {
        block(); lock.lock(); defer { lock.unlock() }
        if errors.count < 20 { errors.append(String(describing:error)) }
    }
    func acquire(_ mapper: MetalPipelineBridge) throws -> MappedCameraFrame? {
        guard H65RecordingGateMayEncode(gate) else { count(0); return nil }
        guard let buffer = try pool.acquire() else { count(0); return nil }
        return try mapper.mapRecording(buffer, leftChroma: outputChromaLeft)
    }
    // Call only once all command encoders have succeeded, immediately before
    // commit. This avoids leaking group entries through render-abort branches.
    func gpuWillCommit() { count(1); inFlightRecordGpuGroup.enter() }
    func gpuCompleted(_ frame: MappedCameraFrame, pts: CMTime, duration: CMTime, success: Bool) {
        lock.lock()
        let injected = simulateGPUFailure
        simulateGPUFailure = false
        lock.unlock()
        guard success && !injected else {
            count(2)
            if injected && H65RecordingGateForceIDR(gate) { count(7) }
            if !success { fail(NSError(domain:"M3.Step2.GPU",code:1)) }
            inFlightRecordGpuGroup.leave()
            return
        }
        sink.encodeDispatchQueue.async {
            defer { self.inFlightRecordGpuGroup.leave() }
            do {
                let mapped = frame.buildAuditDictionary()
                if (mapped["ioSurfaceID"] as? NSNumber)?.uint32Value != frame.ioSurfaceID || !frame.hasIOSurface {
                    self.count(6); throw MediaEncoderError.invalidFrame
                }
                self.count(3)
                try self.sink.encode(pixelBuffer: frame.pixelBuffer, pts: pts,
                    duration: duration.isNumeric && CMTimeCompare(duration,.zero)>0 ? duration :
                        CMTime(value:1,timescale:Int32(self.pool.profile.dimensions.fps)),
                    forceKeyFrame: H65RecordingGateForceIDR(self.gate))
            } catch { self.fail(error) }
        }
    }
    private func received(_ sample: CMSampleBuffer, idr: Bool) {
        count(4)
        if idr {
            H65RecordingGateReceivedIDR(gate)
            lock.lock(); firstIDR = true
            if let format = CMSampleBufferGetFormatDescription(sample) {
                for key in [kCMFormatDescriptionExtension_ColorPrimaries,
                            kCMFormatDescriptionExtension_TransferFunction,kCMFormatDescriptionExtension_YCbCrMatrix,
                            kCVImageBufferChromaLocationTopFieldKey,kCVImageBufferChromaLocationBottomFieldKey] {
                    attachments[key as String] = CMFormatDescriptionGetExtension(format, extensionKey:key).map { String(describing:$0) } ?? "absent"
                }
            }
            lock.unlock()
        }
        guard H65RecordingGateReserveWriter(gate) else {
            fail(NSError(domain:"M3.Step2.WriterOverflow",code:30)); return
        }
        writerQueue.async {
            defer { H65RecordingGateReleaseWriter(self.gate) }
            do {
                try self.movie.append(sample, isIDR: idr); self.count(5)
                if self.firstVideoPTS == nil {
                    self.firstVideoPTS = CMSampleBufferGetPresentationTimeStamp(sample)
                    let pending = self.audioPreroll; self.audioPreroll = []; self.audioPrerollBytes = 0
                    for pcm in pending { try self.appendAlignedAudio(pcm) }
                }
            }
            catch { self.fail(error) }
        }
    }
    func receiveAudio(_ sample: CMSampleBuffer) {
        guard audioEnabled else { return }
        lock.lock()
        guard audioPending < 32 else {
            lock.unlock(); fail(NSError(domain: "M3.AudioWriterQueueOverflow", code: 32)); return
        }
        audioPending += 1; lock.unlock()
        writerQueue.async {
            defer { self.lock.lock(); self.audioPending -= 1; self.lock.unlock() }
            guard !self.audioClosed else { return }
            do {
                if self.firstVideoPTS != nil { try self.appendAlignedAudio(sample) }
                else {
                    let bytes = CMSampleBufferGetTotalSampleSize(sample)
                    // Leave strictly less than 100KiB, including one oversized packet.
                    guard bytes < 98_304 else { self.audioSnapshot.prerollEvictedPackets += 1; return }
                    while self.audioPrerollBytes + bytes >= 98_304, !self.audioPreroll.isEmpty {
                        self.audioPrerollBytes -= CMSampleBufferGetTotalSampleSize(self.audioPreroll.removeFirst())
                        self.audioSnapshot.prerollEvictedPackets += 1
                    }
                    self.audioPreroll.append(sample); self.audioPrerollBytes += bytes
                    self.audioSnapshot.prerollPeakBytes = max(self.audioSnapshot.prerollPeakBytes, self.audioPrerollBytes)
                }
            } catch { self.fail(error) }
        }
    }
    private func appendAlignedAudio(_ sample: CMSampleBuffer) throws {
        guard let start = firstVideoPTS else { return }
        guard let trimmed = try AudioCaptureTiming.trim(sample, firstVideoPTS: start) else {
            audioSnapshot.discardedEarlyPackets += 1; return
        }
        let offset = CMTimeGetSeconds(CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(trimmed), start))
        if audioSnapshot.firstAudioOffsetSeconds == nil { audioSnapshot.firstAudioOffsetSeconds = offset }
        if CMSampleBufferGetNumSamples(trimmed) != CMSampleBufferGetNumSamples(sample) {
            audioSnapshot.trimmedPackets += 1; audioSnapshot.trimOffsetSeconds = offset
        }
        try movie.appendAudio(trimmed)
        audioSnapshot.appendedFrames += CMSampleBufferGetNumSamples(trimmed)
    }
    // Caller first blocks admission and detaches through the capture/render
    // queue barrier. Group notification covers submission to VT, not just GPU.
    func finish() async -> Snapshot {
        block()
        return await withCheckedContinuation { c in
            inFlightRecordGpuGroup.notify(queue:sink.encodeDispatchQueue) {
                do { try self.sink.flushPendingFrames(until:.invalid) } catch { self.fail(error) }
                self.sink.invalidate()
                self.writerQueue.async {
                    self.audioClosed = true
                    self.audioPreroll = []; self.audioPrerollBytes = 0
                    self.movie.finish { result in
                        self.lock.lock()
                        let errors = self.errors, attachments = self.attachments, idr = self.firstIDR
                        self.lock.unlock()
                        func n(_ i: UInt32) -> UInt64 { H65RecordingGateReadCount(self.gate,i) }
                        c.resume(returning:Snapshot(movie:self.url.lastPathComponent,
                            bitDepth:self.pool.profile.is10Bit ? 10:8,chroma:self.outputChromaLeft ? "left":"center",
                            orientation:self.orientation,transform:self.orientation.matrix(),preEncodeDroppedFrames:n(0),
                            gpuScheduled:n(1),gpuFailed:n(2),vtSubmitted:n(3),encoded:n(4),appended:n(5),
                            identityViolations:n(6),idrPreservedOnGPUFailure:n(7),pendingWriter:H65RecordingGatePending(self.gate),
                            firstIDRConfirmed:idr,formatAttachments:attachments,writerResult:result["result"] as? String ?? "FAILED",
                            errors:errors,audio:self.audioEnabled ? self.audioSnapshot : nil))
                        self.pool.flushAfterRecordingStopped()
                    }
                }
            }
        }
    }
}
