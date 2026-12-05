import Foundation

// Step 2 flow-control foundation. The existing Metal encoder uses this directly;
// shader/PSO ownership stays in that encoder until the following M2 steps.
final class MetalRenderer: @unchecked Sendable {
    private let inFlightSemaphore = DispatchSemaphore(value: 3)
    // Access on the renderer's serial encoding/completion queue only.
    var wakeGate = WakePresentationGate()
    func tryBeginFrame() -> Bool { inFlightSemaphore.wait(timeout: .now()) == .success }
    func endFrame() { inFlightSemaphore.signal() }
}
