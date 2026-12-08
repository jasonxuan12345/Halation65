import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

final class VTPrewarmEncoderSink: VideoEncoderSinkProtocol {
    struct SpeedProbe: Codable {
        let enabled: Bool
        let setterAccepted: Bool
        let speedStatus: OSStatus
        let bitRateStatus: OSStatus
        let rateLimitStatus: OSStatus
        let queryStatus: OSStatus
        let observedBitRate: Int?
        let baseBitRate: Int
        let generation: Int
        var encodedFrames: UInt64? = nil
        var passed: Bool {
            queryStatus == noErr && (observedBitRate ?? 0) > 0 && (speedStatus == noErr && setterAccepted ||
                speedStatus == kVTPropertyNotSupportedErr && bitRateStatus == noErr && rateLimitStatus == noErr &&
                observedBitRate == Int(Double(baseBitRate) * (enabled ? 0.75 : 1.0)))
        }
    }
    let encodeDispatchQueue: DispatchQueue
    var onEncodedSampleBuffer: ((CMSampleBuffer, Bool) -> Void)?
    var onEncodingError: ((Error) -> Void)?
    var onDiagnosticEncodedSampleBuffer: ((CMSampleBuffer, Bool, UInt64?) -> Void)?
    private let diagnosticConfiguration: MediaDiagnosticConfiguration?
    let diagnostics: MediaDiagnosticRecorder?
    var diagnosticSourcePool: CVPixelBufferPool? { session?.sourcePixelBufferPool }
    private(set) var currentProfile: VideoEncodingProfile?
    private(set) var sessionGeneration = 0
    private(set) var lastSpeedStatus: OSStatus = noErr
    private(set) var lastBitRateStatus: OSStatus = noErr
    private(set) var lastRateLimitStatus: OSStatus = noErr
    private(set) var hardwareVerified: Bool?
    private var session: VideoCompressionSessionDriver?
    private let sessionFactory: () -> VideoCompressionSessionDriver
    private struct Frame {
        let buffer: CVPixelBuffer
        let pts: CMTime
        let duration: CMTime
        var diagnosticToken: UInt64? = nil
    }
    private let submissions: EncoderSubmissionLedger<Frame>
    private(set) var recoveryDiagnostics: [String] = []
    var pendingFrameCount: Int { submissions.count }
    var pendingFrameHighWaterMark: Int { submissions.highWaterMark }
    // Safe on the render queue: callbacks can only free capacity. Final
    // admission remains serialized with encode on encodeDispatchQueue.
    var canAcceptFrame: Bool { submissions.count < submissions.capacity }
    private(set) var admissionDroppedFrames: UInt64 = 0 // encode queue
    private var needsRebuild = false
    private var forceNextKeyFrame = true
    private var targetBitRateScale = 1.0
    private var prioritizeSpeed = false
    private var requestedSpeed: Bool? // nil preserves the encoder's initial default.
    private let chromaLocation: VideoChromaLocation

    init(queue: DispatchQueue = DispatchQueue(label: "com.halation65.encodeDispatchQueue"),
         chromaLocation: VideoChromaLocation = .center,
         sessionFactory: @escaping () -> VideoCompressionSessionDriver = { VTCompressionSessionDriver() },
         diagnosticConfiguration: MediaDiagnosticConfiguration? = nil, diagnostics: MediaDiagnosticRecorder? = nil) {
        encodeDispatchQueue = queue
        self.chromaLocation = chromaLocation
        self.sessionFactory = sessionFactory
        self.diagnosticConfiguration = MediaDiagnosticConfiguration.enabled ? diagnosticConfiguration : nil
        self.diagnostics = diagnostics
        submissions = EncoderSubmissionLedger<Frame>(capacity: self.diagnosticConfiguration?.ledgerCapacity ?? 6)
    }
    deinit {
        // No callback captures self strongly. Owners must explicitly drain and
        // invalidate on encodeDispatchQueue before releasing their last reference.
        session?.invalidate()
    }
    private func requireQueue() { dispatchPrecondition(condition: .onQueue(encodeDispatchQueue)) }
    private func checked(_ status: OSStatus, _ operation: String) throws {
        if status != noErr { throw MediaEncoderError.videoToolbox(operation: operation, status: status) }
    }
    private func set(_ session: VideoCompressionSessionDriver, _ key: CFString, _ value: CFTypeRef) throws {
        try checked(session.setProperty(key, value), key as String)
    }
    private func trace(_ value: String) {
        recoveryDiagnostics.append(value)
        if recoveryDiagnostics.count > 64 { recoveryDiagnostics.removeFirst() }
    }

