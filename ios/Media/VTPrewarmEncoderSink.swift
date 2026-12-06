import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

final class VTPrewarmEncoderSink: VideoEncoderSinkProtocol {
    let encodeDispatchQueue: DispatchQueue
    var onEncodedSampleBuffer: ((CMSampleBuffer, Bool) -> Void)?
    var onEncodingError: ((Error) -> Void)?
    private(set) var currentProfile: VideoEncodingProfile?
    private(set) var sessionGeneration = 0
    private(set) var lastSpeedStatus: OSStatus = noErr
    private(set) var lastBitRateStatus: OSStatus = noErr
    private(set) var hardwareVerified: Bool?
    private var session: VTCompressionSession?
    private var needsRebuild = false
    private var forceNextKeyFrame = true
    private var targetBitRateScale = 1.0
    private var prioritizeSpeed = false
    private let chromaLocation: VideoChromaLocation

    init(queue: DispatchQueue = DispatchQueue(label: "com.halation65.encodeDispatchQueue"),
         chromaLocation: VideoChromaLocation = .center) {
        encodeDispatchQueue = queue
        self.chromaLocation = chromaLocation
    }
    deinit {
        // No callback captures self strongly. Owners must explicitly drain and
        // invalidate on encodeDispatchQueue before releasing their last reference.
        if let session { VTCompressionSessionInvalidate(session) }
    }
    private func requireQueue() { dispatchPrecondition(condition: .onQueue(encodeDispatchQueue)) }
    private func checked(_ status: OSStatus, _ operation: String) throws {
        if status != noErr { throw MediaEncoderError.videoToolbox(operation: operation, status: status) }
    }
    private func set(_ session: VTCompressionSession, _ key: CFString, _ value: CFTypeRef) throws {
        try checked(VTSessionSetProperty(session, key: key, value: value), key as String)
    }

    func prewarm(profile: VideoEncodingProfile) throws {
        requireQueue()
        guard profile.isValid else { throw MediaEncoderError.invalidProfile }
        if currentProfile == profile, session != nil, !needsRebuild { return }
        if session != nil { try flushPendingFrames(until: .invalid) }
        discardSession()
        currentProfile = profile
        try buildSession(profile: profile)
    }

