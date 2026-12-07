import XCTest
@testable import Halation65UI

final class LiveIntegrationTests: XCTestCase {
    func testManualAndPriorityExposureRespectHardwareLimits() {
        let hw = AEHardwareLimits(minISO: 100, maxISO: 3200, minSeconds: 0.0001, maxSeconds: 1 / 24)
        let current = AEExposure(seconds: 1 / 50, iso: 200)
        var value = ExposureSettings()
        value.autoShutter = false; value.shutter = 120
        let shutterPriority = LiveCapturePolicy.exposure(value, hardware: hw, current: current)
        XCTAssertEqual(shutterPriority.limits.minSeconds, 1 / 120, accuracy: 1e-8)
        XCTAssertEqual(shutterPriority.limits.maxSeconds, 1 / 120, accuracy: 1e-8)
        XCTAssertEqual(shutterPriority.limits.minISO, 100)
        value.autoISO = false; value.iso = 6400
        let manual = LiveCapturePolicy.exposure(value, hardware: hw, current: current)
        XCTAssertEqual(manual.limits.minISO, 3200)
        XCTAssertEqual(manual.limits.maxISO, 3200)
        value.locked = true
        let locked = LiveCapturePolicy.exposure(value, hardware: hw, current: current)
        XCTAssertEqual(locked.initial.iso, current.iso)
        XCTAssertEqual(locked.initial.seconds, current.seconds)
    }

    func testPreviewFocusTransformsMatchShaderRotations() {
        let p = FocusPoint(x: 0.2, y: 0.7)
        XCTAssertEqual(LiveCapturePolicy.focusPoint(p, orientation: .landscapeLeft), p)
        let portrait = LiveCapturePolicy.focusPoint(p, orientation: .portrait)
        XCTAssertEqual(portrait.x, 0.7, accuracy: 1e-8)
        XCTAssertEqual(portrait.y, 0.8, accuracy: 1e-8)
        XCTAssertEqual(LiveCapturePolicy.orientationRotation(.portrait), 1)
        XCTAssertEqual(LiveCapturePolicy.orientationRotation(.landscapeLeft), 0)
    }

    func testNativeAutoExposurePolicyCoversAllExposureModes() {
        var settings = ExposureSettings()
        XCTAssertTrue(LiveCapturePolicy.usesNativeAutoExposure(settings))
        XCTAssertFalse(LiveCapturePolicy.shouldLockExposureDuringRecording(settings))

        settings = ExposureSettings()
        settings.autoShutter = false
        XCTAssertFalse(LiveCapturePolicy.usesNativeAutoExposure(settings))
        XCTAssertTrue(LiveCapturePolicy.shouldLockExposureDuringRecording(settings))

        settings = ExposureSettings()
        settings.autoISO = false
        XCTAssertFalse(LiveCapturePolicy.usesNativeAutoExposure(settings))
        XCTAssertTrue(LiveCapturePolicy.shouldLockExposureDuringRecording(settings))

        settings = ExposureSettings()
        settings.autoShutter = false
        settings.autoISO = false
        XCTAssertFalse(LiveCapturePolicy.usesNativeAutoExposure(settings))
        XCTAssertTrue(LiveCapturePolicy.shouldLockExposureDuringRecording(settings))

        settings = ExposureSettings()
        settings.locked = true
        XCTAssertFalse(LiveCapturePolicy.usesNativeAutoExposure(settings))
        XCTAssertTrue(LiveCapturePolicy.shouldLockExposureDuringRecording(settings))
    }

    func testAEMeterSmoothStepDeadbandAndClamp() {
        XCTAssertEqual(AEMeter.smoothStep(0.029, dt: 1 / 30), 0)
        XCTAssertEqual(AEMeter.smoothStep(-0.029, dt: 1 / 30), 0)
        XCTAssertLessThanOrEqual(AEMeter.smoothStep(4, dt: 1 / 30), 0.12)
        XCTAssertGreaterThanOrEqual(AEMeter.smoothStep(-4, dt: 1 / 30), -0.12)
        XCTAssertEqual(AEMeter.smoothStep(.nan, dt: 1 / 30), 0)
    }

