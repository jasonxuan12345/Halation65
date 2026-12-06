import Foundation

struct TripodCinemaDimController {
    private(set) var dimmed = false
    private var lastTouch = 0.0
    private var stationarySince: Double?
    private var lastSample: Double?
    private var movingSamples = 0
    mutating func wake(at now: Double) {
        dimmed = false; lastTouch = now; stationarySince = nil; movingSamples = 0
    }
    mutating func update(recording: Bool, at now: Double, sampleTime: Double?, magnitude: Double?, delay: Double = 30) {
        guard recording else { wake(at: now); lastSample = nil; return }
        guard let sampleTime, let magnitude, magnitude.isFinite, now >= sampleTime, now - sampleTime < 0.5 else {
            stationarySince = nil; movingSamples = 0; return
        }
        guard sampleTime != lastSample else { return }
        if let previous = lastSample, sampleTime - previous > 0.5 { stationarySince = nil; movingSamples = 0 }
        lastSample = sampleTime
        if magnitude > 0.15 {
            movingSamples += 1; stationarySince = nil
            if dimmed && movingSamples >= 2 { wake(at: now) }
        } else { movingSamples = 0 }
        if magnitude < 0.03 {
            if stationarySince == nil { stationarySince = sampleTime }
            if now - lastTouch >= delay, now - stationarySince! >= delay { dimmed = true }
        } else { stationarySince = nil }
    }
}

struct ShutterButtonGate {
    private var lastEvent = -Double.infinity
    private var wakeUntil = -Double.infinity
    enum Decision { case ignored, wake, trigger }
    mutating func ended(at now: Double, dimmed: Bool, directStop: Bool = false) -> Decision {
        guard now >= wakeUntil, now - lastEvent >= 0.300 else { return .ignored }
        lastEvent = now
        if dimmed && !directStop { wakeUntil = now + 0.250; return .wake }
        return .trigger
    }
}
