import Foundation

enum CameraThermalState: Int, Codable, CaseIterable, Comparable {
    case nominal, fair, serious, critical
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

struct EffectivePreviewPowerPolicy: Equatable, Codable {
    var divisor = 1
    var dim: Float = 1
    var hudOpacity: Float = 1
    var edrCap: Float = 2
    var serious1Tap = false
    var recordingAllowed = true
    var deepSleepSeconds: Double = 45
    var minimumPresentDuration: Double = 0
}

enum PreviewPowerPolicyResolver {
    static func resolve(fps: Int, thermal: CameraThermalState, tripod: Bool) -> EffectivePreviewPowerPolicy {
        var p = EffectivePreviewPowerPolicy()
        let serious = thermal >= .serious
        let thermalDivisor: Int = {
            switch thermal {
            case .nominal: return 1
            case .fair: return fps >= 30 ? 2 : 1
            case .serious, .critical: return fps == 60 ? 3 : 2
            }
        }()
        let tripodDivisor = tripod ? (fps == 60 ? 4 : 2) : 1
        p.divisor = max(thermalDivisor, tripodDivisor)
        p.dim = min(serious ? 0.75 : 1, tripod ? 0.30 : 1)
        p.hudOpacity = min(serious ? 0.75 : 1, tripod ? 0.25 : 1)
        p.edrCap = thermal >= .fair || tripod ? 1 : 2
        p.serious1Tap = serious
        p.recordingAllowed = thermal != .critical
        p.deepSleepSeconds = serious ? 15 : 45
        if p.divisor > 1 {
            switch (fps, p.divisor) {
            case (60, 2): p.minimumPresentDuration = 0.030
            case (60, 3): p.minimumPresentDuration = 0.046
            case (60, 4), (30, 2): p.minimumPresentDuration = 0.062
            case (24, 2): p.minimumPresentDuration = 0.078
            default: p.minimumPresentDuration = max(0, Double(p.divisor) / Double(max(1, fps)) - 0.004)
            }
        }
        return p
    }
}

// Retarget from the current interpolated value, including interrupted ramps.
struct PreviewPowerRamp {
    private var start = SIMD3<Float>(2, 1, 1)
    private var target = SIMD3<Float>(2, 1, 1)
    private var time = 0.0
    private var duration = 1.5
    func values(at now: Double) -> SIMD3<Float> {
        let t = Float(min(1, max(0, (now - time) / duration)))
        return start + (target - start) * (t * t * (3 - 2 * t))
    }
    mutating func update(_ p: EffectivePreviewPowerPolicy, at now: Double) {
        let next = SIMD3(p.edrCap, p.dim, p.hudOpacity)
        guard next != target else { return }
        start = values(at: now); duration = next.y > start.y || next.z > start.z ? 0.25 : 1.5
        target = next; time = now
    }
}
