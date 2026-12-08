import AVFoundation
import Metal

// Step2 GPU/VT handoff plus Step3 diagnostic AAC. Production recorder state,
// background budget, fragments and recovery belong to Step4.
final class M3VideoRenderHandoff: @unchecked Sendable {
    // acquire() returns writable VIDEO-RANGE YCbCr (r8/rg8 or r16/rg16).
    // Pass1 has already finished the display-referred SDR RGB signal before
    // applying the 709 YCbCr matrix. VT consumes these codes, not linear light.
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
        var gopDiscarded: UInt64 = 0
        var timing: MediaTimingAudit? = nil
        var speedProbes: [VTPrewarmEncoderSink.SpeedProbe]? = nil
        var encoderAdmissionDroppedFrames: UInt64? = nil
        var encoderPendingHighWaterMark: Int? = nil
        var encoderDiagnostics: [String]? = nil
        var mediaDiagnostic: MediaDiagnosticRecorder.Snapshot? = nil
        var passed: Bool {
            encoded > 0 && encoded == appended + gopDiscarded && vtSubmitted == encoded &&
                gpuScheduled == vtSubmitted + gpuFailed + (encoderAdmissionDroppedFrames ?? 0) && identityViolations == 0 &&
                pendingWriter == 0 && firstIDRConfirmed && writerResult == "COMPLETED" && errors.isEmpty
        }
    }
    let pool: BoundedIOSurfaceBufferPool
    let diagnosticConfiguration: MediaDiagnosticConfiguration?
    let diagnostics: MediaDiagnosticRecorder?
    private var lastRequestedIDRGeneration: UInt64 = 0 // encode queue only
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
    private let mirrored: Bool
    private let lock = NSLock()
    private let callbackAdmission = NSLock()
    private var errors: [String] = []
    private var attachments: [String: String] = [:]
    private var firstIDR = false
    private var simulateGPUFailure = false
    private let audioEnabled: Bool
    private var audioSnapshot = AudioSnapshot() // writer queue only
    private var firstVideoPTS: CMTime?
    private var audioPreroll = AudioPrerollQueue()
    private var audioClosed = false // writer queue
    private var timing = MediaTimingAudit() // writer queue; constant space
    private var speedProbes: [VTPrewarmEncoderSink.SpeedProbe] = [] // encode queue
    private var waitingNextIDR = false // lock: VT callback may be off encode queue
    private let fragmented: Bool
    var onFirstVideo: (() -> Void)? // installed once before rendering
    var onAcceptedIDR: (() -> Void)?
    var onEncodedGap: (() -> Void)?
    var onFailure: ((String) -> Void)?

    init(profile: VideoEncodingProfile, chroma: VideoChromaLocation, url: URL,
         orientation: RecordingOrientation, mirrored: Bool = false, injectFirstGPUFailure: Bool = false,
         audioSettings: [String: Any]? = nil, fragmented: Bool = false,
         diagnosticConfiguration: MediaDiagnosticConfiguration? = nil) throws {
        gateOwner = try GateOwner()
        self.url = url; self.orientation = orientation; self.mirrored = mirrored
        audioEnabled = audioSettings != nil
        self.fragmented = fragmented
        outputChromaLeft = chroma == .left
        let config = MediaDiagnosticConfiguration.enabled ? diagnosticConfiguration : nil
        self.diagnosticConfiguration = config
        diagnostics = MediaDiagnosticRecorder(captureFrames: config?.traceFrames ?? false)
        // All creation/prewarm is done by a worker, never on the main thread.
        let encoder = VTPrewarmEncoderSink(chromaLocation: chroma, diagnosticConfiguration: config, diagnostics: diagnostics)
        try encoder.encodeDispatchQueue.sync { try encoder.prewarm(profile: profile) }
        let vtPool = encoder.encodeDispatchQueue.sync { encoder.diagnosticSourcePool }
        if config?.useVTSourcePool == true, vtPool == nil { throw MediaEncoderError.invalidFrame }
        pool = try BoundedIOSurfaceBufferPool(profile: profile, chromaLocation: chroma,
            diagnosticCapacity: config?.poolCapacity, sourcePool: config?.useVTSourcePool == true ? vtPool : nil)
        sink = encoder
        diagnostics?.property("poolAttributes", pool.attributeDescription)
        diagnostics?.property("poolSource", config?.useVTSourcePool == true ? "VideoToolbox" : "independent")
        let m = orientation.matrix(width: Double(profile.dimensions.width),
                                   height: Double(profile.dimensions.height), mirrored: mirrored)
        movie = try M3MovieProbeBridge(url: url, transform: CGAffineTransform(
            a:m[0],b:m[1],c:m[2],d:m[3],tx:m[4],ty:m[5]), audioSettings: audioSettings, fragmented: fragmented)
        simulateGPUFailure = injectFirstGPUFailure
        sink.onEncodedSampleBuffer = { [weak self] sample, idr in self?.received(sample, idr: idr) }
        if diagnostics != nil {
            sink.onDiagnosticEncodedSampleBuffer = { [weak self] sample, idr, token in self?.received(sample, idr: idr, diagnosticToken: token) }
        }
        sink.onEncodingError = { [weak self] error in self?.fail(error) }
    }
    func block() { H65RecordingGateBlock(gate); H65RecordingGateSimulatePending(gate, -1) }
    func simulateWriterPending(_ value: Int32) { H65RecordingGateSimulatePending(gate, value) }
    func timingSnapshot() async -> MediaTimingAudit {
        await withCheckedContinuation { c in writerQueue.async { c.resume(returning: self.timing) } }
    }
    func probeEncodingSpeed(_ enabled: Bool) async -> VTPrewarmEncoderSink.SpeedProbe {
        await withCheckedContinuation { c in
            sink.encodeDispatchQueue.async {
                var value = self.sink.probePrioritizeEncodingSpeed(enabled)
                value.encodedFrames = H65RecordingGateReadCount(self.gate, 4)
                if self.speedProbes.count < 16 { self.speedProbes.append(value) }
                c.resume(returning: value)
            }
        }
    }
    private func count(_ index: UInt32) { H65RecordingGateCount(gate, index) }
    private func fail(_ error: Error) {
        block(); lock.lock()
        if errors.count < 20 { errors.append(String(describing:error)) }
        lock.unlock(); onFailure?(String(describing: error))
    }
    func acquire(_ mapper: MetalPipelineBridge) throws -> MappedCameraFrame? {
        let pending = Int(H65RecordingGatePending(gate))
        diagnostics?.writerPending(pending)
        guard H65RecordingGateMayEncode(gate) else { count(0); diagnostics?.dropped("gate", writerPending: pending); return nil }
        guard sink.canAcceptFrame else { count(0); diagnostics?.dropped("ledgerFull"); return nil }
        guard let buffer = try pool.acquire() else { count(0); diagnostics?.dropped("poolExhausted"); return nil }
        if diagnosticConfiguration?.repeatAttachments == false {
            // Pool already applied the complete output metadata once.
            let mapped = try mapper.mapPixelBuffer(buffer, writable: true)
            diagnostics?.acquired(surface: mapped.ioSurfaceID)
            return mapped
        }
        let mapped = try mapper.mapRecording(buffer, leftChroma: outputChromaLeft)
        diagnostics?.acquired(surface: mapped.ioSurfaceID)
        return mapped
    }
    // Call only once all command encoders have succeeded, immediately before
    // commit. This avoids leaking group entries through render-abort branches.
    func gpuWillCommit() { count(1); inFlightRecordGpuGroup.enter() }
    func gpuCompleted(_ frame: MappedCameraFrame, pts: CMTime, duration: CMTime, success: Bool) {
        let token = diagnostics?.token(surface: frame.ioSurfaceID)
        diagnostics?.gpuCompleted(token)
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
            self.diagnostics?.mark(token) { $0.encodeEnterNS = MediaDiagnosticRecorder.now; $0.pts = pts.seconds }
            defer { self.inFlightRecordGpuGroup.leave() }
            do {
                let mismatch: Bool
                if self.diagnosticConfiguration?.auditEveryFrame ?? true {
                    let mapped = frame.buildAuditDictionary()
                    mismatch = (mapped["ioSurfaceID"] as? NSNumber)?.uint32Value != frame.ioSurfaceID || !frame.hasIOSurface
                } else { mismatch = !frame.hasIOSurface }
                if mismatch {
                    self.count(6); throw MediaEncoderError.invalidFrame
                }
                let request = H65RecordingGateForceIDR(self.gate)
                let generation = H65RecordingGateIDRGeneration(self.gate)
                let force = request && (!(self.diagnosticConfiguration?.requestIDROnce ?? false) || self.lastRequestedIDRGeneration != generation)
                let accepted = try self.sink.encodeIfReady(pixelBuffer: frame.pixelBuffer, pts: pts,
                    duration: duration.isNumeric && CMTimeCompare(duration,.zero)>0 ? duration :
                        CMTime(value:1,timescale:Int32(self.pool.profile.dimensions.fps)),
                    forceKeyFrame: force, diagnosticToken: token)
                if accepted { self.count(3); if force { self.lastRequestedIDRGeneration = generation } }
                else { self.count(0); self.count(9); self.diagnostics?.dropped("lateEncoderAdmission") }
            } catch { self.fail(error) }
        }
    }
    private func received(_ sample: CMSampleBuffer, idr: Bool, diagnosticToken: UInt64? = nil) {
        // Preserve callback admission/dispatch order; never release a GoP/IDR
        // admission decision before its writerQueue block has been enqueued.
        callbackAdmission.lock(); defer { callbackAdmission.unlock() }
        count(4)
        lock.lock()
        if waitingNextIDR && !idr { lock.unlock(); count(8); return }
        let bytes = UInt64(CMSampleBufferGetTotalSampleSize(sample))
        let reserved = fragmented ? H65RecordingGateReserveWriterBytes(gate, bytes) : H65RecordingGateReserveWriter(gate)
        guard reserved else {
            if fragmented {
                let wasWaiting = waitingNextIDR
                waitingNextIDR = true; H65RecordingGateRequestIDR(gate)
                lock.unlock(); count(8)
                if !wasWaiting { onEncodedGap?() }
                return
            }
            lock.unlock(); fail(NSError(domain:"M3.Step2.WriterOverflow",code:30)); return
        }
        if idr { waitingNextIDR = false }
        lock.unlock()
        diagnostics?.writerPending(Int(H65RecordingGatePending(gate)))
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
        diagnostics?.mark(diagnosticToken) { $0.writerEnqueueNS = MediaDiagnosticRecorder.now }
        writerQueue.async {
            self.diagnostics?.mark(diagnosticToken) { $0.writerStartNS = MediaDiagnosticRecorder.now }
            defer {
                if self.fragmented { H65RecordingGateReleaseWriterBytes(self.gate, bytes) }
                else { H65RecordingGateReleaseWriter(self.gate) }
            }
            do {
                try self.movie.append(sample, isIDR: idr); self.count(5)
                self.diagnostics?.mark(diagnosticToken) { $0.writerEndNS = MediaDiagnosticRecorder.now }
                self.timing.video(pts: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)),
                    duration: CMTimeGetSeconds(CMSampleBufferGetDuration(sample)))
                if idr { self.onAcceptedIDR?() }
                if self.firstVideoPTS == nil {
                    self.firstVideoPTS = CMSampleBufferGetPresentationTimeStamp(sample)
                    self.onFirstVideo?()
                    let pending = self.audioPreroll.takeAll()
                    for pcm in pending { try self.appendAlignedAudio(pcm) }
                }
            }
            catch { self.fail(error) }
        }
    }
    func receiveAudio(_ sample: CMSampleBuffer) {
        guard audioEnabled else { return }
        // Consumer queue may wait for the writer; the native capture queue
        // never waits. Its fixed SPSC detects prolonged stalls explicitly.
        // No extra async PCM closure queue can bypass the preroll byte limit.
        writerQueue.sync {
            guard !self.audioClosed else { return }
            do {
                if self.firstVideoPTS != nil { try self.appendAlignedAudio(sample) }
                else {
                    self.audioPreroll.append(sample)
                    self.audioSnapshot.prerollEvictedPackets = self.audioPreroll.evictedPackets
                    self.audioSnapshot.prerollPeakBytes = self.audioPreroll.peakBytes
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
        let rate = CMSampleBufferGetFormatDescription(trimmed).flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0) }?.pointee.mSampleRate ?? 0
        timing.audio(pts: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(trimmed)),
            frames: CMSampleBufferGetNumSamples(trimmed), rate: rate)
    }
    // Lifecycle queue only, AFTER producer/render fences and GPU group drain.
    func drainEncoder() {
        sink.encodeDispatchQueue.sync {
            do { try sink.flushPendingFrames(until: .invalid) } catch { fail(error) }
            sink.invalidate()
        }
    }
    func sealWriter() -> Bool {
        writerQueue.sync {
            audioClosed = true; _ = audioPreroll.takeAll()
            H65RecordingGateReceivedIDR(gate)
            movie.seal(); return movie.hasStarted()
        }
    }
    private final class FinishBox: @unchecked Sendable {
        let lock = NSLock()
        var result: [String: Any] = ["result": "FINISH_TIMEOUT"]
    }
    // finishWriting is invoked here, NEVER while writerQueue waits for itself.
    func finishSealedOnLifecycle() -> Snapshot {
        let done = DispatchSemaphore(value: 0), box = FinishBox()
        movie.finish { result in
            box.lock.lock(); box.result = result; box.lock.unlock(); done.signal()
        }
        if done.wait(timeout: .now() + 5) == .timedOut {
            movie.cancel(); fail(NSError(domain: "M3.FinishTimeout", code: 5))
        }
        box.lock.lock(); let result = box.result; box.lock.unlock()
        movie.releaseClosedFile()
        lock.lock(); let savedErrors = errors, savedAttachments = attachments, idr = firstIDR; lock.unlock()
        let audio = writerQueue.sync { audioEnabled ? audioSnapshot : nil }
        func n(_ i: UInt32) -> UInt64 { H65RecordingGateReadCount(gate,i) }
        let snapshot = Snapshot(movie:url.lastPathComponent,
            bitDepth:pool.profile.is10Bit ? 10:8,chroma:outputChromaLeft ? "left":"center",
            orientation:orientation,transform:orientation.matrix(width: Double(pool.profile.dimensions.width),
                height: Double(pool.profile.dimensions.height), mirrored: mirrored),preEncodeDroppedFrames:n(0),
            gpuScheduled:n(1),gpuFailed:n(2),vtSubmitted:n(3),encoded:n(4),appended:n(5),
            identityViolations:n(6),idrPreservedOnGPUFailure:n(7),pendingWriter:H65RecordingGatePending(gate),
            firstIDRConfirmed:idr,formatAttachments:savedAttachments,writerResult:result["result"] as? String ?? "FAILED",
            errors:savedErrors,audio:audio,gopDiscarded:n(8),timing:writerQueue.sync { timing },
            speedProbes:sink.encodeDispatchQueue.sync { speedProbes },
            encoderAdmissionDroppedFrames:n(9),encoderPendingHighWaterMark:sink.pendingFrameHighWaterMark,
            encoderDiagnostics:sink.encodeDispatchQueue.sync { sink.recoveryDiagnostics },
            mediaDiagnostic:diagnostics?.snapshot())
        pool.flushAfterRecordingStopped()
        return snapshot
    }
    // Legacy Step2/3 harness uses the same split drain without a coordinator.
    func finish() async -> Snapshot {
        block()
        return await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                self.inFlightRecordGpuGroup.wait()
                self.drainEncoder(); _ = self.sealWriter()
                c.resume(returning: self.finishSealedOnLifecycle())
            }
        }
    }
}
