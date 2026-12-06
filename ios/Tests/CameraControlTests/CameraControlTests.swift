import XCTest
@testable import Halation65M0

final class CameraControlTests: XCTestCase {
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
