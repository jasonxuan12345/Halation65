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

    func testBuiltInRecipesAreRealCubesAcceptedByM1() throws {
        let bridge = LutEngineBridge()
        let base = LiveBuiltinLUTs.cube(id: "soft-neutral")
        let look = LiveBuiltinLUTs.cube(id: "amber-fade")
        XCTAssertEqual(try CubeLUTImporter.validate(String(decoding: base, as: UTF8.self)).size, 17)
        XCTAssertEqual(bridge.loadCubes(base: base, baseName: "Rec709_SoftNeutral", look: look, lookName: "Rec709_AmberFade"), 0)
        let slot = bridge.reserveWriteSlot()
        XCTAssertGreaterThanOrEqual(slot, 0)
        XCTAssertEqual(bridge.bake(slot: slot, recipe: LutEngineBridge.defaultRecipe(mode: 2)), 0)
        bridge.cancelWrite()
        XCTAssertNotEqual(LiveBuiltinLUTs.transform(SIMD3(0.3, 0.5, 0.7), id: "amber-fade"), SIMD3(0.3, 0.5, 0.7))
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
}
