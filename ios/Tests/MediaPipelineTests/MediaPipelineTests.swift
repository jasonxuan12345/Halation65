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
