import AVFoundation
import CoreMedia

enum CaptureModality: String, Sendable {
    case video
    case photo
}

struct RawCapturedPhotoPayload: Sendable {
    let heicFileData: Data
    let resolvedDimensions: CMVideoDimensions
    let livePhotoMovieURL: URL?
    let captureTimestamp: CMTime
}

final class PhotoCaptureOutputController: NSObject {
    let photoOutput = AVCapturePhotoOutput()
    private var inFlightDelegates: [Int64: PhotoCaptureDelegateProxy] = [:]
    private let stateLock = NSLock()

    /// 在 session.beginConfiguration() ... commitConfiguration() 内挂载并锁死最高 24MP/48MP 能力
    func configureInSession(_ session: AVCaptureSession, activeFormat: AVCaptureDevice.Format, prefer48MP: Bool = false) {
        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }

        let supportedDims = activeFormat.supportedMaxPhotoDimensions
        let targetMaxWidth: Int32 = prefer48MP ? 8064 : 5712
        let chosenDim = supportedDims
            .filter { $0.width <= targetMaxWidth }
            .max(by: { ($0.width * $0.height) < ($1.width * $1.height) })
            ?? supportedDims.last
            ?? CMVideoDimensions(width: 4032, height: 3024)

        photoOutput.maxPhotoDimensions = chosenDim
        photoOutput.maxPhotoQualityPrioritization = .quality

        if photoOutput.isResponsiveCaptureSupported {
            photoOutput.isResponsiveCaptureEnabled = true
        }
        if photoOutput.isFastCapturePrioritizationSupported {
            photoOutput.isFastCapturePrioritizationEnabled = true
        }
    }

    func removeFromSession(_ session: AVCaptureSession) {
        if session.outputs.contains(photoOutput) {
            session.removeOutput(photoOutput)
        }
    }

    /// [v1.1 补丁 1] 修复布尔反转与低清预览漏洞：强制预览宽度 >= 1920px 且为 4:3 P3_D65 格式
    static func selectBestPhotoFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        func pick(from candidates: [AVCaptureDevice.Format]) -> AVCaptureDevice.Format? {
            candidates.max(by: { a, b in
                let maxA = a.supportedMaxPhotoDimensions.map { Int($0.width) * Int($0.height) }.max() ?? 0
                let maxB = b.supportedMaxPhotoDimensions.map { Int($0.width) * Int($0.height) }.max() ?? 0
                if maxA != maxB { return maxA < maxB }
                if a.isVideoBinned != b.isVideoBinned { return a.isVideoBinned && !b.isVideoBinned }
                let dimA = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
                let dimB = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                return dimA.width < dimB.width
            })
        }
        func photoCandidates(minPreviewWidth: Int32) -> [AVCaptureDevice.Format] {
            device.formats.filter { format in
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                let is4By3 = abs(Double(dims.width) / Double(max(dims.height, 1)) - (4.0 / 3.0)) < 0.03
                let supports30fps = format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30.0 }
                let supportsP3 = format.supportedColorSpaces.contains(.P3_D65)
                let maxPhotoW = format.supportedMaxPhotoDimensions.map(\.width).max() ?? 0
                return is4By3 && dims.width >= minPreviewWidth && supports30fps && supportsP3 && maxPhotoW >= 4032
            }
        }
        if let best = pick(from: photoCandidates(minPreviewWidth: 1920)) { return best }
        if let fallback = pick(from: photoCandidates(minPreviewWidth: 1440)) { return fallback }
        return device.formats.filter {
            $0.supportedColorSpaces.contains(.P3_D65) && ($0.supportedMaxPhotoDimensions.map(\.width).max() ?? 0) >= 4032
        }.last
    }

    private static func videoRotationAngle(for orientation: RecordingOrientation) -> CGFloat {
        switch orientation {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return 180
        case .landscapeRight: return 0
        }
    }

    func capture24MPPhoto(
        flashMode: AVCaptureDevice.FlashMode = .off,
        mirrored: Bool = false,
        orientation: RecordingOrientation? = nil,
        completion: @escaping (Result<RawCapturedPhotoPayload, Error>) -> Void
    ) {
        let settings: AVCapturePhotoSettings
        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }

        settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        settings.photoQualityPrioritization = .balanced
        if photoOutput.supportedFlashModes.contains(flashMode) {
            settings.flashMode = flashMode
        }

        let uid = settings.uniqueID
        let proxy = PhotoCaptureDelegateProxy(uniqueID: uid) { [weak self] id, result in
            self?.stateLock.lock()
            self?.inFlightDelegates.removeValue(forKey: id)
            self?.stateLock.unlock()
            completion(result)
        }
        stateLock.lock()
        inFlightDelegates[uid] = proxy
        stateLock.unlock()

        if let conn = photoOutput.connection(with: .video) {
            if conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = mirrored
            }
            if let orientation {
                let angle = Self.videoRotationAngle(for: orientation)
                if conn.isVideoRotationAngleSupported(angle) {
                    conn.videoRotationAngle = angle
                }
            }
        }
        photoOutput.capturePhoto(with: settings, delegate: proxy)
    }
}

private final class PhotoCaptureDelegateProxy: NSObject, AVCapturePhotoCaptureDelegate {
    private let uniqueID: Int64
    private let handler: (Int64, Result<RawCapturedPhotoPayload, Error>) -> Void
    private let finishLock = NSLock()
    private var didFinish = false

    init(uniqueID: Int64, handler: @escaping (Int64, Result<RawCapturedPhotoPayload, Error>) -> Void) {
        self.uniqueID = uniqueID
        self.handler = handler
    }

    private func deliverOnce(_ result: Result<RawCapturedPhotoPayload, Error>) {
        finishLock.lock()
        defer { finishLock.unlock() }
        guard !didFinish else { return }
        didFinish = true
        handler(uniqueID, result)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            deliverOnce(.failure(error))
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            deliverOnce(.failure(NSError(domain: "Halation65.M55", code: -101, userInfo: [NSLocalizedDescriptionKey: "Empty HEIC data"])))
            return
        }
        let payload = RawCapturedPhotoPayload(
            heicFileData: data,
            resolvedDimensions: photo.resolvedSettings.photoDimensions,
            livePhotoMovieURL: nil,
            captureTimestamp: photo.timestamp
        )
        deliverOnce(.success(payload))
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        guard let error else { return }
        deliverOnce(.failure(error))
    }
}
