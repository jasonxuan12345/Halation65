import Foundation

struct LensBreathingProfile: Codable, Equatable {
    struct Point: Codable, Equatable { let position: Float; let scale: Float }
    let points: [Point]
    let source: String
    init(points: [Point] = [], source: String = "uncalibrated_identity") {
        // Far endpoint is a normalization reference, not a claim of infinity.
        var unique: [Float: Float] = [0: 1, 1: 1]
        for p in points where p.position.isFinite && p.scale.isFinite && p.position >= 0 && p.position < 1 {
            unique[p.position] = min(1.10, max(0.92, p.scale))
        }
        self.points = unique.keys.sorted().map { Point(position: $0, scale: unique[$0]!) }
        self.source = source
    }
    func scale(at position: Float) -> Float {
        guard position.isFinite else { return 1 }
        let x = min(1, max(0, position))
        for i in 1..<points.count where x <= points[i].position {
            let a = points[i-1], b = points[i]
            let t = (x - a.position) / (b.position - a.position)
            return min(1.10, max(0.92, a.scale + t * (b.scale - a.scale)))
        }
        return 1
    }
}

struct LensBreathingFilter {
    private(set) var value: Float = 1
    private var lastTime: Double?
    private var smoothedPosition: Float = 1
    private var lastRawPosition: Float = 1
    mutating func reset() { value = 1; lastTime = nil; smoothedPosition = 1; lastRawPosition = 1 }
    mutating func update(position: Float, autofocusSupported: Bool, profile: LensBreathingProfile, uptime: Double) -> Float {
        guard autofocusSupported, position.isFinite, uptime.isFinite else { reset(); return 1 }
        let dt = min(1, max(0, uptime - (lastTime ?? uptime)))
        if lastTime == nil {
            lastRawPosition = position
            smoothedPosition = position
        }
        lastTime = uptime
        if abs(position - lastRawPosition) >= 0.006 { lastRawPosition = position }
        smoothedPosition += (lastRawPosition - smoothedPosition) * Float(1 - exp(-dt / 0.09))
        let target = profile.scale(at: smoothedPosition)
        value += (target - value) * Float(1 - exp(-dt / 0.09))
        value = min(1.10, max(0.92, value))
        return value
    }
}

#if canImport(os)
import os

final class StabilizationOpticalSync: @unchecked Sendable {
    struct Snapshot: Sendable {
        var deviceID = ""
        var autofocusSupported = false
        var lensPosition: Float = 1
        var focalScale: Float = 1
        var activeStabilizationMode = -1
        var profileSource = "uncalibrated_identity"
        var nearScale: Float = 1
    }
    private struct State { var snapshot = Snapshot(); var filter = LensBreathingFilter(); var profile = LensBreathingProfile() }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var profiles: [String: LensBreathingProfile] = [:] // sessionQueue only
    init() {
        if let data = UserDefaults.standard.data(forKey: "M4LensBreathingProfiles"),
           let saved = try? JSONDecoder().decode([String: LensBreathingProfile].self, from: data) {
            // Revalidate persisted tables rather than trusting Codable's memberwise decode.
            profiles = saved.mapValues { LensBreathingProfile(points: $0.points, source: $0.source) }
        }
    }
    var snapshot: Snapshot { state.withLock { $0.snapshot } }
    func configure(deviceID: String, autofocusSupported: Bool) {
        let profile = profiles[deviceID] ?? LensBreathingProfile()
        state.withLock {
            $0.filter.reset(); $0.profile = profile
            $0.snapshot = Snapshot(deviceID: deviceID, autofocusSupported: autofocusSupported,
                profileSource: autofocusSupported ? profile.source : "fixed_focus_identity", nearScale: profile.scale(at: 0))
        }
    }
    func setNearFocusScale(_ scale: Float) {
        let id = snapshot.deviceID
        guard !id.isEmpty, scale.isFinite else { return }
        let profile = LensBreathingProfile(points: [.init(position: 0, scale: scale)], source: "user_calibration")
        profiles[id] = profile
        state.withLock { $0.profile = profile; $0.snapshot.profileSource = profile.source; $0.snapshot.nearScale = profile.scale(at: 0) }
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: "M4LensBreathingProfiles") }
    }
    // Transient fixture for the automated test; never overwrite user calibration.
    func useValidationProfile(_ enabled: Bool) {
        let id = snapshot.deviceID
        let profile = enabled ? LensBreathingProfile(points: [.init(position: 0, scale: 1.04)], source: "validation_fixture")
            : (profiles[id] ?? LensBreathingProfile())
        state.withLock {
            $0.profile = profile; $0.filter.reset()
            $0.snapshot.profileSource = $0.snapshot.autofocusSupported ? profile.source : "fixed_focus_identity"
            $0.snapshot.nearScale = profile.scale(at: 0)
        }
    }
    func readBackStabilization(_ rawValue: Int) { state.withLock { $0.snapshot.activeStabilizationMode = rawValue } }
    func sample(position: Float, uptime: Double) {
        state.withLock {
            $0.snapshot.lensPosition = position.isFinite ? min(1, max(0, position)) : 1
            let profile = $0.profile, autofocus = $0.snapshot.autofocusSupported
            let scale = $0.filter.update(position: position, autofocusSupported: autofocus, profile: profile, uptime: uptime)
            $0.snapshot.focalScale = scale
        }
    }
}
#endif
