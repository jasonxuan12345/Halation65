import XCTest
import CoreVideo
import AVFoundation
import simd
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

    // MARK: - v3.1 Pro Gate (手册 4.1 · 7/7)

    func testManualEVBiasDoesNotTriggerShadowLift() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1)
        let ae = ExposureAEController()
        _ = ae.configure(mode: .bt1886, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 320))
        ae.controlQueue.sync {}
        let scene = AELinearPercentiles(p25: 0.08, p50: 0.18, p75: 0.23, p95: 0.45, p98: 0.55, p99: 0.65)
        for bias in stride(from: 0.0, through: -2.0, by: -0.25) {
            ae.setUserExposureBiasEV(bias)
            let pro: (step: Float, pullDown: Float, effective: Float) = ae.controlQueue.sync {
                ae.proStepEV(l: scene, pts: 1.0, recording: false, dt: 1 / 30,
                    faceSkin: FaceSkinTelemetry(), hwEV100: 8.0)
            }
            XCTAssertEqual(pro.pullDown, 0, accuracy: 1e-5, "bias \(bias)")
        }
    }

    func test50HzIndoorShutterIronCageAnd24FpsDefault() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1)
        let ae = ExposureAEController()
        _ = ae.configure(mode: .bt1886, fps: 24, limits: limits, initial: .init(seconds: 1 / 50, iso: 200))
        ae.setMainsFrequency(.hz50)
        ae.controlQueue.sync {}
        let product24 = 200.0 * (1.0 / 50.0)
        let at24: AEExposure = ae.controlQueue.sync {
            ae.exposureForProduct(product24, limits: limits, lP50: 0.18, hwEV100: 6.5)
        }
        XCTAssertEqual(at24.seconds, 1.0 / 50.0, accuracy: 1e-6)

        _ = ae.configure(mode: .bt1886, fps: 60, limits: limits, initial: .init(seconds: 1 / 100, iso: 400))
        ae.controlQueue.sync {}
        let product60 = 400.0 * 0.01
        let at60: AEExposure = ae.controlQueue.sync {
            ae.exposureForProduct(product60, limits: limits, lP50: 0.50, hwEV100: 8.5)
        }
        XCTAssertEqual(at60.seconds, 1.0 / 100.0, accuracy: 1e-6)
    }

    func testWindowBacklightAndFastPreviewStep() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1)
        let ae = ExposureAEController()
        _ = ae.configure(mode: .hlg, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 100))
        ae.controlQueue.sync {}
        var previousEffective = Float.infinity
        for step in 0..<30 {
            let window = 0.35 + Double(step) * 0.2
            let l = AELinearPercentiles(p25: 0.002, p50: 0.01 + window * 0.01, p75: window * 0.6,
                                        p95: window * 2.2, p98: window * 2.8, p99: window * 3.2)
            let pro: (step: Float, pullDown: Float, effective: Float) = ae.controlQueue.sync {
                ae.proStepEV(l: l, pts: Double(step), recording: false, dt: 1 / 30,
                    faceSkin: FaceSkinTelemetry(), hwEV100: 10.0)
            }
            XCTAssertLessThanOrEqual(pro.effective, previousEffective + 1e-4)
            previousEffective = pro.effective
        }
        var jump = AELinearPercentiles(p25: 0.002, p50: 0.01, p75: 0.15, p95: 8.0, p98: 9.0, p99: 10.0)
        var err = Float.infinity
        for step in 0..<5 {
            let pro: (step: Float, pullDown: Float, effective: Float) = ae.controlQueue.sync {
                ae.proStepEV(l: jump, pts: 100 + Double(step), recording: false, dt: 1 / 30,
                    faceSkin: FaceSkinTelemetry(), hwEV100: 12.0)
            }
            let scale = exp2(Double(pro.step))
            jump = AELinearPercentiles(p25: jump.p25 * scale, p50: jump.p50 * scale, p75: jump.p75 * scale,
                                        p95: jump.p95 * scale, p98: jump.p98 * scale, p99: jump.p99 * scale)
            err = min(err, abs(pro.effective))
        }
        XCTAssertLessThan(err, 0.25)
    }

    func testProBacklitFaceDualAnchorAndRealTone() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1)
        let ae = ExposureAEController()
        _ = ae.configure(mode: .hlg, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 100))
        ae.controlQueue.sync {}

        var skin = FaceSkinTelemetry()
        skin.isValid = true
        skin.areaRatio = 0.12
        skin.confidence = 1.0
        skin.skinP75LinY = 0.04
        skin.skinP95LinY = 0.12
        var backlit = AELinearPercentiles(p25: 0.01, p50: 0.04, p75: 0.08, p95: 0.30, p98: 0.31, p99: 0.32)
        func scaleBacklit(_ scale: Double) {
            backlit = AELinearPercentiles(p25: backlit.p25 * scale, p50: backlit.p50 * scale, p75: backlit.p75 * scale,
                                          p95: backlit.p95 * scale, p98: backlit.p98 * scale, p99: backlit.p99 * scale)
            skin.skinP75LinY *= Float(scale)
            skin.skinP95LinY *= Float(scale)
        }
        ae.controlQueue.sync {
            for i in 0..<6 {
                let pro = ae.proStepEV(l: backlit, pts: Double(i), recording: false, dt: 1 / 30, faceSkin: skin, hwEV100: 11)
                scaleBacklit(exp2(Double(pro.step)))
            }
        }
        var sensorP75Low = Double(skin.skinP75LinY)
        skin.skinP75LinY = 0.04
        skin.skinP95LinY = 0.12
        backlit = AELinearPercentiles(p25: 0.01, p50: 0.04, p75: 0.08, p95: 0.30, p98: 0.31, p99: 0.32)
        _ = ae.configure(mode: .hlg, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 100))
        ae.controlQueue.sync {}
        for i in 0..<24 {
            let pro: (step: Float, pullDown: Float, effective: Float) = ae.controlQueue.sync {
                ae.proStepEV(l: backlit, pts: Double(20 + i), recording: false, dt: 1 / 30,
                    faceSkin: skin, hwEV100: 11)
            }
            scaleBacklit(exp2(Double(pro.step)))
            sensorP75Low = Double(skin.skinP75LinY)
        }
        XCTAssertGreaterThanOrEqual(sensorP75Low, 0.12)

        var sensorP75High = 0.04
        skin.skinP75LinY = 0.04
        skin.skinP95LinY = 0.12
        backlit = AELinearPercentiles(p25: 0.01, p50: 0.04, p75: 0.08, p95: 0.30, p98: 0.31, p99: 0.32)
        _ = ae.configure(mode: .hlg, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 1200))
        ae.controlQueue.sync {}
        for i in 0..<24 {
            let pro: (step: Float, pullDown: Float, effective: Float) = ae.controlQueue.sync {
                ae.proStepEV(l: backlit, pts: Double(40 + i), recording: false, dt: 1 / 30,
                    faceSkin: skin, hwEV100: 11)
            }
            scaleBacklit(exp2(Double(pro.step)))
            sensorP75High = Double(skin.skinP75LinY)
        }
        XCTAssertGreaterThanOrEqual(sensorP75High, 0.18)
        XCTAssertGreaterThan(sensorP75High, sensorP75Low)

        _ = ae.configure(mode: .hlg, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 100))
        ae.controlQueue.sync {}
        skin.skinP75LinY = 0.06
        skin.skinP95LinY = 0.66
        var side = AELinearPercentiles(p25: 0.02, p50: 0.06, p75: 0.1, p95: 0.60, p98: 0.70, p99: 0.75)
        var shine: (step: Float, pullDown: Float, effective: Float) = (0, 0, 0)
        for i in 0..<13 {
            shine = ae.controlQueue.sync {
                ae.proStepEV(l: side, pts: Double(60 + i), recording: false, dt: 1 / 30, faceSkin: skin, hwEV100: 9)
            }
            let scale = exp2(Double(shine.step))
            side = AELinearPercentiles(p25: side.p25 * scale, p50: side.p50 * scale, p75: side.p75 * scale,
                                         p95: side.p95 * scale, p98: side.p98 * scale, p99: side.p99 * scale)
            skin.skinP75LinY *= Float(scale)
            skin.skinP95LinY *= Float(scale)
        }
        XCTAssertLessThanOrEqual(Double(skin.skinP95LinY), 0.69)
        let antiShineCeil = log2(0.68 / 0.66)
        XCTAssertLessThan(Double(shine.step), antiShineCeil + 0.35)

        skin.skinP75LinY = 0.09
        skin.skinP95LinY = 0.20
        let flat = AELinearPercentiles(p25: 0.08, p50: 0.16, p75: 0.20, p95: 0.28, p98: 0.55, p99: 0.85)
        let backlightEV = log2(Float(flat.p95) / max(skin.skinP75LinY, 1e-4))
        XCTAssertLessThan(backlightEV, 1.8)
        let bt = max(0, min(1, (backlightEV - 1.8) / (3.2 - 1.8)))
        let wBacklit = bt * bt * (3 - 2 * bt)
        XCTAssertLessThan(wBacklit, 0.01)
        let frontal: (step: Float, pullDown: Float, effective: Float) = ae.controlQueue.sync {
            ae.proStepEV(l: flat, pts: 80, recording: false, dt: 1 / 30, faceSkin: skin, hwEV100: 8)
        }
        XCTAssertLessThan(abs(frontal.step), 0.35)
    }

    func testCinemaAWBMonotonicWarmRetention() {
        let rawCCT = 2800.0
        var previous = 0.0
        for ev in stride(from: 5.0, through: 12.0, by: 0.25) {
            let ratio = CinemaAWBEstimator.keepWarmRatio(estimatedRawCCT: rawCCT, sceneEV100: ev)
            XCTAssertGreaterThanOrEqual(ratio, previous - 1e-6)
            XCTAssertGreaterThanOrEqual(ratio, 0.26)
            previous = ratio
        }
        let at875 = CinemaAWBEstimator.keepWarmRatio(estimatedRawCCT: rawCCT, sceneEV100: 8.875)
        let at890 = CinemaAWBEstimator.keepWarmRatio(estimatedRawCCT: rawCCT, sceneEV100: 8.9)
        let at900 = CinemaAWBEstimator.keepWarmRatio(estimatedRawCCT: rawCCT, sceneEV100: 9.0)
        XCTAssertGreaterThanOrEqual(at890, at875 - 1e-6)
        XCTAssertGreaterThanOrEqual(at900, at890 - 1e-6)
    }

    func testProBayesianAWBGamutHullAndFaceAnchor() {
        var warmWood = [SIMD4<Float>](repeating: .zero, count: CinemaAWBEstimator.gridWidth * CinemaAWBEstimator.gridHeight)
        let woodInHull = SIMD4<Float>(0.36, 0.28, 0.22, 0.55)
        for i in warmWood.indices { warmWood[i] = woodInHull }

        var state3500 = CinemaAWBEstimator.CinemaAWBState()
        state3500.smoothedTargetMired = 1_000_000.0 / 3500
        let baseline = CinemaAWBEstimator.fuse(grid: warmWood, faceSkin: FaceSkinTelemetry(),
            smoothedFaceWeight: 0, currentTemp: 3500, currentTint: 0, sceneEV100: 7.0, state: &state3500)
        guard let anchored = baseline else { return XCTFail("3500K anchor fuse failed") }
        var stateDrift = state3500
        for _ in 0..<4 {
            _ = CinemaAWBEstimator.fuse(grid: warmWood, faceSkin: FaceSkinTelemetry(),
                smoothedFaceWeight: 0, currentTemp: anchored.temperature, currentTint: anchored.tint,
                sceneEV100: 7.0, awbTemporalAlpha: 0.6, state: &stateDrift)
        }
        let driftK = 1_000_000.0 / stateDrift.smoothedTargetMired
        XCTAssertLessThan(abs(driftK - 3500), 40)

        let woodOutHull = SIMD4<Float>(0.42, 0.28, 0.12, 0.55)
        for i in warmWood.indices { warmWood[i] = woodOutHull }
        var stateCross = CinemaAWBEstimator.CinemaAWBState()
        stateCross.smoothedTargetMired = 1_000_000.0 / 5600
        var lastTemp = 5600.0
        for _ in 0..<12 {
            guard let stepped = CinemaAWBEstimator.fuse(grid: warmWood, faceSkin: FaceSkinTelemetry(),
                smoothedFaceWeight: 0, currentTemp: lastTemp, currentTint: 0, sceneEV100: 7.0,
                awbTemporalAlpha: 0.55, state: &stateCross) else { break }
            lastTemp = stepped.temperature
        }
        XCTAssertGreaterThan(lastTemp, 3400)
        XCTAssertLessThan(lastTemp, 4100)
    }

    func testIdtMidGrayAndFourProbeHeadroomZeroBias() {
        let bridge = LutEngineBridge()
        let cases: [(idt: Int, odt: Int)] = [
            (2, 0), (0, 0), (1, 0), (1, 3),
        ]
        for spec in cases {
            var recipe = LutEngineBridge.defaultRecipe(mode: spec.idt)
            recipe.odtMode = UInt32(spec.odt)
            XCTAssertEqual(bridge.bake(slot: 0, recipe: recipe), 0)
            let meta = bridge.exposureMeta(slot: 0, recipe: recipe)
            XCTAssertLessThan(abs(meta.midtoneBiasEV), 1e-5, "idt \(spec.idt) odt \(spec.odt)")
            XCTAssertLessThan(abs(meta.headroomBiasEV), 1e-5, "idt \(spec.idt) odt \(spec.odt)")
        }
        let redPush = Data(("TITLE \"red headroom\"\nLUT_3D_SIZE 2\n" +
            "0 0 0\n2 0 0\n0 1 0\n2 1 0\n0 0 1\n2 0 1\n0 1 1\n2 1 1\n").utf8)
        XCTAssertEqual(bridge.loadCubes(base: M2StressFixtures.baseCube, look: redPush), 0)
        var boosted = LutEngineBridge.defaultRecipe(mode: 2)
        boosted.lookOpacity = 1.0
        boosted.baseOpacity = 1.0
        XCTAssertEqual(bridge.bake(slot: 1, recipe: boosted), 0)
        let pushed = bridge.exposureMeta(slot: 1, recipe: boosted)
        XCTAssertGreaterThan(pushed.headroomBiasEV, 0)
    }

    func testCameraTierStandardNaturalColorPassthrough() {
        let lens = makeTierLens(tiers: [.s, .a, .b])
        let result = CameraTierNegotiator.negotiate(lens: lens, request: CameraTierRequest(
            isStandardNaturalColor: true, proAppleLogEnabled: false,
            resolution: .uhd4k, fps: 24, forceTierBMock: false))
        XCTAssertEqual(result?.effectiveTier, .standard)
        XCTAssertEqual(result?.selection.tier, .a)
        XCTAssertEqual(result?.selection.resolution, .uhd4k)
        XCTAssertTrue(result?.enableSystemVideoHDR == true)
        XCTAssertTrue(result?.useNativePhotoOutput == true)
        XCTAssertTrue(result?.bypassLUT == true)
        XCTAssertFalse(result?.downgradedFromTierS == true)
        let sdrOnly = makeTierLens(tiers: [.b], resolutions: [.fhd1080p], rates: [30])
        let fallback = CameraTierNegotiator.negotiate(lens: sdrOnly, request: CameraTierRequest(
            isStandardNaturalColor: true, proAppleLogEnabled: true,
            resolution: .fhd1080p, fps: 30, forceTierBMock: false))
        XCTAssertEqual(fallback?.effectiveTier, .standard)
        XCTAssertEqual(fallback?.selection.tier, .b)
        XCTAssertTrue(fallback?.bypassLUT == true)
    }

    func testCameraTierANegotiatesHLGAcrossRates() {
        let lens = makeTierLens(tiers: [.s, .a, .b])
        for fps in [24, 30, 60] {
            for resolution in [CaptureResolution.uhd4k, .fhd1080p] {
                let result = CameraTierNegotiator.negotiate(lens: lens, request: CameraTierRequest(
                    isStandardNaturalColor: false, proAppleLogEnabled: false,
                    resolution: resolution, fps: fps, forceTierBMock: false))
                XCTAssertEqual(result?.effectiveTier, .tierA)
                XCTAssertEqual(result?.selection.tier, .a)
                XCTAssertEqual(result?.selection.fps, fps)
                XCTAssertEqual(result?.selection.resolution, resolution)
                XCTAssertFalse(result?.enableSystemVideoHDR == true)
                XCTAssertFalse(result?.useNativePhotoOutput == true)
                XCTAssertFalse(result?.bypassLUT == true)
                XCTAssertFalse(result?.downgradedFromTierS == true)
            }
        }
    }

    func testCameraTierSHitsAppleLog() {
        let lens = makeTierLens(tiers: [.s, .a], resolutions: [.uhd4k], rates: [24])
        XCTAssertTrue(CameraTierNegotiator.supportsAppleLog(lens: lens, resolution: .uhd4k, fps: 24))
        let result = CameraTierNegotiator.negotiate(lens: lens, request: CameraTierRequest(
            isStandardNaturalColor: false, proAppleLogEnabled: true,
            resolution: .uhd4k, fps: 24, forceTierBMock: false))
        XCTAssertEqual(result?.effectiveTier, .tierS)
        XCTAssertEqual(result?.selection.tier, .s)
        XCTAssertFalse(result?.downgradedFromTierS == true)
        XCTAssertFalse(result?.enableSystemVideoHDR == true)
        XCTAssertFalse(result?.bypassLUT == true)
    }

    func testCameraTierSDowngradesToTierAWhenAppleLogMissing() {
        let lens = makeTierLens(tiers: [.a], resolutions: [.uhd4k, .fhd1080p], rates: [24, 60])
        XCTAssertFalse(CameraTierNegotiator.supportsAppleLog(lens: lens, resolution: .uhd4k, fps: 24))
        XCTAssertFalse(CameraTierNegotiator.supportsAppleLog(lens: lens, resolution: .fhd1080p, fps: 60))
        let result = CameraTierNegotiator.negotiate(lens: lens, request: CameraTierRequest(
            isStandardNaturalColor: false, proAppleLogEnabled: true,
            resolution: .fhd1080p, fps: 60, forceTierBMock: false))
        XCTAssertEqual(result?.effectiveTier, .tierA)
        XCTAssertEqual(result?.selection.tier, .a)
        XCTAssertEqual(result?.selection.resolution, .fhd1080p)
        XCTAssertEqual(result?.selection.fps, 60)
        XCTAssertTrue(result?.downgradedFromTierS == true)
        XCTAssertFalse(result?.enableSystemVideoHDR == true)
        XCTAssertFalse(result?.useNativePhotoOutput == true)
        XCTAssertFalse(result?.bypassLUT == true)
    }

    private func makeTierLens(tiers: [CaptureTier],
                              resolutions: [CaptureResolution] = CaptureResolution.allCases,
                              rates: [Int] = [24, 30, 60]) -> LensCapability {
        var formats: [FormatCapability] = []
        var index = 0
        for resolution in resolutions {
            for fps in rates {
                for tier in tiers {
                    formats.append(FormatCapability(formatIndex: index, nativeSubtype: "x420",
                        width: resolution.width, height: resolution.height, fps: fps,
                        colorSpace: tier.rawValue, outputPixelFormats: [tier.pixelFormat],
                        outputPixelFormatNames: [], standardStabilization: true, error: nil))
                    index += 1
                }
            }
        }
        return LensCapability(id: "wide", name: "Wide", type: "wide", position: "back",
            isVirtual: false, formats: formats, supportsCameraControl: false, error: nil)
    }

    func testValidateAppliedColorSpaceAcceptsMatchAndRejectsP3Fallback() {
        XCTAssertNoThrow(try CameraSessionManager.validateAppliedColorSpace(expected: .HLG_BT2020, actual: .HLG_BT2020))
        XCTAssertNoThrow(try CameraSessionManager.validateAppliedColorSpace(expected: .appleLog, actual: .appleLog))
        for expected: AVCaptureColorSpace in [.HLG_BT2020, .appleLog] {
            XCTAssertThrowsError(try CameraSessionManager.validateAppliedColorSpace(expected: expected, actual: .P3_D65)) { error in
                guard case .colorSpaceRejected = error as? CameraSessionManager.SetupError else {
                    return XCTFail("expected colorSpaceRejected")
                }
            }
        }
    }

    func testDecodeCameraIntrinsicMatrixRoundTripsKnownKAndRejectsShortData() {
        let fx: Float = 1482.5
        let fy: Float = 1481.25
        let cx: Float = 2016
        let cy: Float = 1512
        let matrix = matrix_float3x3(columns: (
            SIMD3<Float>(fx, 0, 0),
            SIMD3<Float>(0, fy, 0),
            SIMD3<Float>(cx, cy, 1)))
        let data = withUnsafeBytes(of: matrix) { Data($0) }
        let decoded = CameraSessionManager.decodeCameraIntrinsicMatrix(from: data)
        XCTAssertEqual(decoded?.columns.0, matrix.columns.0)
        XCTAssertEqual(decoded?.columns.1, matrix.columns.1)
        XCTAssertEqual(decoded?.columns.2, matrix.columns.2)
        XCTAssertNil(CameraSessionManager.decodeCameraIntrinsicMatrix(from: Data(count: MemoryLayout<matrix_float3x3>.size - 1)))
    }

    func testS9AntiFlickerDefaultMainsFrequencyByRegion() {
        for region in ["US", "CA", "MX", "KR", "TW", "PH", "BR"] {
            XCTAssertEqual(S9AntiFlickerExposureController.defaultMainsFrequency(forRegionIdentifier: region), 60.0, region)
        }
        for region in ["CN", "JP", "GB", "DE"] {
            XCTAssertEqual(S9AntiFlickerExposureController.defaultMainsFrequency(forRegionIdentifier: region), 50.0, region)
        }
        XCTAssertEqual(S9AntiFlickerExposureController.defaultMainsFrequency(forRegionIdentifier: nil), 50.0)
    }

    func testS9AntiFlickerHarmonicRungsAndHysteresis() {
        let controller = S9AntiFlickerExposureController(mainsFrequencyHz: 50.0)
        func step(_ raw: Double) -> S9AntiFlickerExposureSolution? {
            var last: S9AntiFlickerExposureSolution?
            for _ in 0..<2 {
                if let s = controller.updateExposureIfNeeded(
                    rawTargetExposureSecondsTimesISO: raw,
                    minISO: 50,
                    maxISO: 3200,
                    isPhotoTab: true
                ) { solution, done in
                    last = solution
                    done()
                } {
                    last = s
                }
            }
            return last
        }

        // First active exposure at 5.0 -> curReqISO = 500 <= 450 * 1.27 (571.5), stays at k=1 (1/100s)
        let initial = step(5.0)
        XCTAssertEqual(initial?.harmonicK, 1)
        XCTAssertEqual(initial?.shutterSeconds ?? 0, 1.0 / 100.0, accuracy: 1e-6)
        XCTAssertEqual(initial?.iso ?? 0, 500.0, accuracy: 1e-3)
        XCTAssertFalse(initial?.isOutdoorUnlocked ?? true)

        // Brighten slightly past ceiling (5.2 -> 520 > 450) but inside +0.35 EV deadband -> must stay k=1
        var stayedK1: S9AntiFlickerExposureSolution?
        for _ in 0..<20 { stayedK1 = step(5.2) }
        XCTAssertEqual(stayedK1?.harmonicK, 1)

        // Push clearly past 5.715 -> shifts up to k=2 (1/50s)
        var shiftedK2: S9AntiFlickerExposureSolution?
        for _ in 0..<30 { shiftedK2 = step(6.5) }
        XCTAssertEqual(shiftedK2?.harmonicK, 2)
        XCTAssertEqual(shiftedK2?.shutterSeconds ?? 0, 2.0 / 100.0, accuracy: 1e-6)

        // Drop to 4.0 (400 ISO @ 1/100s, inside [351, 571.5] deadband) -> must hold k=2 without hunting
        var heldK2: S9AntiFlickerExposureSolution?
        for _ in 0..<30 { heldK2 = step(4.0) }
        XCTAssertEqual(heldK2?.harmonicK, 2)

        // Drop below 3.51 -> shifts back down to k=1 (1/100s)
        var droppedK1: S9AntiFlickerExposureSolution?
        for _ in 0..<30 { droppedK1 = step(3.0) }
        XCTAssertEqual(droppedK1?.harmonicK, 1)
        XCTAssertEqual(droppedK1?.shutterSeconds ?? 0, 1.0 / 100.0, accuracy: 1e-6)

        // 60Hz region aligns to multiples of 1/120s
        let controller60 = S9AntiFlickerExposureController(mainsFrequencyHz: 60.0)
        _ = controller60.updateExposureIfNeeded(rawTargetExposureSecondsTimesISO: 2.0, minISO: 50, maxISO: 3200, isPhotoTab: true) { _, d in d() }
        let s60 = controller60.updateExposureIfNeeded(rawTargetExposureSecondsTimesISO: 2.0, minISO: 50, maxISO: 3200, isPhotoTab: true) { _, d in d() }
        XCTAssertEqual(s60?.shutterSeconds ?? 0, 1.0 / 120.0, accuracy: 1e-6)
    }

    func testS9AntiFlickerOutdoorUnlockAndHysteresis() {
        let controller = S9AntiFlickerExposureController(mainsFrequencyHz: 50.0)
        func step(_ raw: Double) -> S9AntiFlickerExposureSolution? {
            var last: S9AntiFlickerExposureSolution?
            for _ in 0..<2 {
                if let s = controller.updateExposureIfNeeded(
                    rawTargetExposureSecondsTimesISO: raw,
                    minISO: 50,
                    maxISO: 3200,
                    isPhotoTab: true
                ) { solution, done in
                    last = solution
                    done()
                } {
                    last = s
                }
            }
            return last
        }

        // 0.45 is between 0.39 (0.5 * 0.78) and 0.5 -> stays indoor locked
        let indoor = step(0.45)
        XCTAssertFalse(indoor?.isOutdoorUnlocked ?? true)
        XCTAssertEqual(indoor?.shutterSeconds ?? 0, 1.0 / 100.0, accuracy: 1e-6)

        // Extreme sun -> unlocks and allows shutter down to 1/10000s at minISO
        var outdoor: S9AntiFlickerExposureSolution?
        for _ in 0..<60 { outdoor = step(0.001) }
        XCTAssertTrue(outdoor?.isOutdoorUnlocked ?? false)
        XCTAssertEqual(outdoor?.shutterSeconds ?? 0, 1.0 / 10000.0, accuracy: 1e-6)
        XCTAssertEqual(outdoor?.iso ?? 0, 50.0, accuracy: 1e-6)

        // 0.55 is below 0.5 * 1.27 (0.635) -> stays unlocked via hysteresis
        var heldOutdoor: S9AntiFlickerExposureSolution?
        for _ in 0..<40 { heldOutdoor = step(0.55) }
        XCTAssertTrue(heldOutdoor?.isOutdoorUnlocked ?? false)

        // 0.75 exceeds 0.635 -> re-locks indoor anti-flicker mode
        var relocked: S9AntiFlickerExposureSolution?
        for _ in 0..<40 { relocked = step(0.75) }
        XCTAssertFalse(relocked?.isOutdoorUnlocked ?? true)
        XCTAssertEqual(relocked?.shutterSeconds ?? 0, 1.0 / 100.0, accuracy: 1e-6)
    }

    func testS9AntiFlickerEVLowPassAndAtomicThrottle() {
        let controller = S9AntiFlickerExposureController(mainsFrequencyHz: 50.0)
        var applyCount = 0
        var pendingCompletion: (() -> Void)?

        // Frame 1: framesSinceLastApply == 1 < 2 -> throttled
        XCTAssertNil(controller.updateExposureIfNeeded(rawTargetExposureSecondsTimesISO: 1.0, minISO: 50, maxISO: 3200, isPhotoTab: true) { _, done in
            applyCount += 1; done()
        })
        XCTAssertEqual(applyCount, 0)

        // Frame 2: framesSinceLastApply == 2 -> applies and holds isApplyingExposure = true until completion
        let first = controller.updateExposureIfNeeded(rawTargetExposureSecondsTimesISO: 1.0, minISO: 50, maxISO: 3200, isPhotoTab: true) { _, done in
            applyCount += 1
            pendingCompletion = done
        }
        XCTAssertNotNil(first)
        XCTAssertEqual(applyCount, 1)
        XCTAssertTrue(controller.isApplyingExposure)
        XCTAssertEqual(controller.smoothedLog2Exposure ?? .nan, 0.0, accuracy: 1e-6)

        // Frames 3 & 4 while hardware callback is still pending -> blocked
        XCTAssertNil(controller.updateExposureIfNeeded(rawTargetExposureSecondsTimesISO: 4.0, minISO: 50, maxISO: 3200, isPhotoTab: true) { _, done in
            applyCount += 1; done()
        })
        XCTAssertNil(controller.updateExposureIfNeeded(rawTargetExposureSecondsTimesISO: 4.0, minISO: 50, maxISO: 3200, isPhotoTab: true) { _, done in
            applyCount += 1; done()
        })
        XCTAssertEqual(applyCount, 1)

        // Hardware callback completes; framesSinceLastApply is already >= 2 so Frame 5 applies immediately with 0.15 EV LPF step
        pendingCompletion?()
        XCTAssertFalse(controller.isApplyingExposure)
        let second = controller.updateExposureIfNeeded(rawTargetExposureSecondsTimesISO: 4.0, minISO: 50, maxISO: 3200, isPhotoTab: true) { _, done in
            applyCount += 1
            done()
        }
        XCTAssertNotNil(second)
        XCTAssertEqual(applyCount, 2)
        XCTAssertEqual(controller.smoothedLog2Exposure ?? .nan, 0.30, accuracy: 1e-6)

        // Frame 6 right after immediate completion -> blocked by 2-frame minimum spacing
        XCTAssertNil(controller.updateExposureIfNeeded(rawTargetExposureSecondsTimesISO: 4.0, minISO: 50, maxISO: 3200, isPhotoTab: true) { _, done in
            applyCount += 1; done()
        })
        XCTAssertEqual(applyCount, 2)

        // Frame 7 -> allowed
        XCTAssertNotNil(controller.updateExposureIfNeeded(rawTargetExposureSecondsTimesISO: 4.0, minISO: 50, maxISO: 3200, isPhotoTab: true) { _, done in
            applyCount += 1; done()
        })
        XCTAssertEqual(applyCount, 3)
    }
}