    private func buildSession(profile: VideoEncodingProfile) throws {
        let d = profile.dimensions
        var created: VTCompressionSession?
        var specification: CFDictionary?
        // This specification and its verification property were exposed on
        // iOS only in 17.4. Older iOS uses the platform's HEVC hardware default,
        // as the existing M0 probe does; keep the 17.0 deployment baseline.
        if #available(iOS 17.4, *) {
            specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: profile.pixelFormat,
            kCVPixelBufferWidthKey: d.width, kCVPixelBufferHeightKey: d.height,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        try checked(VTCompressionSessionCreate(allocator: nil, width: Int32(d.width), height: Int32(d.height),
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: specification,
            imageBufferAttributes: attributes as CFDictionary, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created), "create")
        guard let created else { throw MediaEncoderError.notPrewarmed }
        do {
            try set(created, kVTCompressionPropertyKey_ProfileLevel,
                profile.is10Bit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel)
            try set(created, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
            try set(created, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
            try set(created, kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, NSNumber(value: 1.0))
            try set(created, kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: d.fps))
            try set(created, kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
            try set(created, kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
            try set(created, kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
            // VT has no public ChromaLocation compression property. Set both
            // fields on source buffers; Step 2 must inspect the encoded VUI.
            lastSpeedStatus = VTSessionSetProperty(created,
                key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality,
                value: prioritizeSpeed ? kCFBooleanTrue : kCFBooleanFalse)
            if lastSpeedStatus != noErr && lastSpeedStatus != kVTPropertyNotSupportedErr {
                try checked(lastSpeedStatus, "initial encoding speed")
            }
            let scale = lastSpeedStatus == kVTPropertyNotSupportedErr && prioritizeSpeed
                ? min(targetBitRateScale, 0.75) : targetBitRateScale
            try applyBitRate(created, profile: profile, scale: scale)
            try checked(VTCompressionSessionPrepareToEncodeFrames(created), "prepare")
            hardwareVerified = nil
            if #available(iOS 17.4, *) {
                // VT's untyped out-pointer transfers a retained CF object. Use
                // Unmanaged storage and adopt it explicitly, avoiding both ARC
                // aliasing and Swift's raw-pointer-to-object-reference warning.
                var hardware: Unmanaged<CFTypeRef>?
                let status = withUnsafeMutablePointer(to: &hardware) { pointer in
                    VTSessionCopyProperty(created,
                        key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                        allocator: nil, valueOut: UnsafeMutableRawPointer(pointer))
                }
                let value = hardware?.takeRetainedValue()
                try checked(status, "hardware query")
                hardwareVerified = (value as? Bool) == true
                guard hardwareVerified == true else {
                    throw MediaEncoderError.videoToolbox(operation: "hardware encoder required", status: kVTVideoEncoderNotAvailableNowErr)
                }
            }
        } catch {
            VTCompressionSessionInvalidate(created)
            throw error
        }
        session = created
        sessionGeneration += 1
        needsRebuild = false
        forceNextKeyFrame = true
    }

    func encode(pixelBuffer: CVPixelBuffer, pts: CMTime, duration: CMTime, forceKeyFrame: Bool) throws {
        requireQueue()
        guard let profile = currentProfile else { throw MediaEncoderError.notPrewarmed }
        let d = profile.dimensions
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == profile.pixelFormat,
              CVPixelBufferGetWidth(pixelBuffer) == d.width, CVPixelBufferGetHeight(pixelBuffer) == d.height,
              CVPixelBufferGetIOSurface(pixelBuffer) != nil else { throw MediaEncoderError.invalidFrame }
        guard pts.isNumeric, duration.isNumeric, CMTimeCompare(duration, .zero) > 0 else {
            throw MediaEncoderError.invalidTiming
        }
        if needsRebuild {
            discardSession()
            try buildSession(profile: profile)
        }
        guard let session else { throw MediaEncoderError.notPrewarmed }
        VideoSDRAttachments.apply(to: pixelBuffer, chroma: chromaLocation)
        let status = submit(session, pixelBuffer, pts, duration, forceKeyFrame || forceNextKeyFrame)
        if status == kVTInvalidSessionErr {
            discardSession()
            try buildSession(profile: profile)
            guard let rebuilt = self.session else { throw MediaEncoderError.notPrewarmed }
            // Exactly one retry, same IOSurface and PTS, forced IDR. A second
            // failure propagates; it must never recurse or spin indefinitely.
            let retry = submit(rebuilt, pixelBuffer, pts, duration, true)
            if retry == kVTInvalidSessionErr { needsRebuild = true }
            try checked(retry, "encode retry")
        } else {
            try checked(status, "encode")
        }
        forceNextKeyFrame = false
    }

    private func submit(_ session: VTCompressionSession, _ buffer: CVPixelBuffer,
                        _ pts: CMTime, _ duration: CMTime, _ keyFrame: Bool) -> OSStatus {
        let deliver = onEncodedSampleBuffer
        let report = onEncodingError
        let generation = sessionGeneration
        return VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: pts,
            duration: duration,
            frameProperties: keyFrame ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil,
            infoFlagsOut: nil) { [weak self] status, flags, sample in
                if status != noErr {
                    if status == kVTInvalidSessionErr {
                        self?.markInvalidSession(generation: generation)
                        return
                    }
                    report?(MediaEncoderError.videoToolbox(operation: "output", status: status))
                    return
                }
                guard !flags.contains(.frameDropped), let sample, CMSampleBufferDataIsReady(sample) else { return }
                let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[CFString: Any]]
                let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
                deliver?(sample, !notSync)
            }
    }
    private func markInvalidSession(generation: Int) {
        encodeDispatchQueue.async { [weak self] in
            guard let self, self.sessionGeneration == generation, self.session != nil else { return }
            self.needsRebuild = true
        }
    }

    private func applyBitRate(_ session: VTCompressionSession, profile: VideoEncodingProfile, scale: Double) throws {
        let bitRate = max(1, Int(Double(profile.baseBitRate) * scale))
        lastBitRateStatus = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate,
            value: NSNumber(value: bitRate))
        try checked(lastBitRateStatus, "average bit rate")
        try set(session, kVTCompressionPropertyKey_DataRateLimits,
            [NSNumber(value: Double(bitRate) / 8.0 * 1.35), NSNumber(value: 1.0)] as CFArray)
    }
    func setPrioritizeEncodingSpeed(_ enabled: Bool) -> Bool {
        requireQueue()
        prioritizeSpeed = enabled
        guard let session, let profile = currentProfile else { return false }
        lastSpeedStatus = VTSessionSetProperty(session,
            key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality,
            value: enabled ? kCFBooleanTrue : kCFBooleanFalse)
        if lastSpeedStatus == kVTPropertyNotSupportedErr {
            do { try applyBitRate(session, profile: profile, scale: enabled ? min(targetBitRateScale, 0.75) : targetBitRateScale) }
            catch { onEncodingError?(error) }
        } else if lastSpeedStatus != noErr {
            onEncodingError?(MediaEncoderError.videoToolbox(operation: "encoding speed", status: lastSpeedStatus))
        }
        return lastSpeedStatus == noErr
    }
    func setTargetBitRateScale(_ scale: Double) {
        requireQueue()
        guard scale.isFinite, scale > 0, scale <= 2 else { return }
        targetBitRateScale = scale
        guard let session, let profile = currentProfile else { return }
        let effective = prioritizeSpeed && lastSpeedStatus == kVTPropertyNotSupportedErr ? min(scale, 0.75) : scale
        do { try applyBitRate(session, profile: profile, scale: effective) }
        catch { onEncodingError?(error) }
    }
    func flushPendingFrames(until pts: CMTime) throws {
        requireQueue()
        guard let session else { return }
        let status = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: pts)
        // A background-invalid session has no usable tail. Remember it so the
        // next preview/record frame gets a new session and fresh IDR.
        if status == kVTInvalidSessionErr { needsRebuild = true; return }
        try checked(status, "complete frames")
    }
    private func discardSession() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
    }
    func invalidate() {
        requireQueue()
        discardSession()
        currentProfile = nil
        needsRebuild = false
        forceNextKeyFrame = true
    }

    // Validation-only fault: keep the now-invalid handle so the next encode
    // exercises the real -12903 path, rather than merely setting needsRebuild.
    // Call only after flush, on this queue; no renderer/pool reference is touched.
    func invalidateSessionForValidation() {
        requireQueue()
        if let session { VTCompressionSessionInvalidate(session) }
    }
}
