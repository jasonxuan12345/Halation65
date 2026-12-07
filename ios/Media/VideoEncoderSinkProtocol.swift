import CoreMedia
import CoreVideo

enum VideoEncodingProfile: Equatable {
    case hevc10BitSDR_1_1_1(width: Int, height: Int, fps: Int)
    case hevc8BitSDR_1_1_1(width: Int, height: Int, fps: Int)

    var dimensions: (width: Int, height: Int, fps: Int) {
        switch self {
        case let .hevc10BitSDR_1_1_1(w, h, fps), let .hevc8BitSDR_1_1_1(w, h, fps):
            return (w, h, fps)
        }
    }
    var is10Bit: Bool {
        if case .hevc10BitSDR_1_1_1 = self { return true }
        return false
    }
    var pixelFormat: OSType {
        is10Bit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }
    var baseBitRate: Int {
        let d = dimensions
        return Int((d.fps > 30 ? 90_000_000.0 : 60_000_000.0) *
            Double(d.width) * Double(d.height) / (3840.0 * 2160.0))
    }
    var isValid: Bool {
        let d = dimensions
        return d.width > 0 && d.height > 0 && d.width <= 8192 && d.height <= 8192 &&
            d.width.isMultiple(of: 2) && d.height.isMultiple(of: 2) && (1...120).contains(d.fps)
    }
}

// All control, encode, flush and invalidation calls belong to encodeDispatchQueue,
// never the main thread, GPU completion thread or writerQueue. Output callbacks
// run on VideoToolbox threads and must only enqueue work (never sync back).
protocol VideoEncoderSinkProtocol: AnyObject {
    var onEncodedSampleBuffer: ((CMSampleBuffer, Bool) -> Void)? { get set }
    var onEncodingError: ((Error) -> Void)? { get set }
    func prewarm(profile: VideoEncodingProfile) throws
    func encode(pixelBuffer: CVPixelBuffer, pts: CMTime, duration: CMTime, forceKeyFrame: Bool) throws
    func setPrioritizeEncodingSpeed(_ enabled: Bool) -> Bool
    func setTargetBitRateScale(_ scale: Double)
    func flushPendingFrames(until pts: CMTime) throws
    func invalidate()
}

enum MediaEncoderError: Error {
    case invalidProfile, notPrewarmed, invalidFrame, invalidTiming, tooManyPendingFrames
    case coreVideo(CVReturn)
    case videoToolbox(operation: String, status: OSStatus)
}

enum VideoChromaLocation {
    // Center is provisional until the Step 2 hardware pass-through measurement.
    case center, left
    var attachment: CFString {
        self == .center ? kCVImageBufferChromaLocation_Center : kCVImageBufferChromaLocation_Left
    }
}

enum VideoSDRAttachments {
    static func apply(to buffer: CVPixelBuffer, chroma: VideoChromaLocation) {
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
            (kCVImageBufferChromaLocationTopFieldKey, chroma.attachment),
            (kCVImageBufferChromaLocationBottomFieldKey, chroma.attachment)
        ] {
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
    }
}
