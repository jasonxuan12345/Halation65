import CoreMedia
import CoreVideo
import VideoToolbox

// A session-shaped seam lets native CI exercise the production sink's recovery
// without requiring a hardware HEVC encoder in a virtualized runner.
protocol VideoCompressionSessionDriver: AnyObject {
    var sourcePixelBufferPool: CVPixelBufferPool? { get }
    func create(profile: VideoEncodingProfile) -> OSStatus
    func setProperty(_ key: CFString, _ value: CFTypeRef) -> OSStatus
    func copyProperty(_ key: CFString) -> (OSStatus, CFTypeRef?)
    func prepare() -> OSStatus
    func encode(_ buffer: CVPixelBuffer, pts: CMTime, duration: CMTime,
                keyFrame: Bool, output: @escaping VTCompressionOutputHandler) -> OSStatus
    func complete(until pts: CMTime) -> OSStatus
    func invalidate()
}

extension VideoCompressionSessionDriver {
    var sourcePixelBufferPool: CVPixelBufferPool? { nil }
}

final class VTCompressionSessionDriver: VideoCompressionSessionDriver {
    private var session: VTCompressionSession?
    var sourcePixelBufferPool: CVPixelBufferPool? { session.flatMap { VTCompressionSessionGetPixelBufferPool($0) } }
    func create(profile: VideoEncodingProfile) -> OSStatus {
        let d = profile.dimensions
        var specification: CFDictionary?
        if #available(iOS 17.4, *) {
            specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: profile.pixelFormat,
            kCVPixelBufferWidthKey: d.width, kCVPixelBufferHeightKey: d.height,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        return VTCompressionSessionCreate(allocator: nil, width: Int32(d.width), height: Int32(d.height),
            codecType: kCMVideoCodecType_HEVC, encoderSpecification: specification,
            imageBufferAttributes: attributes as CFDictionary, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session)
    }
    func setProperty(_ key: CFString, _ value: CFTypeRef) -> OSStatus {
        guard let session else { return kVTInvalidSessionErr }
        return VTSessionSetProperty(session, key: key, value: value)
    }
    func copyProperty(_ key: CFString) -> (OSStatus, CFTypeRef?) {
        guard let session else { return (kVTInvalidSessionErr, nil) }
        var result: Unmanaged<CFTypeRef>?
        let status = withUnsafeMutablePointer(to: &result) {
            VTSessionCopyProperty(session, key: key, allocator: nil, valueOut: UnsafeMutableRawPointer($0))
        }
        return (status, result?.takeRetainedValue())
    }
    func prepare() -> OSStatus {
        guard let session else { return kVTInvalidSessionErr }
        return VTCompressionSessionPrepareToEncodeFrames(session)
    }
    func encode(_ buffer: CVPixelBuffer, pts: CMTime, duration: CMTime,
                keyFrame: Bool, output: @escaping VTCompressionOutputHandler) -> OSStatus {
        guard let session else { return kVTInvalidSessionErr }
        return VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: pts,
            duration: duration,
            frameProperties: keyFrame ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil,
            infoFlagsOut: nil, outputHandler: output)
    }
    func complete(until pts: CMTime) -> OSStatus {
        guard let session else { return kVTInvalidSessionErr }
        return VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: pts)
    }
    func invalidate() {
        if let session { VTCompressionSessionInvalidate(session) }
        // Keep the invalid CF handle until this driver is discarded, so the
        // physical validation probe exercises the native invalid-session path.
    }
    deinit { if let session { VTCompressionSessionInvalidate(session) } }
}
