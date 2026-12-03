import Foundation
import QuartzCore

// All producer work (including timer handlers) is serialized by queue.
final class M0LutStressRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.halation65.m0.bake", qos: .userInitiated)
    private let ring: LutTextureRing
    init(ring: LutTextureRing) { self.ring = ring }

    func bake(tier: CaptureTier, strength: Float) async -> LutTextureRing.BakeResult {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.ring.bake(tier: tier, whiteBalance: strength)) }
        }
    }

    func sweep(tier: CaptureTier) async -> StressTelemetry {
        await withCheckedContinuation { continuation in
            queue.async {
                var stats = StressTelemetry()
                stats.running = true
                var timings: [Double] = []
                var intervals: [Double] = []
                timings.reserveCapacity(600)
                intervals.reserveCapacity(600)
                let start = CACurrentMediaTime()
                var last = start
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now(), repeating: 1.0/60.0, leeway: .milliseconds(1))
                timer.setEventHandler {
                    let now = CACurrentMediaTime()
                    intervals.append((now-last)*1000)
                    last = now
                    stats.ticks += 1
                    let strength = Float(sin((now-start) * .pi * 2 * 2))
                    let result = self.ring.bake(tier: tier, whiteBalance: strength)
                    if result.contended { stats.slotContentionAttempts += 1 }
                    else { timings.append(result.milliseconds) }
                    if result.published { stats.published += 1 }
                    if result.status != 0 { stats.bakeErrors += 1 }
                }
                timer.resume()
                self.queue.asyncAfter(deadline: .now()+10) {
                    timer.cancel()
                    stats.running = false
                    stats.completed = true
                    stats.elapsedSeconds = CACurrentMediaTime()-start
                    stats.bakeMS = TimingDistribution(timings)
                    stats.tickIntervalMS = TimingDistribution(Array(intervals.dropFirst()))
                    continuation.resume(returning: stats)
                }
            }
        }
    }
}