    func prewarm(profile: VideoEncodingProfile) throws {
        requireQueue()
        guard profile.isValid else { throw MediaEncoderError.invalidProfile }
        if currentProfile == profile, session != nil {
            try repairIfNeeded()
            return
        }
        if session != nil { try flushPendingFrames(until: .invalid) }
        discardSession()
        currentProfile = profile
        try buildSession(profile: profile)
    }

    private func buildSession(profile: VideoEncodingProfile) throws {
        let d = profile.dimensions
        let created = sessionFactory()
        do {
            try checked(created.create(profile: profile), "create")
            try set(created, kVTCompressionPropertyKey_ProfileLevel,
                profile.is10Bit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel)
            try set(created, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
            try set(created, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
            if diagnosticConfiguration?.oneSecondGOP ?? true {
                try set(created, kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, NSNumber(value: 1.0))
            }
            try set(created, kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: d.fps))
            try set(created, kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
            // Metadata describes Pass1's finished SDR signal. VT must not be
            // compensated with an extra sRGB -> gamma-2.4 transfer in the shader.
            try set(created, kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
            try set(created, kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
            // VT has no public ChromaLocation compression property. Set both
            // fields on source buffers; Step 2 must inspect the encoded VUI.
            let initialSpeed: Bool?
            if let c = diagnosticConfiguration { initialSpeed = c.initialSpeed }
            else { initialSpeed = requestedSpeed }
            prioritizeSpeed = initialSpeed ?? false
            if let initialSpeed {
                lastSpeedStatus = created.setProperty(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality,
                    initialSpeed ? kCFBooleanTrue : kCFBooleanFalse)
            } else { lastSpeedStatus = noErr }
            if lastSpeedStatus != noErr && lastSpeedStatus != kVTPropertyNotSupportedErr {
                try checked(lastSpeedStatus, "initial encoding speed")
            }
            let scale = lastSpeedStatus == kVTPropertyNotSupportedErr && prioritizeSpeed
                ? min(targetBitRateScale, 0.75) : targetBitRateScale
            try applyBitRate(created, profile: profile, scale: scale)
            try checked(created.prepare(), "prepare")
            if let diagnostics {
                for key in [kVTCompressionPropertyKey_AverageBitRate, kVTCompressionPropertyKey_DataRateLimits,
                    kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality] {
                    let (status, value) = created.copyProperty(key)
                    diagnostics.property(key as String, "status=\(status),value=\(String(describing: value))")
                }
                diagnostics.property("initialSpeedPropertyWasSet", String(initialSpeed != nil))
                diagnostics.property("dataRateLimitWasSet", String(diagnosticConfiguration?.dataRateLimits == true))
                diagnostics.property("speedSetterStatus", String(lastSpeedStatus))
            }
            hardwareVerified = nil
            if #available(iOS 17.4, *) {
                let (status, value) = created.copyProperty(kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder)
                try checked(status, "hardware query")
                hardwareVerified = (value as? Bool) == true
                guard hardwareVerified == true else {
                    throw MediaEncoderError.videoToolbox(operation: "hardware encoder required", status: kVTVideoEncoderNotAvailableNowErr)
                }
            }
        } catch {
            created.invalidate()
            throw error
        }
        session = created
        sessionGeneration += 1
        needsRebuild = false
        forceNextKeyFrame = true
        trace("prepared generation=\(sessionGeneration)")
    }

    func encode(pixelBuffer: CVPixelBuffer, pts: CMTime, duration: CMTime, forceKeyFrame: Bool) throws {
        guard try encodeIfReady(pixelBuffer: pixelBuffer, pts: pts, duration: duration, forceKeyFrame: forceKeyFrame) else {
            throw MediaEncoderError.tooManyPendingFrames
        }
    }

    // A full six-ticket ledger is ordinary PRE-VT backpressure. In particular,
    // capacity can change between the render/GPU admission and this queue.
    // Returning false never submits or discards a compressed reference frame.
    @discardableResult
    func encodeIfReady(pixelBuffer: CVPixelBuffer, pts: CMTime, duration: CMTime, forceKeyFrame: Bool,
                       diagnosticToken: UInt64? = nil) throws -> Bool {
        requireQueue()
        guard let profile = currentProfile else { throw MediaEncoderError.notPrewarmed }
        let d = profile.dimensions
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == profile.pixelFormat,
              CVPixelBufferGetWidth(pixelBuffer) == d.width, CVPixelBufferGetHeight(pixelBuffer) == d.height,
              CVPixelBufferGetIOSurface(pixelBuffer) != nil else { throw MediaEncoderError.invalidFrame }
        guard pts.isNumeric, duration.isNumeric, CMTimeCompare(duration, .zero) > 0 else {
            throw MediaEncoderError.invalidTiming
        }
        try repairIfNeeded()
        guard session != nil else { throw MediaEncoderError.notPrewarmed }
        guard canAcceptFrame else {
            admissionDroppedFrames += 1
            trace("pre-VT backpressure pending=\(submissions.count) generation=\(sessionGeneration)")
            return false
        }
        if diagnosticConfiguration?.repeatAttachments ?? true { VideoSDRAttachments.apply(to: pixelBuffer, chroma: chromaLocation) }
        try submit(Frame(buffer: pixelBuffer, pts: pts, duration: duration, diagnosticToken: diagnosticToken),
            keyFrame: forceKeyFrame || forceNextKeyFrame, attempt: 0)
        forceNextKeyFrame = false
        try repairIfNeeded()
        return true
    }

    private func submit(_ frame: Frame, keyFrame: Bool, attempt: Int) throws {
        guard let session else { throw MediaEncoderError.notPrewarmed }
        guard let ticket = submissions.register(frame, generation: sessionGeneration, attempt: attempt) else {
            throw MediaEncoderError.tooManyPendingFrames
        }
        let deliver = onEncodedSampleBuffer
        let report = onEncodingError
        let ledger = submissions
        let diagnostics = diagnostics
        let diagnosticDeliver = onDiagnosticEncodedSampleBuffer
        let diagnosticToken = frame.diagnosticToken // Do not capture Frame/CVPixelBuffer in the VT output closure.
        diagnostics?.mark(frame.diagnosticToken) { $0.encodeCallStartNS = MediaDiagnosticRecorder.now; $0.requestedIDR = keyFrame }
        let status = session.encode(frame.buffer, pts: frame.pts, duration: frame.duration,
            keyFrame: keyFrame) { [weak self] status, flags, sample in
                if status != noErr {
                    diagnostics?.output(diagnosticToken, status: status, idr: nil)
                    if status == kVTInvalidSessionErr {
                        // Publish before returning, even when encodeDispatchQueue
                        // is inside CompleteFrames. Only the repair is enqueued.
                        ledger.markInvalid(ticket)
                        self?.scheduleRepair(generation: ticket.generation)
                        return
                    }
                    if ledger.finish(ticket) {
                        report?(MediaEncoderError.videoToolbox(operation: "output", status: status))
                    }
                    return
                }
                guard !flags.contains(.frameDropped), let sample, CMSampleBufferDataIsReady(sample) else {
                    diagnostics?.output(diagnosticToken, status: 1, idr: nil)
                    // A dropped/nil output alone does not prove invalidation.
                    // Preserve the source until the control queue checks health.
                    ledger.markNoOutput(ticket)
                    self?.scheduleNoOutputCheck(generation: ticket.generation)
                    return
                }
                guard ledger.finish(ticket) else { return }
                let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[CFString: Any]]
                let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
                diagnostics?.output(diagnosticToken, status: status, idr: !notSync)
                if let diagnosticDeliver { diagnosticDeliver(sample, !notSync, diagnosticToken) }
                else { deliver?(sample, !notSync) }
            }
        diagnostics?.mark(frame.diagnosticToken) { $0.encodeReturnNS = MediaDiagnosticRecorder.now; $0.submitStatus = status }
        if diagnostics?.frameTracingEnabled == true || status != noErr {
            trace("submit generation=\(ticket.generation) attempt=\(attempt) status=\(status)")
        }
        if status == kVTInvalidSessionErr {
            ledger.markInvalid(ticket)
            if attempt > 0 { throw MediaEncoderError.videoToolbox(operation: "encode retry", status: status) }
        } else if status != noErr {
            ledger.finish(ticket)
            try checked(status, "encode")
        }
    }

    private func scheduleRepair(generation: Int) {
        encodeDispatchQueue.async { [weak self] in
            guard let self, self.sessionGeneration == generation, self.session != nil else { return }
            do { try self.repairIfNeeded() }
            catch { self.onEncodingError?(error) }
        }
    }

    private func reconcileNoOutput() {
        guard submissions.hasNoOutput(generation: sessionGeneration), let session else { return }
        let (status, _) = session.copyProperty(kVTCompressionPropertyKey_RealTime)
        trace("no-output health generation=\(sessionGeneration) status=\(status)")
        if status == kVTInvalidSessionErr { submissions.markInvalid(generation: sessionGeneration) }
        else {
            submissions.finishNoOutput(generation: sessionGeneration)
            forceNextKeyFrame = true
        }
    }
    private func scheduleNoOutputCheck(generation: Int) {
        encodeDispatchQueue.async { [weak self] in
            guard let self, self.sessionGeneration == generation, self.session != nil else { return }
            self.reconcileNoOutput()
            do { try self.repairIfNeeded() } catch { self.onEncodingError?(error) }
        }
    }

    private func repairIfNeeded() throws {
        guard needsRebuild || submissions.isInvalid(generation: sessionGeneration) else { return }
        guard let profile = currentProfile else { throw MediaEncoderError.notPrewarmed }
        let oldGeneration = sessionGeneration
        // Finish callbacks before retiring tickets; this never waits on a block
        // dispatched to encodeDispatchQueue, and never waits on writerQueue.
        if let session { _ = session.complete(until: .invalid) }
        discardSession()
        let pending = submissions.takePending(generation: oldGeneration)
        needsRebuild = true
        trace("recover generation=\(oldGeneration) pending=\(pending.count)")
        guard pending.allSatisfy({ $0.0.attempt == 0 }) else {
            throw MediaEncoderError.videoToolbox(operation: "retry exhausted", status: kVTInvalidSessionErr)
        }
        try buildSession(profile: profile)
        // Retry original IOSurfaces in submission/PTS order, exactly once. The
        // ledger retains no completed frame; this stays within the six-slot pool.
        for (_, frame) in pending { try submit(frame, keyFrame: true, attempt: 1) }
        if !pending.isEmpty { forceNextKeyFrame = false }
    }

    private func applyBitRate(_ session: VideoCompressionSessionDriver, profile: VideoEncodingProfile, scale: Double) throws {
        let bitRate = max(1, Int(Double(diagnosticConfiguration?.bitRate ?? profile.baseBitRate) * scale))
        lastBitRateStatus = session.setProperty(kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitRate))
        try checked(lastBitRateStatus, "average bit rate")
        // Only explicit historical diagnostic cases replay the old limit.
        if diagnosticConfiguration?.dataRateLimits == true {
            lastRateLimitStatus = session.setProperty(kVTCompressionPropertyKey_DataRateLimits,
                [NSNumber(value: Double(bitRate) / 8.0 * 1.35), NSNumber(value: 1.0)] as CFArray)
        } else { lastRateLimitStatus = noErr }
        try checked(lastRateLimitStatus, "data rate limits")
    }
    func setPrioritizeEncodingSpeed(_ enabled: Bool) -> Bool {
        requireQueue()
        requestedSpeed = enabled
        prioritizeSpeed = enabled
        do { try repairIfNeeded() } catch { onEncodingError?(error); return false }
        guard let session, let profile = currentProfile else { return false }
        lastSpeedStatus = session.setProperty(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality,
            enabled ? kCFBooleanTrue : kCFBooleanFalse)
        if lastSpeedStatus == kVTPropertyNotSupportedErr {
            do { try applyBitRate(session, profile: profile, scale: enabled ? min(targetBitRateScale, 0.75) : targetBitRateScale) }
            catch { onEncodingError?(error) }
        } else if lastSpeedStatus != noErr {
            onEncodingError?(MediaEncoderError.videoToolbox(operation: "encoding speed", status: lastSpeedStatus))
        }
        return lastSpeedStatus == noErr
    }
    // Called on the same serial queue as live encode, not on a spare session.
    func probePrioritizeEncodingSpeed(_ enabled: Bool) -> SpeedProbe {
        requireQueue()
        let accepted = setPrioritizeEncodingSpeed(enabled)
        let (status, value) = session?.copyProperty(kVTCompressionPropertyKey_AverageBitRate) ?? (kVTInvalidSessionErr, nil)
        return SpeedProbe(enabled: enabled, setterAccepted: accepted, speedStatus: lastSpeedStatus,
            bitRateStatus: lastBitRateStatus, rateLimitStatus: lastRateLimitStatus,
            queryStatus: status, observedBitRate: (value as? NSNumber)?.intValue,
            baseBitRate: currentProfile?.baseBitRate ?? 0, generation: sessionGeneration)
    }
    func setTargetBitRateScale(_ scale: Double) {
        requireQueue()
        guard scale.isFinite, scale > 0, scale <= 2 else { return }
        targetBitRateScale = scale
        do { try repairIfNeeded() } catch { onEncodingError?(error); return }
        guard let session, let profile = currentProfile else { return }
        let effective = prioritizeSpeed && lastSpeedStatus == kVTPropertyNotSupportedErr ? min(scale, 0.75) : scale
        do { try applyBitRate(session, profile: profile, scale: effective) }
        catch { onEncodingError?(error) }
    }
    func flushPendingFrames(until pts: CMTime) throws {
        requireQueue()
        guard let session else { return }
        let generation = sessionGeneration
        let status = session.complete(until: pts)
        trace("flush generation=\(generation) status=\(status)")
        if status == kVTInvalidSessionErr { submissions.markInvalid(generation: generation) }
        else { try checked(status, "complete frames") }
        reconcileNoOutput()
        try repairIfNeeded()
        if sessionGeneration != generation, let rebuilt = self.session {
            let retryStatus = rebuilt.complete(until: pts)
            trace("retry flush generation=\(sessionGeneration) status=\(retryStatus)")
            if retryStatus == kVTInvalidSessionErr { submissions.markInvalid(generation: sessionGeneration) }
            reconcileNoOutput()
            if submissions.isInvalid(generation: sessionGeneration) {
                // Retire failed retries without recursively rebuilding/replaying.
                // The next new input can start a fresh generation; this input
                // has exhausted its one retry and must be reported as a failure.
                discardSession()
                _ = submissions.takePending(generation: sessionGeneration)
                needsRebuild = true
                throw MediaEncoderError.videoToolbox(operation: "retry flush exhausted", status: kVTInvalidSessionErr)
            }
            try checked(retryStatus, "complete retry frames")
        }
    }
    private func discardSession() {
        session?.invalidate()
        session = nil
    }
    func invalidate() {
        requireQueue()
        discardSession()
        submissions.removeAll()
        currentProfile = nil
        needsRebuild = false
        forceNextKeyFrame = true
        requestedSpeed = nil; prioritizeSpeed = false
    }

    // Validation-only fault: keep the now-invalid handle so the next encode
    // exercises the real -12903 path, rather than merely setting needsRebuild.
    // Call only after flush, on this queue; no renderer/pool reference is touched.
    func invalidateSessionForValidation() {
        requireQueue()
        session?.invalidate()
    }
}
