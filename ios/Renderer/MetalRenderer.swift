import Foundation
#if os(iOS)
import Metal
import CoreMedia
#endif

enum DisplaySurfaceMode: String, Codable, CaseIterable {
    case sdr, extendedLinear
}

// Pure policy shared by the live encoder and host regression. 0.032 is a
// presentation minimum, never a wall-clock admission threshold for 59.94 input.
struct DisplayPowerState {
    static let minimumDuration = 0.032
    static let transitionSeconds = 1.5
    private(set) var limited = false
    private(set) var cinema = false
    private var startTime = 0.0
    private var start = SIMD2<Float>(2, 1)
    private var target = SIMD2<Float>(2, 1)

    func values(at time: Double) -> SIMD2<Float> {
        let t = Float(min(1, max(0, (time - startTime) / Self.transitionSeconds)))
        let smooth = t * t * (3 - 2 * t)
        return start + (target - start) * smooth
    }

    mutating func update(limited: Bool, cinema: Bool, at time: Double) {
        guard self.limited != limited || self.cinema != cinema else { return }
        start = values(at: time)
        target = SIMD2(limited || cinema ? 1 : 2, cinema ? 0.3 : 1)
        startTime = time
        self.limited = limited
        self.cinema = cinema
    }

    func skipsRecordingPreview(sequence: UInt32, captureFPS: Int) -> Bool {
        limited && captureFPS == 60 && (sequence & 1) == 1
    }
}

// Flow-control foundation used directly by the live Metal encoder. M3's
// recording admission is independent: dropping an encode lease must not spend
// a preview permit or clear forceNextIDR. The actual GPU/VT lease handoff is
// M3VideoRenderHandoff, called by M0ProbeRenderer's command completion handler.
final class MetalRenderer: @unchecked Sendable {
#if os(iOS)
    // Invoke inside addCompletedHandler, before releasing the GPU frame slot.
    // No MTLBuffer, pointer or ring index is dispatched to controlQueue.
    func copyHistogram(_ buffer: MTLBuffer, pts: CMTime,
                       context: ExposureAEController.Context?, controller: ExposureAEController?) -> [UInt32] {
        precondition(buffer.length >= 1024)
        let ptr = buffer.contents().bindMemory(to: UInt32.self, capacity: 256)
        let counts = Array(UnsafeBufferPointer(start: ptr, count: 256))
        if let context { controller?.submit(counts: counts, pts: pts, context: context) }
        return counts
    }
#endif
    private let inFlightSemaphore = DispatchSemaphore(value: 3)
    // Access on the renderer's serial encoding/completion queue only.
    var wakeGate = WakePresentationGate()
    func tryBeginFrame() -> Bool { inFlightSemaphore.wait(timeout: .now()) == .success }
    func endFrame() { inFlightSemaphore.signal() }
}
