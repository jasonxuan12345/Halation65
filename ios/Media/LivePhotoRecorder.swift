import AVFoundation
import CoreMedia
import CoreVideo
import VideoToolbox

struct LivePhotoRingPolicy {
    static let preRollSeconds = 1.5
    static let postRollSeconds = 1.5
    static let maxBufferSeconds = 4.0

    static func trimToKeyFrame(_ samples: [(pts: Double, isIDR: Bool)], cutoff: Double) -> Int? {
        var lastIDR: Int?
        var firstIDR: Int?
        for (index, sample) in samples.enumerated() where sample.isIDR {
            if firstIDR == nil { firstIDR = index }
            if sample.pts <= cutoff { lastIDR = index }
        }
        return lastIDR ?? firstIDR
    }
}

final class LivePhotoRecorder: @unchecked Sendable {
    private struct EncodedFrame {
        let sample: CMSampleBuffer
        let pts: Double
        let isIDR: Bool
    }

    private struct PendingCapture {
        let id = UUID()
        let assetIdentifier: String
        let shutterPTS: CMTime
        let orientation: RecordingOrientation
        let mirrored: Bool
        let directory: URL
        let reply: CheckedContinuation<URL, Error>
        let deadline: Double
        let timeoutAt: Double
    }

    private let queue = DispatchQueue(label: "com.halation65.livephoto", qos: .userInitiated)
    private let muxQueue = DispatchQueue(label: "com.halation65.livephoto.mux", qos: .userInitiated)
    private let lock = NSLock()
    private var active = false
    private var audioEnabled = true // queue only
    private var fps = 30
    private var frameCrop = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private var generation: UInt64 = 0
    private static let generationKey = "com.halation65.livephoto.generation" as CFString
    private var pool: CVPixelBufferPool?
    private var session: VTCompressionSession?
    private var video: [EncodedFrame] = []
    private var audio: [CMSampleBuffer] = []
    private var pendingCaptures: [PendingCapture] = []
    private var teardownWhenIdle = false

    func setActive(_ enabled: Bool, fps: Int, audioEnabled: Bool = true,
                   xpan: Bool = false, orientation: RecordingOrientation = .landscapeLeft,
                   mirrored: Bool = false, photo4x3: Bool = false) {
        queue.async {
            if enabled { self.teardownWhenIdle = false }
            self.audioEnabled = audioEnabled
            if !audioEnabled {
                self.lock.lock(); self.audio.removeAll(); self.lock.unlock()
            }
            if enabled {
                let crop = StillPhotoEncoder.livePhotoCrop(
                    xpan: xpan, orientation: orientation,
                    sourceWidth: photo4x3 ? 1440 : 1920, sourceHeight: 1080)
                let cadence = min(max(fps, 1), 30)
                if self.active && self.frameCrop == crop && self.fps == cadence { return }
                if self.active { self.tearDown() }
                self.frameCrop = crop
                self.fps = cadence
                self.createSession()
            } else if self.pendingCaptures.isEmpty {
                self.tearDown()
            } else {
                self.teardownWhenIdle = true
            }
        }
    }

