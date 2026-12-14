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

// Recording master admission is independent of preview drawable backpressure.
// Preview-only still uses the zero-timeout 3-slot gate; a recording frame
// never spends an inFlightDrop on nextDrawable or a divisor 3→1 burst.
struct RecordingPreviewGate {
    static let slotCount = 3
    static let recordingSlotWaitMS = 20

    static func shouldDropCameraFrame(recording: Bool, admitted: Bool) -> Bool {
        !admitted && !recording
    }

    static func shouldSkipPreview(
        recording: Bool,
        previewDue: Bool,
        occupiedSlots: Int,
        pendingPresentations: Int,
        previousDivisor: Int,
        currentDivisor: Int
    ) -> Bool {
        guard recording, previewDue else { return false }
        if occupiedSlots >= 2 { return true }
        if pendingPresentations >= 2 { return true }
        if previousDivisor > 1 && currentDivisor == 1 { return true }
        return false
    }
}

// Flow-control foundation used directly by the live Metal encoder. M3's
// recording admission is independent: dropping an encode lease must not spend
// a preview permit or clear forceNextIDR. GPU completions must signal the
// in-flight gate without hopping onto the serial render queue, so a blocked
// nextDrawable cannot pin the three slots. The actual GPU/VT lease handoff is
// M3VideoRenderHandoff, called by M0ProbeRenderer's command completion handler.
final class MetalRenderer: @unchecked Sendable {
#if os(iOS)
    static func pass0AHistogramStride(activeCaptureFPS: Int) -> UInt32 {
        activeCaptureFPS <= 30 ? 2 : 4
    }

    // Invoke inside addCompletedHandler, before releasing the GPU frame slot.
    // No MTLBuffer, pointer or ring index is dispatched to controlQueue.
    func copyHistogram(_ buffer: MTLBuffer, pts: CMTime,
                       context: ExposureAEController.Context?, controller: ExposureAEController?,
                       spotBuffer: MTLBuffer? = nil, gridBuffer: MTLBuffer? = nil,
                       actualExposureProduct: Double? = nil) -> [UInt32] {
        precondition(buffer.length >= 1024)
        let ptr = buffer.contents().bindMemory(to: UInt32.self, capacity: 256)
        let counts = Array(UnsafeBufferPointer(start: ptr, count: 256))
        let spotCounts: [UInt32]? = spotBuffer.map {
            precondition($0.length >= 1024)
            return Array(UnsafeBufferPointer(start: $0.contents().bindMemory(to: UInt32.self, capacity: 256), count: 256))
        }
        let grid: [SIMD4<Float>]? = gridBuffer.map {
            let count = MicroPyramidResources.awbGridCount
            precondition($0.length >= count * MemoryLayout<SIMD4<Float>>.stride)
            return Array(UnsafeBufferPointer(start: $0.contents().bindMemory(to: SIMD4<Float>.self, capacity: count), count: count))
        }
        if let context {
            controller?.submit(counts: counts, pts: pts, context: context, spotCounts: spotCounts, grid: grid,
                               actualExposureProduct: actualExposureProduct)
        }
        return counts
    }
#endif
    private let inFlightSemaphore = DispatchSemaphore(value: RecordingPreviewGate.slotCount)
    // Access on the renderer's serial encoding/completion queue only.
    var wakeGate = WakePresentationGate()
    func tryBeginFrame() -> Bool { inFlightSemaphore.wait(timeout: .now()) == .success }
    func waitForRecordingSlot() -> Bool {
        inFlightSemaphore.wait(timeout: .now() + .milliseconds(RecordingPreviewGate.recordingSlotWaitMS)) == .success
    }
    func endFrame() { inFlightSemaphore.signal() }
}
