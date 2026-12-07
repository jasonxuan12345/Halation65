import XCTest
#if H65_LIVE_UI
@testable import Halation65UI
#else
@testable import Halation65M0
#endif

final class CameraControlTests: XCTestCase {
    func testS9BlackAndNegativeLogToeHaveBoundedError() {
        for mode in AEInputMode.allCases {
            let scenes = [0.0, -0.05641088].map {
                AELinearPercentiles(p25: -0.05, p50: $0, p75: 0.001, p95: 0.01, p98: 0.02, p99: 0.05)
            } + [AELinearPercentiles(p50: 0, p95: 0, p99: 0)]
            for scene in scenes {
                let error = AEMeter.s9Error(scene, mode: mode)
                XCTAssertTrue(error.isFinite)
                XCTAssertGreaterThan(error, 0)
                XCTAssertLessThan(error, 45)
            }
        }
    }

    func testS9ScaleCovarianceAndHighlightProtection() {
        XCTAssertEqual(AEInputMode.hlg.linearize(0.75), 1, accuracy: 1e-7)
        XCTAssertEqual(AEInputMode.hlg.linearize(0.378), 0.18, accuracy: 0.0003)
        XCTAssertEqual(AEInputMode.bt1886.linearize(0.5), pow(0.5, 2.2) * 1.283, accuracy: 1e-9)
        for mode in AEInputMode.allCases {
            let scene = AELinearPercentiles(p25: 0.08, p50: 0.18, p75: 0.23, p95: 0.5, p98: 0.7, p99: 1)
            let baseline = AEMeter.s9Error(scene, mode: mode)
            XCTAssertLessThan(abs(baseline), 0.8)
            var previous = Double.infinity
            for i in -400...400 {
                let ev = Double(i) / 20, scale = exp2(ev)
                let l = AELinearPercentiles(p25: scene.p25 * scale, p50: scene.p50 * scale, p75: scene.p75 * scale,
                                           p95: scene.p95 * scale, p98: scene.p98 * scale, p99: scene.p99 * scale)
                let error = AEMeter.s9Error(l, mode: mode)
                XCTAssertLessThan(error, previous)
                XCTAssertEqual(error, baseline - ev, accuracy: 1e-10)
                previous = error
            }
            let night = AELinearPercentiles(p25: 0.005, p50: 0.01, p75: 0.02, p95: 0.1, p98: 0.2, p99: 5)
            let noPoint = AELinearPercentiles(p25: 0.005, p50: 0.01, p75: 0.02, p95: 0.1, p98: 0.2, p99: 0.2)
            XCTAssertGreaterThan(AEMeter.s9Error(night, mode: mode), 0)
            XCTAssertEqual(AEMeter.s9Error(night, mode: mode), AEMeter.s9Error(noPoint, mode: mode))
            let bright = AELinearPercentiles(p25: 0.08, p50: 0.2, p75: 0.3, p95: 1.2, p98: 1.6, p99: 2)
            XCTAssertLessThan(AEMeter.s9Error(bright, mode: mode), -0.4)
        }
    }
    func testEpochRejectsInFlightTargetsUnderConcurrentRecordingTriggers() {
        let ae = ExposureAEController()
        ae.setActive(true)
        let old = ae.configure(mode: .appleLog, fps: 60,
            limits: AEHardwareLimits(minISO: 25, maxISO: 1600, minSeconds: 1/10000, maxSeconds: 1/60),
            initial: AEExposure(seconds: 1/100, iso: 100))
        DispatchQueue.concurrentPerform(iterations: 1000) { _ in _ = ae.setRecording(true) }
        XCTAssertNotNil(ae.recordingToken)
        XCTAssertFalse(ae.accepts(old))
        XCTAssertFalse(ae.claimHardwareTarget(AEExposure(seconds: 1/100, iso: 200), context: old))
        ae.setRecording(false)
        XCTAssertFalse(ae.accepts(old))
    }
    func testWarmthAndWhiteBalanceNeverEmitNonfiniteValues() {
        let sample = CameraIlluminanceSample(aperture: 2, shutterSeconds: 1/50, iso: 800, cctKelvin: 2700)
        XCTAssertEqual(IlluminanceCCTGate.sceneEV100(sample, ndStops: 4)! - IlluminanceCCTGate.sceneEV100(sample, ndStops: 0)!, 4, accuracy: 1e-8)
        var wb = CameraWhiteBalanceSanitizer()
        let calibrated = CameraWhiteBalanceSanitizer.Gains(red: 2, green: 1.1, blue: 1.8)
        XCTAssertEqual(wb.sanitize(.init(red: .nan, green: .infinity, blue: 0), maximum: 4, calibration5500K: { calibrated }), calibrated)
    }
    func testArbitrationAndWakeRamp() {
        let dark = PreviewPowerPolicyResolver.resolve(fps: 60, thermal: .serious, tripod: true)
        XCTAssertEqual(dark.divisor, 4); XCTAssertEqual(dark.dim, 0.3)
        var ramp = PreviewPowerRamp(); ramp.update(dark, at: 0)
        let wake = PreviewPowerPolicyResolver.resolve(fps: 60, thermal: .serious, tripod: false)
        ramp.update(wake, at: 2)
        XCTAssertEqual(ramp.values(at: 2.25).y, 0.75, accuracy: 1e-6)
        XCTAssertEqual(wake.divisor, 3)
    }
    func testNightExposureErrorIsMonotonic() {
        var previous = Double.infinity
        for i in -100...100 {
            let scale = exp2(Double(i) / 20)
            let error = AEMeter.error(AELinearPercentiles(p50: 0.005 * scale, p95: 0.03 * scale, p99: 3 * scale), target: 2.04)
            XCTAssertLessThanOrEqual(error, previous + 1e-10)
            previous = error
        }
        let meter = AEMeter(mode: .appleLog)
        var bins = [UInt32](repeating: 0, count: 256)
        bins[50] = 950; bins[200] = 40; bins[250] = 10
        XCTAssertNotNil(meter.percentiles(bins))
        for mode in AEInputMode.allCases {
            let lut = AEMeter(mode: mode).binToLinearLUT
            XCTAssertTrue(zip(lut, lut.dropFirst()).allSatisfy { $0.0 < $0.1 })
        }
    }
}