    func testAEMeterSmoothStepConvergesWithoutOvershoot() {
        var error = 4.0
        var previous = error
        for _ in 0..<45 {
            let step = AEMeter.smoothStep(error, dt: 1.0 / 30.0)
            XCTAssertLessThanOrEqual(abs(step), 0.12)
            error -= step
            XCTAssertGreaterThanOrEqual(error, 0)
            XCTAssertLessThanOrEqual(error, previous)
            previous = error
        }
        XCTAssertLessThan(abs(error), 0.05)
    }

    func testBuiltInRecipesAreRealCubesAcceptedByM1() throws {
        let bridge = LutEngineBridge()
        for entry in LUTEntry.builtIns {
            let data = try LiveBuiltinLUTs.cube(id: entry.id)
            let parsed = try CubeLUTImporter.parse(String(decoding: data, as: UTF8.self))
            XCTAssertEqual(parsed.size, 33, "Expected 33^3 cube for \(entry.id)")
            XCTAssertFalse(parsed.isTechnicalLogBase, "Built-in \(entry.id) should stay Rec.709")
        }
        let base = try LiveBuiltinLUTs.cube(id: "soft-neutral")
        let look = try LiveBuiltinLUTs.cube(id: "amber-fade")
        XCTAssertEqual(bridge.loadCubes(base: base, baseName: "Rec709_SoftNeutral", look: look, lookName: "Rec709_AmberFade"), 0)
        let slot = bridge.reserveWriteSlot()
        XCTAssertGreaterThanOrEqual(slot, 0)
        XCTAssertEqual(bridge.bake(slot: slot, recipe: LutEngineBridge.defaultRecipe(mode: 2)), 0)
        bridge.cancelWrite()
    }

