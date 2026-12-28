import XCTest
import CoreImage
import CoreVideo
import AVFoundation
import Metal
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
        XCTAssertEqual(AEInputMode.hlg.linearize(0.5), 0.18, accuracy: 1e-4)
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

    func testStaticReadOnlyLutBypassesAutomaticBakeOnObserve() {
        let queue = DispatchQueue(label: "test.static.lut")
        let controller = CameraColorController(queue: queue)
        var requests: [CameraColorController.Request] = []
        controller.onBakeRequest = { requests.append($0) }
        controller.configure(mode: .hlg)
        queue.sync {}
        controller.setStaticReadOnlyLut(true)
        let before = requests.count
        controller.observe(.init(aperture: 2, shutterSeconds: 1 / 50, iso: 800, cctKelvin: 2700))
        queue.sync {}
        XCTAssertEqual(requests.count, before)
    }

    func testCinemaAWBWarmProfilesKeepWarmRatio() {
        let rawCCT = 2800.0
        let ev = 9.0
        let standard = CinemaAWBEstimator.keepWarmRatio(estimatedRawCCT: rawCCT, sceneEV100: ev, profile: .standard)
        let warm = CinemaAWBEstimator.keepWarmRatio(estimatedRawCCT: rawCCT, sceneEV100: ev, profile: .warm)
        let cool = CinemaAWBEstimator.keepWarmRatio(estimatedRawCCT: rawCCT, sceneEV100: ev, profile: .cool)
        XCTAssertGreaterThan(standard, cool)
        XCTAssertGreaterThanOrEqual(warm, standard - 1e-6)
        XCTAssertEqual(cool, 0, accuracy: 1e-12)
        var state = CinemaAWBEstimator.CinemaAWBState()
        let grid = [SIMD4<Float>](repeating: SIMD4<Float>(0.36, 0.28, 0.22, 0.55),
                                  count: CinemaAWBEstimator.gridWidth * CinemaAWBEstimator.gridHeight)
        XCTAssertNotNil(CinemaAWBEstimator.fuse(grid: grid, faceSkin: FaceSkinTelemetry(),
            smoothedFaceWeight: 0, currentTemp: 3500, currentTint: 0, sceneEV100: ev,
            profile: .warm, state: &state))
    }

    func testFairThermalHalvesPreviewCadenceBeforeRenderingCuts() {
        let fair60 = PreviewPowerPolicyResolver.resolve(fps: 60, thermal: .fair, tripod: false)
        XCTAssertEqual(fair60.divisor, 2)
        XCTAssertEqual(fair60.dim, 1)
        XCTAssertFalse(fair60.serious1Tap)
        let serious60 = PreviewPowerPolicyResolver.resolve(fps: 60, thermal: .serious, tripod: false)
        XCTAssertGreaterThan(serious60.divisor, fair60.divisor)
        XCTAssertLessThan(serious60.dim, 1)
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

    func testComputeShadowLiftUniformHighISOPullDownCap() {
        let om = OpticalModulator()
        func targetLiftEV(pullDown: Float) -> Float {
            om.computeShadowLiftUniform(activePullDownEV: pullDown, currentISO: 1600, idtMode: 3) / 0.072702
        }
        let high = targetLiftEV(pullDown: 0.9)
        XCTAssertGreaterThanOrEqual(high, 0.5)
        XCTAssertLessThanOrEqual(high, 0.65)
        XCTAssertLessThanOrEqual(targetLiftEV(pullDown: 0.3), 0.25 + 1e-4)
    }

    func testFrozenBurstShadowLiftParamSamplesF0Timestamp() throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device required")
        }
        let lumaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: 4, height: 4, mipmapped: false)
        let chromaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm, width: 2, height: 2, mipmapped: false)
        let luma = try XCTUnwrap(gpu.makeTexture(descriptor: lumaDesc))
        let chroma = try XCTUnwrap(gpu.makeTexture(descriptor: chromaDesc))

        let f0Pts = 42.5
        var ref = BurstTextureSlot(lumaTex: luma, chromaTex: chroma)
        ref.timestamp = f0Pts
        let frozen = S9FrozenBurstFrameSet(
            refSlot: ref,
            historySlots: [],
            allSlots: [ref, ref, ref, ref],
            validFrameCount: 1,
            homographiesToRef: Array(repeating: matrix_identity_float3x3, count: 4),
            aspect: .sixteenNine,
            cropRectUV: S9CameraAspect.sixteenNine.cropRectUV,
            captureReferenceTimestamp: f0Pts)

        let ae = ExposureAEController()
        let limits = AEHardwareLimits(minISO: 50, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1)
        _ = ae.configure(mode: .hlg, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 1600))
        ae.controlQueue.sync {}
        let bright = AELinearPercentiles(p25: 0.01, p50: 0.04, p75: 0.08, p95: 2.0, p98: 2.5, p99: 3.0)
        ae.controlQueue.sync {
            for i in 0..<48 {
                let pts = f0Pts - 2.0 + Double(i) * (4.0 / 47.0)
                _ = ae.proStepEV(l: bright, pts: pts, recording: false, dt: 1 / 30,
                                 faceSkin: FaceSkinTelemetry(), hwEV100: 12.0)
            }
        }
        let expected = ae.shadowLiftSample(at: f0Pts, idtMode: 3)
        XCTAssertEqual(frozen.shadowLiftParam(from: ae), expected, accuracy: 1e-6)
        XCTAssertNotEqual(frozen.shadowLiftParam(from: ae), ae.shadowLiftSample(at: f0Pts + 5.0, idtMode: 3))
    }

    // MARK: - v3.1 Pro Gate (手册 4.1 · 7/7)

    func testManualEVBiasDoesNotTriggerShadowLift() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1)
        let ae = ExposureAEController()
        _ = ae.configure(mode: .bt1886, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 320))
        ae.controlQueue.sync {}
        let scene = AELinearPercentiles(p25: 0.08, p50: 0.18, p75: 0.23, p95: 0.45, p98: 0.55, p99: 0.65)
        for bias in stride(from: 0.0, through: -3.0, by: -0.25) {
            ae.setUserExposureBiasEV(bias)
            let pro: (step: Float, pullDown: Float, effective: Float) = ae.controlQueue.sync {
                ae.proStepEV(l: scene, pts: 1.0, recording: false, dt: 1 / 30,
                    faceSkin: FaceSkinTelemetry(), hwEV100: 8.0)
            }
            XCTAssertEqual(pro.pullDown, 0, accuracy: 1e-5, "bias \(bias)")
        }
    }

    func testUserExposureBiasEVClampsToPlusMinusThree() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1)
        let ae = ExposureAEController()
        _ = ae.configure(mode: .bt1886, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 320))
        ae.controlQueue.sync {}
        let scene = AELinearPercentiles(p25: 0.08, p50: 0.18, p75: 0.23, p95: 0.45, p98: 0.55, p99: 0.65)
        func effectiveBias(_ bias: Double) -> Float {
            ae.setUserExposureBiasEV(bias)
            return ae.controlQueue.sync {
                ae.proStepEV(l: scene, pts: 1.0, recording: false, dt: 1 / 30,
                             faceSkin: FaceSkinTelemetry(), hwEV100: 8.0).effective
            }
        }
        let atMin = effectiveBias(-3.0)
        let atMax = effectiveBias(3.0)
        XCTAssertNotEqual(atMin, effectiveBias(-2.0), accuracy: 1e-5)
        XCTAssertNotEqual(atMax, effectiveBias(2.0), accuracy: 1e-5)
        XCTAssertEqual(atMin, effectiveBias(-3.5), accuracy: 1e-5)
        XCTAssertEqual(atMax, effectiveBias(3.5), accuracy: 1e-5)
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

    func test50HzVideoBrightContinuousFastShutterAndBoundaryContinuity() {
        let minISO = 54.0
        let limits = AEHardwareLimits(minISO: minISO, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1)
        let ae = ExposureAEController()
        ae.setMainsFrequency(.hz50)
        let indoorLP50 = 0.50
        let indoorHw = 8.5

        _ = ae.configure(mode: .bt1886, fps: 60, limits: limits, initial: .init(seconds: 1 / 100, iso: 400))
        ae.controlQueue.sync {}
        let brightProducts = [0.45, 0.36, 0.27, 0.135]
        var prevSeconds = Double.infinity
        for product in brightProducts {
            let exp: AEExposure = ae.controlQueue.sync {
                ae.exposureForProduct(product, limits: limits, lP50: indoorLP50, hwEV100: indoorHw)
            }
            XCTAssertEqual(exp.iso, minISO, accuracy: 1e-6)
            XCTAssertLessThan(exp.seconds, prevSeconds)
            prevSeconds = exp.seconds
        }

        _ = ae.configure(mode: .bt1886, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 200))
        ae.controlQueue.sync {}
        prevSeconds = Double.infinity
        for product in brightProducts {
            let exp: AEExposure = ae.controlQueue.sync {
                ae.exposureForProduct(product, limits: limits, lP50: indoorLP50, hwEV100: indoorHw)
            }
            XCTAssertEqual(exp.iso, minISO, accuracy: 1e-6)
            XCTAssertLessThan(exp.seconds, prevSeconds)
            prevSeconds = exp.seconds
        }

        let darkProduct = 30.0
        _ = ae.configure(mode: .bt1886, fps: 60, limits: limits, initial: .init(seconds: 1 / 100, iso: 400))
        ae.controlQueue.sync {}
        let dark60: AEExposure = ae.controlQueue.sync {
            ae.exposureForProduct(darkProduct, limits: limits, lP50: indoorLP50, hwEV100: indoorHw)
        }
        XCTAssertEqual(dark60.seconds, 1.0 / 60.0, accuracy: 1e-6)

        _ = ae.configure(mode: .bt1886, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 200))
        ae.controlQueue.sync {}
        let dark30: AEExposure = ae.controlQueue.sync {
            ae.exposureForProduct(darkProduct, limits: limits, lP50: indoorLP50, hwEV100: indoorHw)
        }
        XCTAssertEqual(dark30.seconds, 1.0 / 50.0, accuracy: 1e-6)

        let manualLimits = AEHardwareLimits(minISO: minISO, maxISO: 1600, minSeconds: 1 / 200, maxSeconds: 1 / 200)
        let manualAE = ExposureAEController()
        manualAE.setMainsFrequency(.hz50)
        _ = manualAE.configure(mode: .bt1886, fps: 30, limits: manualLimits, initial: .init(seconds: 1 / 200, iso: 400))
        manualAE.controlQueue.sync {}
        let manual: AEExposure = manualAE.controlQueue.sync {
            manualAE.exposureForProduct(1.2, limits: manualLimits, lP50: indoorLP50, hwEV100: indoorHw)
        }
        XCTAssertEqual(manual.seconds, 1.0 / 200.0, accuracy: 1e-9)
        XCTAssertEqual(manual.iso, min(1600.0, max(minISO, 1.2 / (1.0 / 200.0))), accuracy: 1e-6)

        func medianEV100(lP50: Double, hw: Double) -> Double { hw + log2(max(lP50, 1e-4) / 0.18) }
        let lLo = 0.18 * exp2(10.79 - 9.0)
        let lHi = 0.18 * exp2(10.81 - 9.0)
        XCTAssertLessThan(medianEV100(lP50: lLo, hw: 9.0), 10.8)
        XCTAssertGreaterThan(medianEV100(lP50: lHi, hw: 9.0), 10.8)
        let boundaryProduct = 0.32
        let aeBoundary = ExposureAEController()
        aeBoundary.setMainsFrequency(.hz50)
        _ = aeBoundary.configure(mode: .bt1886, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 200))
        aeBoundary.controlQueue.sync {}
        let pLo: AEExposure = aeBoundary.controlQueue.sync {
            aeBoundary.exposureForProduct(boundaryProduct, limits: limits, lP50: lLo, hwEV100: 9.0)
        }
        let pHi: AEExposure = aeBoundary.controlQueue.sync {
            aeBoundary.exposureForProduct(boundaryProduct, limits: limits, lP50: lHi, hwEV100: 9.0)
        }
        let ratio = (pLo.seconds * pLo.iso) / (pHi.seconds * pHi.iso)
        XCTAssertLessThan(abs(log2(ratio)), 0.01)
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
        XCTAssertNil(CameraTierNegotiator.negotiate(lens: sdrOnly, request: CameraTierRequest(
            isStandardNaturalColor: true, proAppleLogEnabled: false,
            resolution: .fhd1080p, fps: 30, forceTierBMock: false)))
    }

    func testCaptureTierS9ActiveTierMapsShaderIndicesNotIdtMode() {
        XCTAssertEqual(CaptureTier.s.s9ActiveTier, 0)
        XCTAssertEqual(CaptureTier.a.s9ActiveTier, 1)
        XCTAssertEqual(CaptureTier.b.s9ActiveTier, 1)
        XCTAssertEqual(CaptureTier.s.idtMode, 2)
        XCTAssertEqual(CaptureTier.a.idtMode, 0)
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

    func testPhotoHarmonicSafeRungs50And60Hz() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 3200, minSeconds: 1e-5, maxSeconds: 1.0)
        let hz50 = AEShutterPolicy.safeRungs(mains: .hz50, limits: limits, fps: 30, photoMode: true)
        XCTAssertTrue(hz50.prefix(4).allSatisfy { rung in
            [1.0 / 25.0, 3.0 / 100.0, 1.0 / 50.0, 1.0 / 100.0].contains(where: { abs($0 - rung) < 1e-9 })
        })
        let hz60 = AEShutterPolicy.safeRungs(mains: .hz60, limits: limits, fps: 30, photoMode: true)
        XCTAssertTrue(hz60.prefix(4).allSatisfy { rung in
            [1.0 / 30.0, 1.0 / 40.0, 1.0 / 60.0, 1.0 / 120.0].contains(where: { abs($0 - rung) < 1e-9 })
        })
    }

    func testPhotoAntiFlickerHarmonicRungsAndHysteresis() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 3200, minSeconds: 1e-5, maxSeconds: 1.0)
        let current = AEExposure(seconds: 1.0 / 100.0, iso: 100)
        var harmonicK = 1
        func step(_ product: Double) -> AEExposure {
            AEShutterPolicy.photoTarget(product: product, current: current, limits: limits,
                                        mains: .hz50, fps: 30, harmonicK: &harmonicK)
        }

        let initial = step(5.0)
        XCTAssertEqual(harmonicK, 1)
        XCTAssertEqual(initial.seconds, 1.0 / 100.0, accuracy: 1e-6)
        XCTAssertEqual(initial.iso, 500.0, accuracy: 1e-3)

        var stayedK1 = initial
        for _ in 0..<20 { stayedK1 = step(5.2) }
        XCTAssertEqual(harmonicK, 1)

        var shiftedK2 = stayedK1
        for _ in 0..<30 { shiftedK2 = step(6.5) }
        XCTAssertEqual(harmonicK, 2)
        XCTAssertEqual(shiftedK2.seconds, 2.0 / 100.0, accuracy: 1e-6)

        var heldK2 = shiftedK2
        for _ in 0..<30 { heldK2 = step(4.0) }
        XCTAssertEqual(harmonicK, 2)

        var droppedK1 = heldK2
        for _ in 0..<30 { droppedK1 = step(3.0) }
        XCTAssertEqual(harmonicK, 1)
        XCTAssertEqual(droppedK1.seconds, 1.0 / 100.0, accuracy: 1e-6)

        harmonicK = 1
        let s60 = AEShutterPolicy.photoTarget(product: 2.0, current: current, limits: limits,
                                              mains: .hz60, fps: 30, harmonicK: &harmonicK)
        XCTAssertEqual(s60.seconds, 1.0 / 120.0, accuracy: 1e-6)
    }

    func testPhotoAntiFlickerOutdoorUnlockAndHysteresis() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 3200, minSeconds: 1e-5, maxSeconds: 1.0)
        let controller = ExposureAEController()
        controller.setPhotoMode(true)
        controller.setMainsFrequency(.hz50)
        _ = controller.configure(mode: .bt1886, fps: 30, limits: limits, initial: AEExposure(seconds: 1.0 / 100.0, iso: 100))
        controller.controlQueue.sync {}

        func step(_ product: Double) -> AEExposure {
            controller.controlQueue.sync {
                controller.exposureForProduct(product, limits: limits, lP50: 0.18, hwEV100: 10)
            }
        }

        let indoor = step(0.45)
        XCTAssertEqual(indoor.seconds, 1.0 / 100.0, accuracy: 1e-6)

        var outdoor = indoor
        for _ in 0..<60 { outdoor = step(0.001) }
        XCTAssertEqual(outdoor.seconds, 1.0 / 10000.0, accuracy: 1e-6)
        XCTAssertEqual(outdoor.iso, 50.0, accuracy: 1e-6)

        var heldOutdoor = outdoor
        for _ in 0..<40 { heldOutdoor = step(0.55) }
        XCTAssertEqual(heldOutdoor.iso, 50.0, accuracy: 1e-6)

        var relocked = heldOutdoor
        for _ in 0..<40 { relocked = step(0.75) }
        XCTAssertEqual(relocked.seconds, 1.0 / 100.0, accuracy: 1e-6)
    }

    func testBurstLockPausesAEAdmissionAndRestoresContext() {
        let ae = ExposureAEController()
        ae.setActive(true)
        let preview = ae.frameContext!
        ae.setBurstLocked(true)
        XCTAssertNil(ae.frameContext)
        XCTAssertFalse(ae.accepts(preview))
        ae.setBurstLocked(false)
        let restored = ae.frameContext!
        XCTAssertFalse(ae.accepts(preview))
        XCTAssertTrue(ae.accepts(restored))
    }

    func testExportPipelineUsesRec709ColorTags() throws {
        let iosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let s9 = try String(contentsOf: iosRoot.appendingPathComponent("Media/S9StillPhotoExporter.swift"), encoding: .utf8)
        let vt = try String(contentsOf: iosRoot.appendingPathComponent("Media/VTPrewarmEncoderSink.swift"), encoding: .utf8)
        let probe = try String(contentsOf: iosRoot.appendingPathComponent("App/M0Harness/M0ProbeRenderer.swift"), encoding: .utf8)
        XCTAssertTrue(s9.contains("workingColorSpace") && s9.contains("itur_709"))
        XCTAssertTrue(vt.contains("kCVImageBufferColorPrimaries_ITU_R_709_2"))
        XCTAssertTrue(probe.contains("CGColorSpace.itur_709"))
    }

    func testExposureGuardsWithoutPreviewTrimGain() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 1600, minSeconds: 1e-5, maxSeconds: 1)
        let ae = ExposureAEController()
        ae.smoothMode = true
        ae.setActive(true)
        _ = ae.configure(mode: .hlg, fps: 30, limits: limits,
                         initial: AEExposure(seconds: 1 / 50, iso: 100))
        ae.apply = { _, _, _ in }
        ae.controlQueue.sync {}

        let dark = AELinearPercentiles(p25: 0.001, p50: 0.02, p75: 0.03, p95: 0.18, p98: 0.22, p99: 0.25)
        let darkRoom: (step: Float, pullDown: Float, effective: Float) = ae.controlQueue.sync {
            ae.proStepEV(l: dark, pts: 1, recording: false, dt: 1 / 30, faceSkin: FaceSkinTelemetry(), hwEV100: 4.5)
        }
        XCTAssertLessThanOrEqual(darkRoom.pullDown, 1.21)

        var skin = FaceSkinTelemetry()
        skin.isValid = true
        skin.areaRatio = 0.14
        skin.confidence = 1.0
        skin.skinP75LinY = 0.03
        skin.skinP95LinY = 0.10
        let backlit = AELinearPercentiles(p25: 0.01, p50: 0.03, p75: 0.08, p95: 0.55, p98: 0.62, p99: 0.68)
        ae.setLutMounted(false)
        ae.controlQueue.sync {}
        for _ in 0..<8 { ae.controlQueue.sync {
            _ = ae.proStepEV(l: backlit, pts: 1, recording: false, dt: 1 / 30, faceSkin: skin, hwEV100: 11)
        } }
        let unmounted: (step: Float, pullDown: Float, effective: Float) = ae.controlQueue.sync {
            ae.proStepEV(l: backlit, pts: 2, recording: false, dt: 1 / 30, faceSkin: skin, hwEV100: 11)
        }
        ae.setLutMounted(true)
        _ = ae.configure(mode: .hlg, fps: 30, limits: limits, initial: AEExposure(seconds: 1 / 50, iso: 100))
        ae.controlQueue.sync {}
        for _ in 0..<8 { ae.controlQueue.sync {
            _ = ae.proStepEV(l: backlit, pts: 1, recording: false, dt: 1 / 30, faceSkin: skin, hwEV100: 11)
        } }
        let mounted: (step: Float, pullDown: Float, effective: Float) = ae.controlQueue.sync {
            ae.proStepEV(l: backlit, pts: 2, recording: false, dt: 1 / 30, faceSkin: skin, hwEV100: 11)
        }
        XCTAssertLessThanOrEqual(mounted.effective, unmounted.effective + 0.46)
    }

    func testClosedLoopHardwareDelayedRecordingAEHasZeroHunting() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 6400, minSeconds: 1.0 / 10000.0, maxSeconds: 1.0 / 30.0)
        let ae = ExposureAEController()
        ae.smoothMode = true
        ae.setMainsFrequency(.hz50)
        ae.setActive(true)
        ae.setRecordingLocksExposure(false)
        let initial = AEExposure(seconds: 1.0 / 50.0, iso: 200)
        _ = ae.configure(mode: .hlg, fps: 60, limits: limits, initial: initial, waitForInitialSync: false)
        _ = ae.setRecording(true)
        let context = ae.frameContext!
        ae.controlQueue.sync {}

        var scheduled: [(applyPTS: Double, product: Double)] = []
        var activeProduct = initial.seconds * initial.iso
        var currentPTS = 0.0
        var applyCount = 0
        ae.apply = { target, ctx, completion in
            applyCount += 1
            let syncPTS = CMTime(seconds: currentPTS + 3.0 / 60.0, preferredTimescale: 600)
            scheduled.append((applyPTS: syncPTS.seconds, product: target.seconds * target.iso))
            completion(true, syncPTS)
            _ = ctx
        }

        func hlgBin(forLinearY y: Double) -> Int {
            let y1 = max(1e-7, y / 1.427546)
            let e = pow(y1, 1.2)
            let a = 0.17883277, b = 0.28466892, c = 0.55991073
            let p = e <= 1.0 / 12.0 ? sqrt(3.0 * e) : a * log(12.0 * e - b) + c
            return min(255, max(0, Int((p * 255.0).rounded())))
        }

        // Phase 1: static indoor scene with +/-2.5% flicker noise + 3-frame hardware pipeline delay.
        // Initial activeProduct = 4.0; scene radiance 0.04 -> y = 0.16 (exact keyTarget = 0.160).
        var steadyProducts: [Double] = []
        for frame in 1...120 {
            let ptsSec = Double(frame) / 60.0
            currentPTS = ptsSec
            while let first = scheduled.first, ptsSec >= first.applyPTS - 1e-6 {
                activeProduct = first.product
                scheduled.removeFirst()
            }
            let jitter = 1.0 + 0.025 * sin(Double(frame) * 0.7)
            let yMid = 0.04 * activeProduct * jitter
            var counts = [UInt32](repeating: 0, count: 256)
            counts[hlgBin(forLinearY: yMid)] = 800
            counts[hlgBin(forLinearY: yMid * 2.2)] = 150
            counts[hlgBin(forLinearY: yMid * 3.0)] = 50
            ae.submit(counts: counts, pts: CMTime(seconds: ptsSec, preferredTimescale: 600),
                      context: context, actualExposureProduct: activeProduct)
            ae.controlQueue.sync {}
            if frame >= 40 { steadyProducts.append(log2(activeProduct)) }
        }
        let staticRangeEV = (steadyProducts.max() ?? 0) - (steadyProducts.min() ?? 0)
        XCTAssertLessThan(staticRangeEV, 0.05)

        // Phase 2: step scene brightness +2.0 EV (scene radiance 0.04 -> 0.16) and track to steady state.
        var stepProducts: [Double] = []
        for frame in 121...840 {
            let ptsSec = Double(frame) / 60.0
            currentPTS = ptsSec
            while let first = scheduled.first, ptsSec >= first.applyPTS - 1e-6 {
                activeProduct = first.product
                scheduled.removeFirst()
            }
            let yMid = 0.16 * activeProduct
            var counts = [UInt32](repeating: 0, count: 256)
            counts[hlgBin(forLinearY: yMid)] = 800
            counts[hlgBin(forLinearY: yMid * 2.2)] = 150
            counts[hlgBin(forLinearY: yMid * 3.0)] = 50
            ae.submit(counts: counts, pts: CMTime(seconds: ptsSec, preferredTimescale: 600),
                      context: context, actualExposureProduct: activeProduct)
            ae.controlQueue.sync {}
            stepProducts.append(log2(activeProduct))
        }
        let convergedEV = stepProducts.suffix(30)
        let tailRangeEV = (convergedEV.max() ?? 0) - (convergedEV.min() ?? 0)
        XCTAssertLessThan(tailRangeEV, 0.05)
        XCTAssertGreaterThan(applyCount, 0)
    }

    func testClosedLoopAWBFixedPointWarmRetentionAndGreenCast() {
        // Simulate 3200K warm scene with green Duv offset (+0.009 -> ~+17.4 tint) in linear Rec.709.
        let sceneTemp = 3200.0
        let sceneMired = 1_000_000.0 / sceneTemp
        let sceneDuv = 0.009

        func linearRec709(u: Double, v: Double) -> SIMD3<Float> {
            let denom = 2.0 * u - 8.0 * v + 4.0
            let x = 3.0 * u / denom
            let y = 2.0 * v / denom
            let Y = 0.35
            let X = Y * (x / y)
            let Z = Y * ((1.0 - x - y) / y)
            let r = 3.2404542 * X - 1.5371385 * Y - 0.4985314 * Z
            let g = -0.9692660 * X + 1.8760108 * Y + 0.0415560 * Z
            let b = 0.0556434 * X - 0.2040259 * Y + 1.0572252 * Z
            return SIMD3<Float>(Float(max(0.01, r)), Float(max(0.01, g)), Float(max(0.01, b)))
        }

        var camTemp = 5600.0
        var camTint = 0.0
        var state = CinemaAWBEstimator.CinemaAWBState()
        var temps: [Double] = []
        var tints: [Double] = []
        for _ in 0..<70 {
            let camMired = 1_000_000.0 / camTemp
            let duvShift = camTint / CinemaAWBEstimator.kDuvToTintScale
            // Residual UV is shifted in Mired/Duv space around D65 proportionally to (scene - cam).
            let remCCT = max(2000.0, min(12000.0, 1_000_000.0 / max(60.0, CinemaAWBEstimator.d65Mired + (sceneMired - camMired))))
            let remDuv = (sceneDuv - CinemaAWBEstimator.d65Duv) - duvShift
            let pUV = CinemaAWBEstimator.planckianUV(cct: remCCT)
            let tp = CinemaAWBEstimator.planckianUV(cct: remCCT + 10)
            let tm = CinemaAWBEstimator.planckianUV(cct: remCCT - 10)
            let dx = tp.u - tm.u, dy = tp.v - tm.v
            let dl = hypot(dx, dy)
            let rUV = (u: pUV.u + (CinemaAWBEstimator.d65Duv + remDuv) * (dy / dl),
                       v: pUV.v + (CinemaAWBEstimator.d65Duv + remDuv) * (-dx / dl))
            let px = linearRec709(u: rUV.u, v: rUV.v)
            let cell = SIMD4<Float>(px.x, px.y, px.z, 0.50)
            let grid = [SIMD4<Float>](repeating: cell, count: CinemaAWBEstimator.gridWidth * CinemaAWBEstimator.gridHeight)
            if let out = CinemaAWBEstimator.fuse(grid: grid, faceSkin: FaceSkinTelemetry(),
                                                smoothedFaceWeight: 0, currentTemp: camTemp, currentTint: camTint,
                                                sceneEV100: 5.5, awbTemporalAlpha: 0.35, profile: .standard, state: &state) {
                camTemp = out.temperature
                camTint = out.tint
            }
            temps.append(camTemp)
            tints.append(camTint)
        }
        // Should retain ~26% warmth (fixed-point ~3600-4150K, NOT collapse to 3200K) and remove green cast (~+17.4 tint).
        XCTAssertGreaterThan(camTemp, 3450)
        XCTAssertLessThan(camTemp, 4200)
        XCTAssertLessThan(abs(temps.last! - temps[45]), 20)
        XCTAssertGreaterThan(camTint, 12.0)
        XCTAssertLessThan(camTint, 22.0)
        XCTAssertLessThan(abs(tints.last! - tints[45]), 0.5)
    }

    #if H65_LIVE_UI
    func testCaptureLightweightSnapshotHandlesPrivateBgr10a2Texture() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgr10a2Unorm, width: 640, height: 360, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.shaderRead, .renderTarget]
        guard let privateTex = device.makeTexture(descriptor: desc),
              let cmd = commandQueue.makeCommandBuffer() else {
            return XCTFail("Failed to allocate private bgr10a2Unorm texture")
        }
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = privateTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0.25, green: 0.45, blue: 0.65, alpha: 1.0)
        rpd.colorAttachments[0].storeAction = .store
        do {
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else {
                return XCTFail("Failed to create clear pass")
            }
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
        }
        let ciContext = CIContext(mtlCommandQueue: commandQueue, options: [.cacheIntermediates: false])
        let snapshot = M0ProbeRenderer.renderLightweightSnapshot(
            from: privateTex, rotationQuadrants: 1, ciContext: ciContext)
        XCTAssertNotNil(snapshot)
        if let snapshot {
            XCTAssertGreaterThan(snapshot.size.height, snapshot.size.width)
            XCTAssertLessThanOrEqual(max(snapshot.size.width, snapshot.size.height), 360.5)
        }
    }
    #endif

    // MARK: - Phase 3: Night Contrast Weight, Shadow Lift Damping & Halation Convergence

    func testIndoorLowLightPreservesShadowLiftAndHalation() {
        // 室内暗光 (EV100 = 4.0, log2(p98 / p50) = 2.5)
        let p50 = 0.04
        let p98 = p50 * pow(2.0, 2.5)
        let indoor = AELinearPercentiles(p25: 0.02, p50: p50, p75: 0.08, p95: p98 * 0.85, p98: p98, p99: p98 * 1.1)
        let ncw = AEMeter.nightContrastWeight(indoor, sceneEV100: 4.0)
        XCTAssertEqual(ncw, 0.0, accuracy: 1e-6, "Indoor low light must have nightContrastWeight == 0")

        let om = OpticalModulator()
        let liftBaseline = om.computeShadowLiftUniform(activePullDownEV: 0.8, currentISO: 800, idtMode: 3)
        let liftGated = om.computeShadowLiftUniform(activePullDownEV: 0.8, currentISO: 800, idtMode: 3, nightContrastWeight: Float(ncw))
        XCTAssertEqual(liftGated, liftBaseline, accuracy: 1e-6, "Shadow lift must be unmodified when nightContrastWeight == 0")

        let baseHalation: Float = 0.35
        let effectiveHalation = OpticalModulator.computeEffectiveHalationStrength(base: baseHalation, nightContrastWeight: Float(ncw))
        XCTAssertEqual(effectiveHalation, baseHalation, accuracy: 1e-6, "Halation strength must be unmodified when nightContrastWeight == 0")

        // 验证 darkFloorP50 保持 0.032 不下探
        let errIndoorFloor = AEMeter.s9Error(indoor, mode: .bt1886, biasEV: -3.0, sceneEV100: 4.0)
        let errDefaultFloor = AEMeter.s9Error(indoor, mode: .bt1886, biasEV: -3.0, sceneEV100: nil)
        XCTAssertEqual(errIndoorFloor, errDefaultFloor, accuracy: 2e-3)
        XCTAssertEqual(errIndoorFloor, log2(0.032 / p50), accuracy: 0.02)
    }

    func testHighContrastNightSceneDampsShadowLiftAndProbesDarkFloor() {
        // 高反差夜景 (EV100 = 4.0, log2(p98 / p50) = 5.8)
        let p50 = 0.02
        let p98 = p50 * pow(2.0, 5.8)
        let night = AELinearPercentiles(p25: 0.01, p50: p50, p75: 0.05, p95: p98 * 0.88, p98: p98, p99: p98 * 1.15)
        let ncw = AEMeter.nightContrastWeight(night, sceneEV100: 4.0)
        XCTAssertGreaterThan(ncw, 0.8, "High-contrast night scene must have nightContrastWeight > 0.8")

        let om = OpticalModulator()
        let liftBaseline = om.computeShadowLiftUniform(activePullDownEV: 0.8, currentISO: 800, idtMode: 3, nightContrastWeight: 0)
        let liftNight = om.computeShadowLiftUniform(activePullDownEV: 0.8, currentISO: 800, idtMode: 3, nightContrastWeight: Float(ncw))
        XCTAssertEqual(liftNight, liftBaseline, accuracy: 1e-6, "Shadow lift is not damped by nightContrastWeight")

        let baseHalation: Float = 0.35
        let effectiveHalation = OpticalModulator.computeEffectiveHalationStrength(base: baseHalation, nightContrastWeight: Float(ncw))
        XCTAssertLessThan(effectiveHalation, baseHalation * 0.60, "Halation strength must converge on high-contrast night scene")

        // 验证 darkFloorP50 从 0.032 下探至接近 0.008
        let veryDarkNight = AELinearPercentiles(p25: 0.001, p50: 0.003, p75: 0.01, p95: 0.50, p98: 0.003 * pow(2.0, 6.0), p99: 1.0)
        let ncwVeryDark = AEMeter.nightContrastWeight(veryDarkNight, sceneEV100: 4.0)
        XCTAssertGreaterThan(ncwVeryDark, 0.8)
        let errWithGating = AEMeter.s9Error(veryDarkNight, mode: .bt1886, sceneEV100: 4.0)
        let errLocked032 = AEMeter.s9Error(veryDarkNight, mode: .bt1886, sceneEV100: nil) + AEMeter.evAdaptiveBiasEV(sceneEV100: 4.0)
        XCTAssertLessThan(errWithGating, errLocked032, "effectiveDarkFloorP50 down-probing must avoid over-exposing dark sky")

        // 验证 ExposureAEController 暴露线程安全的 currentNightContrastWeight
        let ae = ExposureAEController()
        let limits = AEHardwareLimits(minISO: 50, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1)
        _ = ae.configure(mode: .bt1886, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 800))
        ae.controlQueue.sync {
            for i in 0..<30 {
                _ = ae.proStepEV(l: night, pts: Double(i) * (1.0 / 30.0), recording: false, dt: 1.0 / 30.0,
                                 faceSkin: FaceSkinTelemetry(), hwEV100: 4.0 - log2(p50 / 0.18))
            }
        }
        XCTAssertGreaterThan(ae.currentNightContrastWeight, 0.7, "ExposureAEController smoothed nightContrastWeight must converge toward rawNCW")

        // 高反差台灯：sceneEffective 受 maxPullDownEV 下拉封顶
        let deskLamp = AELinearPercentiles(p25: 0.002, p50: 0.008, p75: 0.02, p95: 1.8, p98: 2.2, p99: 2.8)
        let aeCap = ExposureAEController()
        _ = aeCap.configure(mode: .bt1886, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 800))
        aeCap.controlQueue.sync {}
        let proLamp: (step: Float, pullDown: Float, effective: Float) = aeCap.controlQueue.sync {
            aeCap.proStepEV(l: deskLamp, pts: 1.0, recording: false, dt: 1 / 30,
                            faceSkin: FaceSkinTelemetry(), hwEV100: 8.0)
        }
        let logLamp: (Double) -> Double = { log2(max($0, 1e-12)) }
        let keyLogLamp = 0.65 * logLamp(deskLamp.p50) + 0.35 * logLamp(deskLamp.p75)
        let rawKeyLamp = Float(log2(AEInputMode.bt1886.keyTarget) - keyLogLamp)
        let floorEV = rawKeyLamp - Float(AEInputMode.bt1886.maxPullDownEV)
        XCTAssertGreaterThanOrEqual(proLamp.effective, floorEV - 1e-4, "proStepEV effective respects maxPullDownEV floor")

        // lutMounted 时不重复扣减 headroomBiasEV
        let aeLut = ExposureAEController()
        _ = aeLut.configure(mode: .bt1886, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 800))
        aeLut.setLutHeadroomBiasEV(0.35)
        aeLut.controlQueue.sync {}
        let sceneFlat = AELinearPercentiles(p25: 0.10, p50: 0.18, p75: 0.22, p95: 0.40, p98: 0.48, p99: 0.55)
        let proUnmounted: (step: Float, pullDown: Float, effective: Float) = aeLut.controlQueue.sync {
            aeLut.proStepEV(l: sceneFlat, pts: 1.0, recording: false, dt: 1 / 30,
                            faceSkin: FaceSkinTelemetry(), hwEV100: 8.0)
        }
        aeLut.setLutMounted(true)
        aeLut.controlQueue.sync {}
        let proMounted: (step: Float, pullDown: Float, effective: Float) = aeLut.controlQueue.sync {
            aeLut.proStepEV(l: sceneFlat, pts: 2.0, recording: false, dt: 1 / 30,
                            faceSkin: FaceSkinTelemetry(), hwEV100: 8.0)
        }
        XCTAssertEqual(proMounted.effective - proUnmounted.effective, 0.35, accuracy: 1e-4,
                       "lutMounted skips headroomBiasEV subtraction in totalBias")
    }

    func testProHighKeyExposureInvariantWhiteWallAdaptive() {
        let limits = AEHardwareLimits(minISO: 50, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1)
        let ae = ExposureAEController()
        _ = ae.configure(mode: .hlg, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 200))
        ae.controlQueue.sync {}

        let whiteWall = AELinearPercentiles(p25: 0.38, p50: 0.44, p75: 0.50, p95: 0.54, p98: 0.56, p99: 0.58)
        let brightCoverage = 0.82
        let neutralRatio = 0.78
        let baseWeight = ExposureAEController.computeHighKeyWeight(
            l: whiteWall, sceneEV100: 8.0, brightCoverage: brightCoverage,
            neutralRatio: neutralRatio, faceWeight: 0)
        XCTAssertGreaterThan(baseWeight, 0.22)

        var wallEffective: Float = 0
        ae.controlQueue.sync {
            for i in 0..<120 {
                let pro = ae.proStepEV(l: whiteWall, pts: Double(i) / 30.0, recording: false, dt: 1 / 30,
                    faceSkin: FaceSkinTelemetry(), hwEV100: 10.0,
                    brightCoverage: brightCoverage, neutralRatio: neutralRatio)
                wallEffective = pro.effective
            }
        }
        let aeWallBase = ExposureAEController()
        _ = aeWallBase.configure(mode: .hlg, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 200))
        aeWallBase.controlQueue.sync {}
        let wallBaseline: Float = aeWallBase.controlQueue.sync {
            var baseline: Float = 0
            for i in 0..<120 {
                let pro = aeWallBase.proStepEV(l: whiteWall, pts: Double(i) / 30.0, recording: false, dt: 1 / 30,
                    faceSkin: FaceSkinTelemetry(), hwEV100: 10.0, brightCoverage: 0, neutralRatio: 0)
                baseline = pro.effective
            }
            return baseline
        }
        XCTAssertGreaterThan(wallEffective - wallBaseline, 0.70)
        XCTAssertLessThanOrEqual(wallEffective - wallBaseline, 1.0 + 1e-4)

        let hotCeil = AELinearPercentiles(p25: 0.20, p50: 0.35, p75: 0.65, p95: 0.95, p98: 1.05, p99: 1.20)
        let rawHot = ae.controlQueue.sync {
            ae.proStepEV(l: hotCeil, pts: 5.0, recording: false, dt: 1 / 30,
                faceSkin: FaceSkinTelemetry(), hwEV100: 11.0, brightCoverage: 0, neutralRatio: 0).effective
        }
        let hotWithKey = ae.controlQueue.sync {
            for _ in 0..<60 {
                _ = ae.proStepEV(l: hotCeil, pts: 6.0, recording: false, dt: 1 / 30,
                    faceSkin: FaceSkinTelemetry(), hwEV100: 11.0, brightCoverage: 0.9, neutralRatio: 0.9)
            }
            return ae.proStepEV(l: hotCeil, pts: 7.0, recording: false, dt: 1 / 30,
                faceSkin: FaceSkinTelemetry(), hwEV100: 11.0, brightCoverage: 0.9, neutralRatio: 0.9).effective
        }
        XCTAssertLessThanOrEqual(hotWithKey, rawHot + 1.0 + 1e-4, "high-key bonus capped at +1 EV under evCeil")
        XCTAssertLessThanOrEqual(hotWithKey, rawHot + 1e-3 + 1.0,
                                 "evCeil limits positive key lift on clipped highlights")

        let wBase = ExposureAEController.computeHighKeyWeight(
            l: whiteWall, sceneEV100: 8.0, brightCoverage: brightCoverage, neutralRatio: neutralRatio, faceWeight: 0)
        let scaled2x = AELinearPercentiles(p25: 0.76, p50: 0.88, p75: 1.0, p95: 1.08, p98: 1.12, p99: 1.16)
        let w2x = ExposureAEController.computeHighKeyWeight(
            l: scaled2x, sceneEV100: 8.0, brightCoverage: brightCoverage, neutralRatio: neutralRatio, faceWeight: 0)
        let scaledHalf = AELinearPercentiles(p25: 0.19, p50: 0.22, p75: 0.25, p95: 0.27, p98: 0.28, p99: 0.29)
        let wHalf = ExposureAEController.computeHighKeyWeight(
            l: scaledHalf, sceneEV100: 8.0, brightCoverage: brightCoverage, neutralRatio: neutralRatio, faceWeight: 0)
        XCTAssertEqual(wBase, w2x, accuracy: 1e-6)
        XCTAssertEqual(wBase, wHalf, accuracy: 1e-6)

        let backlit = AELinearPercentiles(p25: 0.04, p50: 0.10, p75: 0.55, p95: 0.72, p98: 0.85, p99: 1.0)
        XCTAssertEqual(ExposureAEController.computeHighKeyWeight(
            l: backlit, sceneEV100: 8.0, brightCoverage: brightCoverage, neutralRatio: neutralRatio, faceWeight: 0), 0,
            accuracy: 1e-6)
        let darkScene = AELinearPercentiles(p25: 0.01, p50: 0.02, p75: 0.03, p95: 0.05, p98: 0.06, p99: 0.08)
        XCTAssertEqual(ExposureAEController.computeHighKeyWeight(
            l: darkScene, sceneEV100: 1.5, brightCoverage: brightCoverage, neutralRatio: neutralRatio, faceWeight: 0), 0,
            accuracy: 1e-6)

        let aePhoto = ExposureAEController()
        _ = aePhoto.configure(mode: .hlg, fps: 30, limits: limits, initial: .init(seconds: 1 / 50, iso: 200))
        aePhoto.controlQueue.sync {}
        let videoBaseline = aePhoto.controlQueue.sync {
            aePhoto.proStepEV(l: whiteWall, pts: 20.0, recording: false, dt: 1 / 30,
                faceSkin: FaceSkinTelemetry(), hwEV100: 10.0, brightCoverage: 0, neutralRatio: 0).effective
        }
        aePhoto.setPhotoMode(true)
        aePhoto.controlQueue.sync {}
        let photoEffective = aePhoto.controlQueue.sync {
            for i in 0..<30 {
                _ = aePhoto.proStepEV(l: whiteWall, pts: 20.0 + Double(i) / 30.0, recording: false, dt: 1 / 30,
                    faceSkin: FaceSkinTelemetry(), hwEV100: 10.0,
                    brightCoverage: brightCoverage, neutralRatio: neutralRatio)
            }
            return aePhoto.proStepEV(l: whiteWall, pts: 22.0, recording: false, dt: 1 / 30,
                faceSkin: FaceSkinTelemetry(), hwEV100: 10.0,
                brightCoverage: brightCoverage, neutralRatio: neutralRatio).effective
        }
        XCTAssertEqual(photoEffective, videoBaseline, accuracy: 1e-4, "photoMode disables high-key path")

        ae.controlQueue.sync {}
        let spotPro = ae.controlQueue.sync {
            ae.proStepEV(l: whiteWall, pts: 1.0, recording: false, dt: 1 / 30,
                faceSkin: FaceSkinTelemetry(), hwEV100: 10.0, spotMean: 0.45,
                brightCoverage: brightCoverage, neutralRatio: neutralRatio).effective
        }
        let spotNoHighKey = ae.controlQueue.sync {
            ae.proStepEV(l: whiteWall, pts: 2.0, recording: false, dt: 1 / 30,
                faceSkin: FaceSkinTelemetry(), hwEV100: 10.0, spotMean: 0.45,
                brightCoverage: 0, neutralRatio: 0).effective
        }
        XCTAssertEqual(spotPro, spotNoHighKey, accuracy: 1e-4, "spot metering disables high-key bonus")
    }
}
