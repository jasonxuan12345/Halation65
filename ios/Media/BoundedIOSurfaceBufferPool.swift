import CoreVideo
import Foundation
import UIKit

final class BoundedIOSurfaceBufferPool {
    static let minimumBufferCount = 4
    static let maximumBufferCount = 6
    let profile: VideoEncodingProfile
    let chromaLocation: VideoChromaLocation
    private let pool: CVPixelBufferPool
    private let auxiliaryAttributes: CFDictionary
    private var backgroundObserver: NSObjectProtocol?

    // Supply a gate that becomes true only AFTER capture/GPU/VT draining.
    // Missing a gate deliberately disables automatic flush; explicit flush is
    // still available to the lifecycle owner after its stop barrier.
    init(profile: VideoEncodingProfile, chromaLocation: VideoChromaLocation = .center,
         notificationCenter: NotificationCenter = .default,
         isRecordingFullyStopped: (() -> Bool)? = nil,
         diagnosticCapacity: Int? = nil, sourcePool: CVPixelBufferPool? = nil) throws {
        guard profile.isValid else { throw MediaEncoderError.invalidProfile }
        self.profile = profile
        self.chromaLocation = chromaLocation
        let capacity = diagnosticCapacity.map { min(10, max(4, $0)) } ?? Self.maximumBufferCount
        auxiliaryAttributes = [kCVPixelBufferPoolAllocationThresholdKey: capacity] as CFDictionary
        let d = profile.dimensions
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: profile.pixelFormat,
            kCVPixelBufferWidthKey: d.width, kCVPixelBufferHeightKey: d.height,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        var result: CVPixelBufferPool?
        let status = sourcePool == nil ? CVPixelBufferPoolCreate(nil,
            [kCVPixelBufferPoolMinimumBufferCountKey: Self.minimumBufferCount] as CFDictionary,
            attributes as CFDictionary, &result) : kCVReturnSuccess
        if let sourcePool { result = sourcePool }
        guard status == kCVReturnSuccess, let result else { throw MediaEncoderError.coreVideo(status) }
        pool = result
        observerCenter = notificationCenter
        if let isRecordingFullyStopped {
            backgroundObserver = notificationCenter.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
            ) { [weak self] _ in
                if isRecordingFullyStopped() { self?.flushAfterRecordingStopped() }
            }
        }
    }
    var attributeDescription: String { String(describing: CVPixelBufferPoolGetPixelBufferAttributes(pool)) }
    private let observerCenter: NotificationCenter
    deinit {
        if let backgroundObserver { observerCenter.removeObserver(backgroundObserver) }
    }

    // The only allocation entry point. Threshold exhaustion is normal backpressure;
    // other failures remain errors and must not be disguised as routine drops.
    func acquire() throws -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool,
            auxiliaryAttributes, &pixelBuffer)
        if status == kCVReturnWouldExceedAllocationThreshold { return nil }
        guard status == kCVReturnSuccess, let pixelBuffer else { throw MediaEncoderError.coreVideo(status) }
        guard CVPixelBufferGetIOSurface(pixelBuffer) != nil else { throw MediaEncoderError.invalidFrame }
        VideoSDRAttachments.apply(to: pixelBuffer, chroma: chromaLocation)
        return pixelBuffer
    }

    func flushAfterRecordingStopped() {
        CVPixelBufferPoolFlush(pool, .excessBuffers)
    }
}
