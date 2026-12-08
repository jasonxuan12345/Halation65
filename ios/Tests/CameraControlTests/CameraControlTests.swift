import XCTest
#if H65_LIVE_UI
@testable import Halation65UI
#else
@testable import Halation65M0
#endif

final class CameraControlTests: XCTestCase {
    func testAutoRecordingContinuesAEAndRejectsOldContexts() {
        let ae = ExposureAEController()
        ae.setRecordingLocksExposure(false)
        ae.setActive(true)
        let preview = ae.frameContext!
        DispatchQueue.concurrentPerform(iterations: 1000) { _ in _ = ae.setRecording(true) }
        let recording = ae.frameContext!
        XCTAssertTrue(recording.recording)
        XCTAssertEqual(recording.epoch, preview.epoch + 1)
        XCTAssertFalse(ae.accepts(preview))
        XCTAssertTrue(ae.claimHardwareTarget(.init(seconds: 1/100, iso: 200), context: recording))
        ae.setRecording(false)
        XCTAssertNotNil(ae.frameContext)
        XCTAssertFalse(ae.accepts(recording))
        ae.setRecordingLocksExposure(true)
        ae.setRecording(true)
        XCTAssertNil(ae.frameContext)
    }

    func testTapMeteringEpochAndReset() {
        let ae = ExposureAEController()
        ae.setActive(true)
        let global = ae.frameContext!
        let point = AEMeteringPoint(x: 0.2, y: 0.7)
        ae.setMeteringPoint(point)
        let spot = ae.frameContext!
        XCTAssertEqual(spot.meteringPoint, point)
        XCTAssertFalse(ae.accepts(global))
        ae.setMeteringPoint(point)
        XCTAssertTrue(ae.accepts(spot)) // same-point polling does not invalidate frames
        ae.setMeteringPoint(nil)
        XCTAssertNil(ae.frameContext?.meteringPoint)
        XCTAssertFalse(ae.accepts(spot))
        XCTAssertEqual(AEMeteringPoint(x: -2, y: 3), AEMeteringPoint(x: 0, y: 1))
    }

    func testStrictRungsAndUltraDarkRecovery() {
        let limits = AEHardwareLimits(minISO: 25, maxISO: 1600, minSeconds: 1/10000, maxSeconds: 1)
        for mains in [AEMainsFrequency.hz50, .hz60] { for fps in [24, 30, 60] {
            let normal = AEShutterPolicy.defaultSeconds(fps: fps, mains: mains)
            let maxed = AEExposure(seconds: normal, iso: 1600)
            var gate = AEUltraDarkGate()
            XCTAssertFalse(gate.update(current: .init(seconds: normal, iso: 1000), error: 3,
                defaultSeconds: normal, maxISO: 1600))
            XCTAssertTrue(gate.update(current: maxed, error: 1, defaultSeconds: normal, maxISO: 1600))
            let extended = AEShutterPolicy.target(current: maxed, step: 3, limits: limits,
                preferredSeconds: normal, mains: mains, fps: fps, ultraDark: gate.active)
            XCTAssertEqual(extended.seconds, 1 / Double(fps), accuracy: 1e-10)
            XCTAssertEqual(extended.iso, 1600)
            XCTAssertTrue(gate.update(current: extended, error: -4, defaultSeconds: normal, maxISO: 1600))
            XCTAssertTrue(gate.update(current: maxed, error: -0.1, defaultSeconds: normal, maxISO: 1600))
            XCTAssertFalse(gate.update(current: maxed, error: -0.2, defaultSeconds: normal, maxISO: 1600))
            for ev in stride(from: -10.0, through: 10, by: 0.125) {
                let exposure = AEShutterPolicy.target(current: .init(seconds: normal, iso: 100), step: ev,
                    limits: limits, preferredSeconds: normal, mains: mains, fps: fps)
                XCTAssertTrue(AEShutterPolicy.safeRungs(mains: mains, limits: limits, fps: fps).contains(exposure.seconds))
                XCTAssertLessThanOrEqual(exposure.seconds, normal)
            }
        } }
        XCTAssertEqual(AEInputMode.hlg.keyTarget, 0.160)
        XCTAssertEqual(AEInputMode.hlg.ceilP95, 0.76)
        XCTAssertEqual(AEInputMode.hlg.ceilP98, 1.00)
        XCTAssertLessThanOrEqual(AEMeter.smoothStep(0.3, dt: 1/30, recording: true), 0.6/30)
        XCTAssertLessThanOrEqual(AEMeter.smoothStep(4, dt: 1/30, recording: true), 2.4/30)
    }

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

    func testManualWhiteBalanceKeepsPublishedIlluminantDamp() throws {
        let queue = DispatchQueue(label: "test.wb.illuminant")
        let controller = CameraColorController(queue: queue)
        var requests: [CameraColorController.Request] = []
        controller.onBakeRequest = { requests.append($0) }
        controller.configure(mode: .hlg)
        queue.sync {}
        controller.observe(.init(aperture: 2, shutterSeconds: 1/50, iso: 800, cctKelvin: 2700))
        queue.sync {}
        let warm = try XCTUnwrap(requests.last)
        XCTAssertGreaterThan(warm.damp, 0.25)
        controller.didPublish(warm, at: ProcessInfo.processInfo.systemUptime)
        queue.sync {}
        var controls = CameraColorControls()
        controls.freezeIlluminant = true
        controller.setControls(controls)
        queue.sync {}
        XCTAssertEqual(requests.last?.damp, warm.damp)
        controller.observe(.init(aperture: 2, shutterSeconds: 1/1000, iso: 50, cctKelvin: 6500))
        queue.sync {}
        controller.setControls(controls) // manual texture/recipe edit while locked
        queue.sync {}
        XCTAssertEqual(requests.last?.damp, warm.damp)
        controls.freezeIlluminant = false
        controller.setControls(controls)
        queue.sync {}
        XCTAssertEqual(requests.last?.damp, 0)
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