    @MainActor func testHardwareReadbackDoesNotModifySavedColorRecipe() {
        let ui = CameraUIModel(transport: MockCameraTransport(),
            storageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let grade = ui.grade
        ui.receive(.hardwareReadout(shutter: 100, iso: 400, temperature: 3200))
        XCTAssertEqual(ui.grade, grade)
        XCTAssertFalse(ui.isRecipeModified)
        XCTAssertEqual(ui.telemetry.actualTemperature, 3200)
    }

    func testDeviceTierPolicySelectsNative1080pAndFallsBackWithoutPicking4K() {
        let lens = Self.lens(formats: [
            Self.row(0, 3840, 2160, 24, .s), Self.row(1, 3840, 2160, 24, .a), Self.row(2, 3840, 2160, 24, .b),
            Self.row(3, 1920, 1080, 24, .a), Self.row(4, 1920, 1080, 24, .b),
            Self.row(5, 1920, 1080, 30, .a), Self.row(6, 1920, 1080, 30, .b)
        ])
        let fourK = DeviceTierPolicy.select(lens: lens, fps: 24, requested: .s, resolution: .uhd4k)
        XCTAssertEqual(fourK?.tier, .s)
        XCTAssertEqual(fourK?.width, Int32(3840))
        XCTAssertEqual(fourK?.height, Int32(2160))
        XCTAssertEqual(fourK?.resolution, .uhd4k)
        XCTAssertNil(DeviceTierPolicy.select(lens: lens, fps: 24, requested: .s, resolution: .fhd1080p))
        let hlg = DeviceTierPolicy.select(lens: lens, fps: 24, resolution: .fhd1080p)
        XCTAssertEqual(hlg?.tier, .a)
        XCTAssertEqual(hlg?.width, Int32(1920))
        XCTAssertEqual(hlg?.height, Int32(1080))
        XCTAssertEqual(hlg?.resolution, .fhd1080p)
        XCTAssertEqual(DeviceTierPolicy.select(lens: lens, fps: 24, requested: .b, resolution: .fhd1080p)?.tier, .b)
        XCTAssertNil(DeviceTierPolicy.select(lens: lens, fps: 60, resolution: .fhd1080p))
        let sdrOnly = Self.lens(formats: [Self.row(0, 1920, 1080, 30, .b)])
        XCTAssertEqual(DeviceTierPolicy.select(lens: sdrOnly, fps: 30, requested: .s, resolution: .fhd1080p), nil)
        XCTAssertEqual(DeviceTierPolicy.select(lens: sdrOnly, fps: 30, resolution: .fhd1080p)?.tier, .b)
        XCTAssertNil(DeviceTierPolicy.select(lens: sdrOnly, fps: 30, resolution: .uhd4k))
    }

    func testXPANCropRectFor4KAndPortrait() {
        let landscape = StillPhotoEncoder.cropRectForXPAN(width: 3840, height: 2160)
        XCTAssertEqual(landscape.minX, 0)
        XCTAssertEqual(landscape.width, 3840)
        XCTAssertGreaterThanOrEqual(landscape.minY, 0)
        XCTAssertLessThanOrEqual(landscape.maxY, 2160)
        XCTAssertEqual(landscape.minX, landscape.minX.rounded())
        XCTAssertEqual(landscape.minY, landscape.minY.rounded())
        XCTAssertEqual(landscape.width, landscape.width.rounded())
        XCTAssertEqual(landscape.height, landscape.height.rounded())
        XCTAssertEqual(landscape.width / landscape.height, 2.39, accuracy: 0.01)

        let portrait = StillPhotoEncoder.cropRectForXPAN(width: 2160, height: 3840)
        XCTAssertEqual(portrait.minX, 0)
        XCTAssertEqual(portrait.width, 2160)
        XCTAssertGreaterThanOrEqual(portrait.minY, 0)
        XCTAssertLessThanOrEqual(portrait.maxY, 3840)
        XCTAssertEqual(portrait.minX, portrait.minX.rounded())
        XCTAssertEqual(portrait.minY, portrait.minY.rounded())
        XCTAssertEqual(portrait.width, portrait.width.rounded())
        XCTAssertEqual(portrait.height, portrait.height.rounded())
        XCTAssertEqual(portrait.width / portrait.height, 2.39, accuracy: 0.01)
    }

    func testLivePhotoRingTrimsToIDR() {
        let samples: [(pts: Double, isIDR: Bool)] = [
            (0.0, true), (0.5, false), (1.0, true), (1.5, false), (2.0, true), (2.5, false)
        ]
        XCTAssertEqual(LivePhotoRingPolicy.trimToKeyFrame(samples, cutoff: 1.8), 2)
        XCTAssertEqual(LivePhotoRingPolicy.trimToKeyFrame(samples, cutoff: 0.2), 0)
        XCTAssertEqual(LivePhotoRingPolicy.trimToKeyFrame(samples, cutoff: -1), 0)
        let none: [(pts: Double, isIDR: Bool)] = [(0.0, false), (0.5, false)]
        XCTAssertNil(LivePhotoRingPolicy.trimToKeyFrame(none, cutoff: 1.0))
    }

    private static func lens(formats: [FormatCapability]) -> LensCapability {
        LensCapability(id: "wide", name: "Wide", type: "wide", position: "back",
                       isVirtual: false, formats: formats, supportsCameraControl: false, error: nil)
    }

    private static func row(_ index: Int, _ width: Int32, _ height: Int32, _ fps: Int, _ tier: CaptureTier,
                            supported: Bool = true) -> FormatCapability {
        FormatCapability(formatIndex: index, nativeSubtype: "x420", width: width, height: height, fps: fps,
                         colorSpace: tier.rawValue, outputPixelFormats: supported ? [tier.pixelFormat] : [],
                         outputPixelFormatNames: [], standardStabilization: true,
                         error: supported ? nil : "colorSpace unsupported")
    }
}
