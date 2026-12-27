import XCTest
import CoreVideo
import Metal
import UIKit
@testable import Halation65M0

final class MediaPipelineTests: XCTestCase {
    func testStep5AudioOwnershipAndCrossingTrim() throws {
        let report = try M3Step3AudioValidation.run()
        XCTAssertTrue(report.passed, report.failures.joined(separator: ", "))
        XCTAssertEqual(report.cycles, 50)
    }
    func testStep5DestinationDepthIndependentOfCameraIDT() throws {
        let results = try M3Step2GPUValidation.run(device: XCTUnwrap(MTLCreateSystemDefaultDevice()), crossDepth: true)
        XCTAssertEqual(results.count, 4)
        XCTAssertTrue(results.allSatisfy(\.passed))
    }
    func testStep5VFRKeepsSourceClockAndDetectsPCMGap() {
        var timing = MediaTimingAudit()
        timing.video(pts: 10, duration: 1.0 / 60)
        timing.video(pts: 10.5, duration: 1.0 / 60)
        XCTAssertEqual(timing.maxVideoGapSeconds, 0.5, accuracy: 1e-9)
        timing.audio(pts: 10, frames: 480, rate: 48000)
        timing.audio(pts: 10.01, frames: 480, rate: 48000)
        XCTAssertEqual(timing.audioDiscontinuities, 0)
        timing.audio(pts: 10.022, frames: 480, rate: 48000)
        XCTAssertEqual(timing.audioDiscontinuities, 1)
        XCTAssertEqual(timing.audioSampleClockErrorSeconds ?? 0, 0.002, accuracy: 1e-9)
    }
    func testStep2FullPlanePackingAndLeftApron() throws {
        let results = try M3Step2GPUValidation.run(device: XCTUnwrap(MTLCreateSystemDefaultDevice()))
        XCTAssertEqual(results.count,4)
        for result in results {
            XCTAssertTrue(result.passed,"\(result.bitDepth) bit \(result.fixture)")
            XCTAssertEqual(result.lumaChecks,3840*2160)
            XCTAssertEqual(result.chromaChecks,1920*1080*2)
        }
    }
    func testProfileValidationAndBitRates() {
        XCTAssertEqual(VideoEncodingProfile.hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: 30).baseBitRate, 60_000_000)
        XCTAssertEqual(VideoEncodingProfile.hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: 60).baseBitRate, 90_000_000)
        XCTAssertFalse(VideoEncodingProfile.hevc10BitSDR_1_1_1(width: 3839, height: 2160, fps: 60).isValid)
    }

    func test1080pEncodingProfilesAndBitRates() {
        for fps in [24, 30, 60] {
            XCTAssertTrue(VideoEncodingProfile.hevc10BitSDR_1_1_1(width: 1920, height: 1080, fps: fps).isValid)
            XCTAssertTrue(VideoEncodingProfile.hevc8BitSDR_1_1_1(width: 1920, height: 1080, fps: fps).isValid)
        }
        XCTAssertEqual(VideoEncodingProfile.hevc10BitSDR_1_1_1(width: 1920, height: 1080, fps: 24).baseBitRate, 15_000_000)
        XCTAssertEqual(VideoEncodingProfile.hevc10BitSDR_1_1_1(width: 1920, height: 1080, fps: 30).baseBitRate, 15_000_000)
        XCTAssertEqual(VideoEncodingProfile.hevc8BitSDR_1_1_1(width: 1920, height: 1080, fps: 60).baseBitRate, 22_500_000)
    }

    func testOrientationMatrixUsesEncodedBufferSize() {
        XCTAssertEqual(RecordingOrientation.portrait.matrix(), [0, 1, -1, 0, 2160, 0])
        XCTAssertEqual(RecordingOrientation.portrait.matrix(width: 1920, height: 1080), [0, 1, -1, 0, 1080, 0])
        XCTAssertEqual(RecordingOrientation.landscapeRight.matrix(width: 1920, height: 1080), [-1, 0, 0, -1, 1920, 1080])
        XCTAssertEqual(RecordingOrientation.portraitUpsideDown.matrix(width: 1920, height: 1080), [0, -1, 1, 0, 0, 1920])
    }

    func test4032x3024MakeUniformsSourceScale() {
        let params = OpticalControlParams.defaults(for: .s)
        let u = OpticalModulator().makeUniforms(tier: .s, topLeftChroma: true, params: params,
            rotationQuadrants: 0, histSlot: 0, frameSeq: 0, debugViewMode: 0,
            sourceWidth: 4032, sourceHeight: 3024)
        XCTAssertEqual(u.invSource4KSize.x, 1.0 / 4032.0, accuracy: 1e-8)
        XCTAssertEqual(u.invSource4KSize.y, 1.0 / 3024.0, accuracy: 1e-8)
        XCTAssertEqual(u.vignetteAspect, 4032.0 / 3024.0, accuracy: 1e-8)
    }

    func test1080pMakeUniformsSourceScale() {
        let params = OpticalControlParams.defaults(for: .s)
        let u4k = OpticalModulator().makeUniforms(tier: .s, topLeftChroma: true, params: params,
            rotationQuadrants: 0, histSlot: 0, frameSeq: 0, debugViewMode: 0)
        XCTAssertEqual(u4k.invSource4KSize.x, 1.0 / 3840.0, accuracy: 1e-8)
        XCTAssertEqual(u4k.invSource4KSize.y, 1.0 / 2160.0, accuracy: 1e-8)
        XCTAssertEqual(u4k.invChromaSize.x, 1.0 / 1920.0, accuracy: 1e-8)
        XCTAssertEqual(u4k.invChromaSize.y, 1.0 / 1080.0, accuracy: 1e-8)
        let u = OpticalModulator().makeUniforms(tier: .s, topLeftChroma: true, params: params,
            rotationQuadrants: 0, histSlot: 0, frameSeq: 0, debugViewMode: 0,
            sourceWidth: 1920, sourceHeight: 1080)
        XCTAssertEqual(u.invSource4KSize.x, 1.0 / 1920.0, accuracy: 1e-8)
        XCTAssertEqual(u.invSource4KSize.y, 1.0 / 1080.0, accuracy: 1e-8)
        XCTAssertEqual(u.invChromaSize.x, 2.0 / 1920.0, accuracy: 1e-8)
        XCTAssertEqual(u.invChromaSize.y, 2.0 / 1080.0, accuracy: 1e-8)
        XCTAssertEqual(u.chromaPhaseOffset.x, -0.25 / 960.0 * params.chromaOffsetScale, accuracy: 1e-8)
        XCTAssertEqual(u.chromaPhaseOffset.y, -0.25 / 540.0 * params.chromaOffsetScale, accuracy: 1e-8)
        XCTAssertEqual(u.vignetteAspect, 1920.0 / 1080.0, accuracy: 1e-8)
        let centered = OpticalModulator().makeUniforms(tier: .s, topLeftChroma: false, params: params,
            rotationQuadrants: 0, histSlot: 0, frameSeq: 0, debugViewMode: 0,
            sourceWidth: 1920, sourceHeight: 1080)
        XCTAssertEqual(centered.chromaPhaseOffset.x, 0)
        XCTAssertEqual(centered.chromaPhaseOffset.y, 0)
    }

    func testOpticalFilterUniformsABIAndDiffusionTables() {
        XCTAssertEqual(MemoryLayout<OpticalFilterUniforms>.size, 64)
        XCTAssertEqual(MemoryLayout<OpticalFilterUniforms>.alignment, 16)
        XCTAssertEqual(MemoryLayout<OpticalFilterUniforms>.stride, 64)

        let off = OpticalModulator.makeOpticalFilterUniforms(state: .off)
        XCTAssertEqual(off.diffusionType, 0 as UInt32)
        XCTAssertEqual(off.gndStops, 0)
        XCTAssertEqual(off.diffusionStrength, 0)

        func uniforms(for kind: OpticalDiffusionKind) -> OpticalFilterUniforms {
            OpticalModulator.makeOpticalFilterUniforms(
                state: OpticalFilterState(
                    diffusionKind: kind, diffusionStrength: 1,
                    gndStops: 0, gndCenterX: 0.5, gndCenterY: 0.33,
                    gndAngleDeg: 0, gndWidth: 0.35, gndFlipped: false))
        }
        let black = uniforms(for: .blackMist)
        let white = uniforms(for: .whiteMist)
        let pearl = uniforms(for: .pearlescent)
        XCTAssertEqual(black.diffusionType, 1 as UInt32)
        XCTAssertEqual(white.diffusionType, 2 as UInt32)
        XCTAssertEqual(pearl.diffusionType, 3 as UInt32)
        XCTAssertGreaterThan(black.shadowProtect, white.shadowProtect)
        XCTAssertGreaterThan(black.shadowProtect, pearl.shadowProtect)
        XCTAssertGreaterThan(white.midtoneScatter, black.midtoneScatter)
        XCTAssertGreaterThan(white.midtoneScatter, pearl.midtoneScatter)
        XCTAssertGreaterThan(pearl.edgeProtect, black.edgeProtect)
        XCTAssertGreaterThan(pearl.edgeProtect, white.edgeProtect)
        XCTAssertGreaterThan(pearl.warmTint, black.warmTint)
        XCTAssertGreaterThan(pearl.warmTint, white.warmTint)
        XCTAssertEqual(black.warmTint, 0)
        XCTAssertEqual(white.warmTint, 0)
    }

    func testOpticalFilterGNDAffinePlaneGeometry() {
        func planeT(_ uniforms: OpticalFilterUniforms, x: Float, y: Float) -> Float {
            let s = uniforms.gndAx * x + uniforms.gndAy * y + uniforms.gndB
            return min(1, max(0, s + 0.5))
        }
        func gndState(angle: Float, flipped: Bool) -> OpticalFilterState {
            OpticalFilterState(
                diffusionKind: .off, diffusionStrength: 0,
                gndStops: 2, gndCenterX: 0.5, gndCenterY: 0.33,
                gndAngleDeg: angle, gndWidth: 0.35, gndFlipped: flipped)
        }

        let upright = OpticalModulator.makeOpticalFilterUniforms(state: gndState(angle: 0, flipped: false))
        XCTAssertEqual(upright.gndStops, 2)
        XCTAssertGreaterThan(planeT(upright, x: 0.5, y: 0.08), 0.95)
        XCTAssertLessThan(planeT(upright, x: 0.5, y: 0.92), 0.05)
        XCTAssertEqual(planeT(upright, x: 0.5, y: 0.33), 0.5, accuracy: 0.02)

        let flipped = OpticalModulator.makeOpticalFilterUniforms(state: gndState(angle: 0, flipped: true))
        XCTAssertLessThan(planeT(flipped, x: 0.5, y: 0.08), 0.05)
        XCTAssertGreaterThan(planeT(flipped, x: 0.5, y: 0.92), 0.95)

        let rotated = OpticalModulator.makeOpticalFilterUniforms(state: gndState(angle: 90, flipped: false))
        let left = planeT(rotated, x: 0.08, y: 0.33)
        let right = planeT(rotated, x: 0.92, y: 0.33)
        XCTAssertGreaterThan(abs(left - right), 0.6)
        XCTAssertEqual(planeT(rotated, x: 0.5, y: 0.33), 0.5, accuracy: 0.02)

        for aspect in [Float(9.0 / 16.0), Float(16.0 / 9.0), Float(4.0 / 3.0)] {
            for mirrored in [false, true] {
                let uniforms = OpticalModulator.makeOpticalFilterUniforms(
                    state: gndState(angle: 0, flipped: false),
                    mirrored: mirrored,
                    displayAspect: aspect)
                XCTAssertEqual(planeT(uniforms, x: 0.5, y: 0.33), 0.5, accuracy: 0.02)
            }
        }
    }

    func testDeviceTierPolicy1080pFallsBackWithoutSelecting4K() {
        let lens = LensCapability(id: "wide", name: "Wide", type: "wide", position: "back",
            isVirtual: false, formats: [
                FormatCapability(formatIndex: 0, nativeSubtype: "x420", width: 3840, height: 2160, fps: 24,
                    colorSpace: CaptureTier.s.rawValue, outputPixelFormats: [CaptureTier.s.pixelFormat],
                    outputPixelFormatNames: [], standardStabilization: true, error: nil),
                FormatCapability(formatIndex: 1, nativeSubtype: "x420", width: 1920, height: 1080, fps: 24,
                    colorSpace: CaptureTier.a.rawValue, outputPixelFormats: [CaptureTier.a.pixelFormat],
                    outputPixelFormatNames: [], standardStabilization: true, error: nil),
                FormatCapability(formatIndex: 2, nativeSubtype: "x420", width: 1920, height: 1080, fps: 24,
                    colorSpace: CaptureTier.b.rawValue, outputPixelFormats: [CaptureTier.b.pixelFormat],
                    outputPixelFormatNames: [], standardStabilization: true, error: nil)
            ], supportsCameraControl: false, error: nil)
        XCTAssertEqual(DeviceTierPolicy.select(lens: lens, fps: 24, requested: .s)?.tier, .s)
        XCTAssertNil(DeviceTierPolicy.select(lens: lens, fps: 24, requested: .s, resolution: .fhd1080p))
        let route = DeviceTierPolicy.select(lens: lens, fps: 24, resolution: .fhd1080p)
        XCTAssertEqual(route?.tier, .a)
        XCTAssertEqual(route?.width, Int32(1920))
        XCTAssertEqual(route?.height, Int32(1080))
        XCTAssertNotEqual(route?.width, Int32(3840))
    }
    func testSixBufferCeilingAndMetalMapping() throws {
        for tenBit in [true, false] {
            let profile: VideoEncodingProfile = tenBit ? .hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: 60)
                : .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: 60)
            let result = try M3Step1Validation.testPool(profile: profile)
            XCTAssertTrue(result.passed)
            XCTAssertGreaterThan(result.surfaceAllocationBytes, 0)
        }
    }
    func testRealInvalidSessionRecoveryAndRec709() throws {
        for tenBit in [true, false] {
            let profile: VideoEncodingProfile = tenBit ? .hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: 60)
                : .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: 60)
            XCTAssertTrue(try M3Step1Validation.testEncoder(profile: profile).passed)
        }
    }
    func testBackgroundNotificationRequiresStoppedGate() throws {
        let center = NotificationCenter()
        var stopped = false, gateChecks = 0
        let pool = try BoundedIOSurfaceBufferPool(
            profile: .hevc8BitSDR_1_1_1(width: 1920, height: 1080, fps: 30),
            notificationCenter: center, isRecordingFullyStopped: { gateChecks += 1; return stopped })
        var held: [CVPixelBuffer] = []
        for _ in 0..<6 { held.append(try XCTUnwrap(pool.acquire())) }
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(gateChecks, 1)
        XCTAssertNil(try pool.acquire())
        stopped = true; held.removeAll()
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(gateChecks, 2)
        XCTAssertNotNil(try pool.acquire())
    }
}