    func acquirePixelBuffer() -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        guard active, let pool else { return nil }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            nil, pool, [kCVPixelBufferPoolAllocationThresholdKey: 4] as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { return nil }
        CVBufferSetAttachment(buffer, Self.generationKey, NSNumber(value: generation), .shouldNotPropagate)
        VideoSDRAttachments.apply(to: buffer, chroma: .center)
        return buffer
    }

    func appendVideo(_ buffer: CVPixelBuffer, pts: CMTime, duration: CMTime) {
        queue.async { [weak self] in
            guard let self, self.active, let session = self.session else { return }
            guard let attachment = CVBufferCopyAttachment(buffer, Self.generationKey, nil),
                  (attachment as? NSNumber)?.uint64Value == self.generation else { return }
            let frameGeneration = self.generation
            let frameDuration = duration.isValid && duration.seconds > 0
                ? duration : CMTime(value: 1, timescale: Int32(self.fps))
            _ = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: pts,
                duration: frameDuration, frameProperties: nil, infoFlagsOut: nil) { [weak self] status, _, sample in
                guard let self, status == noErr, let sample else { return }
                self.storeVideo(sample, generation: frameGeneration)
            }
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self, self.active, self.audioEnabled else { return }
            var copy: CMSampleBuffer?
            _ = CMSampleBufferCreateCopy(allocator: kCFAllocatorDefault, sampleBuffer: sampleBuffer, sampleBufferOut: &copy)
            guard let copy else { return }
            self.lock.lock()
            self.audio.append(copy)
            self.trimAudioLocked()
            self.lock.unlock()
        }
    }

    func capturePairedMovie(assetIdentifier: String, shutterPTS: CMTime, orientation: RecordingOrientation,
                            directory: URL, mirrored: Bool = false) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.active else {
                    continuation.resume(throwing: NSError(domain: "Halation65.LivePhoto", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "实况照片缓冲未就绪"]))
                    return
                }
                let now = shutterPTS.seconds
                let capture = PendingCapture(
                    assetIdentifier: assetIdentifier, shutterPTS: shutterPTS, orientation: orientation,
                    mirrored: mirrored, directory: directory, reply: continuation,
                    deadline: now + LivePhotoRingPolicy.postRollSeconds,
                    timeoutAt: now + 2.5)
                self.pendingCaptures.append(capture)
                let captureID = capture.id
                self.queue.asyncAfter(deadline: .now() + LivePhotoRingPolicy.postRollSeconds) {
                    self.finishPendingIfNeeded(id: captureID, force: false)
                }
                self.queue.asyncAfter(deadline: .now() + 2.5) {
                    self.finishPendingIfNeeded(id: captureID, force: true)
                }
            }
        }
    }

    private func createSession() {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: Int(frameCrop.width),
            kCVPixelBufferHeightKey: Int(frameCrop.height),
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        var createdPool: CVPixelBufferPool?
        let poolStatus = CVPixelBufferPoolCreate(nil,
            [kCVPixelBufferPoolMinimumBufferCountKey: 4] as CFDictionary,
            attributes as CFDictionary, &createdPool)
        var createdSession: VTCompressionSession?
        let sessionStatus = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(frameCrop.width), height: Int32(frameCrop.height),
            codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &createdSession)
        guard poolStatus == kCVReturnSuccess, let createdPool,
              sessionStatus == noErr, let createdSession else {
            if let createdSession { VTCompressionSessionInvalidate(createdSession) }
            return
        }
        _ = VTSessionSetProperty(createdSession, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        _ = VTSessionSetProperty(createdSession, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        _ = VTSessionSetProperty(createdSession, key: kVTCompressionPropertyKey_AverageBitRate, value: 6_000_000 as CFNumber)
        _ = VTSessionSetProperty(createdSession, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 15 as CFNumber)
        _ = VTSessionSetProperty(createdSession, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 0.5 as CFNumber)
        _ = VTSessionSetProperty(createdSession, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        _ = VTSessionSetProperty(createdSession, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        _ = VTSessionSetProperty(createdSession, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        _ = VTSessionSetProperty(createdSession, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        VTCompressionSessionPrepareToEncodeFrames(createdSession)
        lock.lock()
        pool = createdPool
        session = createdSession
        active = true
        video.removeAll()
        audio.removeAll()
        lock.unlock()
    }

    private func tearDown() {
        let cancelled = pendingCaptures
        pendingCaptures.removeAll()
        for pending in cancelled {
            pending.reply.resume(throwing: NSError(domain: "Halation65.LivePhoto", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "实况照片已取消"]))
        }
        lock.lock()
        active = false
        generation &+= 1
        let oldSession = session
        let oldPool = pool
        session = nil
        pool = nil
        video.removeAll()
        audio.removeAll()
        lock.unlock()
        if let oldSession { VTCompressionSessionInvalidate(oldSession) }
        if let oldPool { CVPixelBufferPoolFlush(oldPool, .excessBuffers) }
    }

    private func storeVideo(_ sample: CMSampleBuffer, generation: UInt64) {
        var copy: CMSampleBuffer?
        _ = CMSampleBufferCreateCopy(allocator: kCFAllocatorDefault, sampleBuffer: sample, sampleBufferOut: &copy)
        guard let copy else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(copy).seconds
        lock.lock()
        guard active, self.generation == generation else { lock.unlock(); return }
        video.append(EncodedFrame(sample: copy, pts: pts, isIDR: Self.isIDR(copy)))
        let cutoff = pts - LivePhotoRingPolicy.maxBufferSeconds
        if let start = LivePhotoRingPolicy.trimToKeyFrame(video.map { ($0.pts, $0.isIDR) }, cutoff: cutoff), start > 0 {
            video.removeFirst(start)
        }
        trimAudioLocked()
        lock.unlock()
        queue.async { self.finishPendingIfNeeded(id: nil, force: false) }
    }

    private func trimAudioLocked() {
        guard let last = video.last?.pts ?? audio.last.map({ CMSampleBufferGetPresentationTimeStamp($0).seconds }) else { return }
        let cutoff = last - LivePhotoRingPolicy.maxBufferSeconds
        audio.removeAll { CMSampleBufferGetPresentationTimeStamp($0).seconds < cutoff }
    }

    private func finishPendingIfNeeded(id: UUID?, force: Bool) {
        guard !pendingCaptures.isEmpty else { return }
        lock.lock()
        let lastPTS = video.last?.pts ?? pendingCaptures.last!.shutterPTS.seconds
        let videoSnapshot = video
        let audioSnapshot = audio
        let session = session
        lock.unlock()
        let ready = pendingCaptures.filter { pending in
            if let id, pending.id != id { return false }
            return force || lastPTS >= pending.deadline || lastPTS >= pending.timeoutAt
        }
        guard !ready.isEmpty else { return }
        let readyIDs = Set(ready.map(\.id))
        pendingCaptures.removeAll { readyIDs.contains($0.id) }
        if let session {
            _ = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        }
        for capture in ready {
            muxQueue.async {
                do {
                    capture.reply.resume(returning: try self.mux(
                        capture, videoSnapshot: videoSnapshot, audioSnapshot: audioSnapshot))
                } catch {
                    capture.reply.resume(throwing: error)
                }
            }
        }
        if pendingCaptures.isEmpty && teardownWhenIdle {
            teardownWhenIdle = false
            tearDown()
        }
    }

    private func mux(_ pending: PendingCapture, videoSnapshot: [EncodedFrame], audioSnapshot: [CMSampleBuffer]) throws -> URL {
        let shutter = pending.shutterPTS.seconds
        let startTime = shutter - LivePhotoRingPolicy.preRollSeconds
        let endTime = shutter + LivePhotoRingPolicy.postRollSeconds
        let window = videoSnapshot.filter { $0.pts <= endTime + 0.05 }
        let start = LivePhotoRingPolicy.trimToKeyFrame(window.map { ($0.pts, $0.isIDR) }, cutoff: startTime) ?? 0
        let frames = Array(window.dropFirst(start)).filter { $0.pts <= endTime + 0.05 }
        let fallbackShutter = videoSnapshot.last?.pts ?? shutter
        guard !frames.isEmpty,
              let first = frames.first, let last = frames.last,
              let format = CMSampleBufferGetFormatDescription(first.sample) else {
            if !videoSnapshot.isEmpty {
                throw NSError(domain: "Halation65.LivePhoto", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "实况视频缓冲不足 (shutter=\(fallbackShutter))"])
            }
            throw NSError(domain: "Halation65.LivePhoto", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "实况视频缓冲不足"])
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        let unique = UUID().uuidString.prefix(8)
        let url = pending.directory.appendingPathComponent("H65_LIVE_\(formatter.string(from: Date()))_\(unique).mov")
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let contentID = AVMutableMetadataItem()
        contentID.key = "com.apple.quicktime.content.identifier" as NSString
        contentID.keySpace = AVMetadataKeySpace(rawValue: "mdta")
        contentID.value = pending.assetIdentifier as NSString
        contentID.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [contentID]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        videoInput.expectsMediaDataInRealTime = false
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        let matrix = pending.orientation.matrix(width: Double(dimensions.width), height: Double(dimensions.height),
                                                mirrored: pending.mirrored)
        videoInput.transform = CGAffineTransform(a: CGFloat(matrix[0]), b: CGFloat(matrix[1]),
                                                 c: CGFloat(matrix[2]), d: CGFloat(matrix[3]),
                                                 tx: CGFloat(matrix[4]), ty: CGFloat(matrix[5]))
        guard writer.canAdd(videoInput) else {
            throw NSError(domain: "Halation65.LivePhoto", code: 4,
                userInfo: [NSLocalizedDescriptionKey: "无法创建实况视频"])
        }
        writer.add(videoInput)
        var audioInput: AVAssetWriterInput?
        let audioSamples = audioSnapshot.filter {
            let pts = CMSampleBufferGetPresentationTimeStamp($0).seconds
            return pts >= first.pts && pts <= last.pts + 0.05
        }
        if let firstAudio = audioSamples.first, let audioFormat = CMSampleBufferGetFormatDescription(firstAudio) {
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(audioFormat)?.pointee
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: asbd?.mSampleRate ?? 48_000,
                AVNumberOfChannelsKey: Int(asbd?.mChannelsPerFrame ?? 1),
                AVEncoderBitRateKey: 128_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: audioFormat)
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }
        var metadataInput: AVAssetWriterInput?
        var metadataAdaptor: AVAssetWriterInputMetadataAdaptor?
        if let metaFormat = Self.stillImageTimeFormat() {
            let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: metaFormat)
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                metadataInput = input
                metadataAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
            }
        }
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "Halation65.LivePhoto", code: 4,
                userInfo: [NSLocalizedDescriptionKey: "无法创建实况视频"])
        }
        let sourceStart = CMSampleBufferGetPresentationTimeStamp(first.sample)
        writer.startSession(atSourceTime: sourceStart)
        let stillShutter = min(max(shutter, first.pts), last.pts)
        try Self.appendInterleaved(
            video: frames.map(\.sample), videoInput: videoInput,
            audio: audioSamples, audioInput: audioInput,
            metadataInput: metadataInput, metadataAdaptor: metadataAdaptor,
            stillShutterPTS: stillShutter, writer: writer)
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        if finished.wait(timeout: .now() + 5) == .timedOut {
            writer.cancelWriting()
            throw NSError(domain: "Halation65.LivePhoto", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "实况视频封装超时"])
        }
        guard writer.status == .completed else {
            throw writer.error ?? NSError(domain: "Halation65.LivePhoto", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "实况视频封装失败"])
        }
        return url
    }

    private static func appendInterleaved(
        video: [CMSampleBuffer], videoInput: AVAssetWriterInput,
        audio: [CMSampleBuffer], audioInput: AVAssetWriterInput?,
        metadataInput: AVAssetWriterInput?, metadataAdaptor: AVAssetWriterInputMetadataAdaptor?,
        stillShutterPTS: Double, writer: AVAssetWriter
    ) throws {
        let writerQueue = DispatchQueue(label: "com.halation65.livephoto.writer")
        let group = DispatchGroup()
        group.enter()
        var vi = 0
        var ai = 0
        var avFinished = false
        var metadataDone = false
        let audioCount = audioInput == nil ? 0 : audio.count

        func finishAVGroupIfStalled() {
            guard !avFinished else { return }
            avFinished = true
            group.leave()
        }

        func pump() {
            guard !avFinished else { return }
            guard writer.status == .writing else {
                finishAVGroupIfStalled()
                return
            }
            while writer.status == .writing {
                let hasVideo = vi < video.count
                let hasAudio = audioInput != nil && ai < audio.count
                if !hasVideo && !hasAudio { break }
                let preferAudio = hasAudio && (!hasVideo
                    || CMSampleBufferGetPresentationTimeStamp(audio[ai])
                        <= CMSampleBufferGetPresentationTimeStamp(video[vi]))
                var writeAudio = preferAudio
                var input: AVAssetWriterInput = preferAudio ? audioInput! : videoInput
                var sample = preferAudio ? audio[ai] : video[vi]
                if !input.isReadyForMoreMediaData {
                    if preferAudio {
                        if hasVideo && videoInput.isReadyForMoreMediaData {
                            writeAudio = false
                            input = videoInput
                            sample = video[vi]
                        } else {
                            return
                        }
                    } else if hasAudio && audioInput!.isReadyForMoreMediaData {
                        writeAudio = true
                        input = audioInput!
                        sample = audio[ai]
                    } else {
                        return
                    }
                }
                guard input.append(sample) else {
                    writer.cancelWriting()
                    finishAVGroupIfStalled()
                    return
                }
                if writeAudio { ai += 1 } else { vi += 1 }
            }
            if writer.status != .writing {
                finishAVGroupIfStalled()
                return
            }
            if vi >= video.count && ai >= audioCount {
                avFinished = true
                videoInput.markAsFinished()
                audioInput?.markAsFinished()
                group.leave()
            }
        }

        videoInput.requestMediaDataWhenReady(on: writerQueue) { pump() }
        audioInput?.requestMediaDataWhenReady(on: writerQueue) { pump() }

        if let metadataInput, let metadataAdaptor {
            group.enter()
            metadataInput.requestMediaDataWhenReady(on: writerQueue) {
                guard writer.status == .writing else {
                    if !metadataDone {
                        metadataDone = true
                        group.leave()
                    }
                    return
                }
                guard metadataInput.isReadyForMoreMediaData, !metadataDone else { return }
                let stillItem = AVMutableMetadataItem()
                stillItem.key = "com.apple.quicktime.still-image-time" as NSString
                stillItem.keySpace = AVMetadataKeySpace(rawValue: "mdta")
                stillItem.value = 0 as NSNumber
                stillItem.dataType = kCMMetadataBaseDataType_SInt8 as String
                let stillTime = CMTime(seconds: stillShutterPTS, preferredTimescale: 600)
                let timedGroup = AVTimedMetadataGroup(
                    items: [stillItem],
                    timeRange: CMTimeRange(start: stillTime, duration: CMTime(value: 1, timescale: 30)))
                _ = metadataAdaptor.append(timedGroup)
                metadataInput.markAsFinished()
                metadataDone = true
                group.leave()
            }
        }

        if group.wait(timeout: .now() + 5) == .timedOut {
            writer.cancelWriting()
            throw NSError(domain: "Halation65.LivePhoto", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "实况视频写入超时"])
        }
        guard writer.status == .writing || writer.status == .completed else {
            throw writer.error ?? NSError(domain: "Halation65.LivePhoto", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "实况视频写入失败"])
        }
    }

    private static func isIDR(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else { return true }
        if let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool { return !notSync }
        return true
    }

    private static func stillImageTimeFormat() -> CMFormatDescription? {
        let spec: [CFString: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: "mdta/com.apple.quicktime.still-image-time" as CFString,
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_SInt8
        ]
        var description: CMFormatDescription?
        _ = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &description)
        return description
    }
}