import XCTest
import CoreMedia
import AVFoundation
@testable import Halation65UI

final class LiveIntegrationTests: XCTestCase {
    func testFocalLengthConversionAndInvalidFieldOfView() {
        XCTAssertEqual(LiveFocalLengthPolicy.equivalentFocalLengthMM(fieldOfView: 90), 18)
        for mm in [13, 24, 26, 48, 77, 120] {
            let fov = Float(2 * atan(18.0 / Double(mm)) * 180 / .pi)
            XCTAssertEqual(LiveFocalLengthPolicy.equivalentFocalLengthMM(fieldOfView: fov), mm)
        }
        for fov in [Float.zero, -1, 180, 181, .nan, .infinity, .leastNonzeroMagnitude] {
            XCTAssertNil(LiveFocalLengthPolicy.equivalentFocalLengthMM(fieldOfView: fov))
        }
    }

    func testPhysicalTelephotoRouteAndMainCameraCropZoom() throws {
        let lenses = [Self.physicalLens("ultra", type: .builtInUltraWideCamera, mm: 13),
                      Self.physicalLens("wide", type: .builtInWideAngleCamera, mm: 24),
                      Self.physicalLens("tele", type: .builtInTelephotoCamera, mm: 120)]
        let options = LiveFocalLengthPolicy.options(lenses: lenses, fps: 24, tier: .a, resolution: .uhd4k)
        XCTAssertEqual(options.map(\.focalLengthMM), [13, 24, 28, 35, 48, 120])
        let tele = try XCTUnwrap(options.first { $0.kind == .telephoto })
        XCTAssertEqual(tele.zoomFactor, 1)
        let route = try XCTUnwrap(LiveFocalLengthPolicy.route(kind: tele.kind, lenses: lenses,
                                                            fps: 24, tier: .a, resolution: .uhd4k))
        XCTAssertEqual(route.deviceID, "tele")
        XCTAssertEqual(route.tier, .a)
        for mm in [28, 35, 48] {
            let crop = try XCTUnwrap(options.first { $0.focalLengthMM == mm })
            XCTAssertEqual(crop.kind, .wide)
            XCTAssertEqual(crop.zoomFactor, Double(mm) / 24, accuracy: 1e-8)
            XCTAssertEqual(LiveFocalLengthPolicy.route(kind: crop.kind, lenses: lenses,
                fps: 24, tier: .a, resolution: .uhd4k)?.deviceID, "wide")
        }
        XCTAssertEqual(FocalLengthOption.defaultOption(in: options)?.focalLengthMM, 24)
        XCTAssertNil(LiveFocalLengthPolicy.route(kind: .telephoto, lenses: Array(lenses.prefix(2)),
                                                fps: 24, tier: .a, resolution: .uhd4k))
    }

    func testFocalOptionsFilterFormatTierFrontVirtualAndZoomLimits() {
        let wide = Self.physicalLens("wide", type: .builtInWideAngleCamera, mm: 26, maxZoom: 1.5)
        let tele = Self.physicalLens("tele", type: .builtInTelephotoCamera, mm: 77, tier: .b)
        let front = Self.physicalLens("front", type: .builtInWideAngleCamera, mm: 24, position: "front")
        let virtual = Self.physicalLens("virtual", type: .builtInTelephotoCamera, mm: 120, virtual: true)
        let lenses = [wide, tele, front, virtual]
        XCTAssertEqual(LiveFocalLengthPolicy.options(lenses: lenses, fps: 24, tier: .a,
                                                    resolution: .uhd4k).map(\.focalLengthMM), [26, 35])
        XCTAssertEqual(LiveFocalLengthPolicy.options(lenses: lenses, fps: 24, tier: .b,
                                                    resolution: .uhd4k).map(\.focalLengthMM), [77])
        XCTAssertTrue(LiveFocalLengthPolicy.options(lenses: lenses, fps: 60, tier: .a, resolution: .uhd4k).isEmpty)
        XCTAssertTrue(LiveFocalLengthPolicy.options(lenses: lenses, fps: 24, tier: .a, resolution: .fhd1080p).isEmpty)
    }

    func testCropNearPhysicalTelephotoIsDeduplicated() {
        let lenses = [Self.physicalLens("wide", type: .builtInWideAngleCamera, mm: 24),
                      Self.physicalLens("tele", type: .builtInTelephotoCamera, mm: 51)]
        let options = LiveFocalLengthPolicy.options(lenses: lenses, fps: 24, tier: .a, resolution: .uhd4k)
        XCTAssertEqual(options.map(\.focalLengthMM), [24, 28, 35, 51])
        XCTAssertEqual(options.last?.kind, .telephoto)
    }

    func testOptionsUseSelectedFormatFieldOfViewAndZoomLimit() throws {
        let wide4K = Self.physicalLens("wide", type: .builtInWideAngleCamera, mm: 24)
        var wide = wide4K
        var fullHD = Self.row(1, 1920, 1080, 24, .a)
        fullHD.videoFieldOfView = Float(2 * atan(18.0 / 26) * 180 / .pi)
        fullHD.maxZoomFactor = 1.5
        wide = LensCapability(id: wide.id, name: wide.name, type: wide.type, position: wide.position,
                              isVirtual: false, formats: wide.formats + [fullHD],
                              supportsCameraControl: false, error: nil)
        let options = LiveFocalLengthPolicy.options(lenses: [wide], fps: 24, tier: .a, resolution: .fhd1080p)
        XCTAssertEqual(options.map(\.focalLengthMM), [26, 35])
        XCTAssertEqual(try XCTUnwrap(options.last).zoomFactor, 35.0 / 26, accuracy: 1e-8)
        fullHD.videoFieldOfView = .nan
        let invalid = LensCapability(id: "invalid", name: "invalid", type: wide.type, position: "back",
                                     isVirtual: false, formats: [fullHD], supportsCameraControl: false, error: nil)
        XCTAssertTrue(LiveFocalLengthPolicy.options(lenses: [invalid], fps: 24, tier: .a, resolution: .fhd1080p).isEmpty)
    }

    private static func physicalLens(_ id: String, type: AVCaptureDevice.DeviceType, mm: Int,
                                     maxZoom: Double = 4, tier: CaptureTier = .a,
                                     position: String = "back", virtual: Bool = false) -> LensCapability {
        var format = row(0, 3840, 2160, 24, tier)
        format.videoFieldOfView = Float(2 * atan(18.0 / Double(mm)) * 180 / .pi)
        format.maxZoomFactor = maxZoom
        return LensCapability(id: id, name: id, type: type.rawValue, position: position, isVirtual: virtual,
                              formats: [format], supportsCameraControl: false, error: nil)
    }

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
        XCTAssertFalse(LiveCapturePolicy.usesNativeAutoExposure(settings))
        XCTAssertTrue(LiveCapturePolicy.shouldLockExposureDuringRecording(settings))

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

    func testVintageWarmSunHeadroomAndComparison() throws {
        let recipe = try XCTUnwrap(CameraRecipe.builtIns.first { $0.name == "复古暖阳" })
        let base = try XCTUnwrap(LUTEntry.builtIns.first { $0.id == recipe.grade.baseID })
        let look = try XCTUnwrap(LUTEntry.builtIns.first { $0.id == recipe.grade.lookID })
        let directory = FileManager.default.temporaryDirectory
        let bias = LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: look, grade: recipe.grade,
                                                     comparing: false, directory: directory)
        XCTAssertGreaterThanOrEqual(bias, -0.45)
        XCTAssertLessThan(bias, -0.02)
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: look, grade: recipe.grade,
                                                        comparing: true, directory: directory), 0)
        var disabled = recipe.grade
        disabled.baseStrength = 0; disabled.lookStrength = 0; disabled.halation = 0
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: look, grade: disabled,
                                                        comparing: false, directory: directory), 0)
    }

    func testImportedLUTHeadroomUsesStrengthsAndDomain() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Domain [0,2] with output 3*index/16 maps an input to 1.5*input.
        var cube = "LUT_3D_SIZE 17\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2\n"
        for b in 0..<17 { for g in 0..<17 { for r in 0..<17 {
            cube += "\(Double(r) * 3 / 16) \(Double(g) * 3 / 16) \(Double(b) * 3 / 16)\n"
        } } }
        try Data(cube.utf8).write(to: directory.appendingPathComponent("lift.cube"))
        let entry = LUTEntry(id: "lift", name: "Lift", slot: .look, fileName: "lift.cube")
        var grade = GradeSettings()
        grade.halation = 0; grade.lookStrength = 0.5
        let bias = LiveCapturePolicy.lutHeadroomBiasEV(base: nil, look: entry, grade: grade,
                                                     comparing: false, directory: directory)
        XCTAssertEqual(bias, -log2(1.25), accuracy: 1e-8)
        grade.baseStrength = 0.5
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: entry, look: entry, grade: grade,
                                                        comparing: false, directory: directory), -0.45)
        grade.lookStrength = 0; grade.baseStrength = 0; grade.halation = 0.48
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: entry, look: entry, grade: grade,
                                                        comparing: false, directory: directory), -0.12, accuracy: 1e-8)
    }

    func testTechnicalLogBaseDoesNotConsumeDisplayHeadroom() throws {
        let text = S9AEFixtures.technicalLogBaseCube
        let cube = try CubeLUTImporter.parseCube(text)
        XCTAssertTrue(cube.isTechnicalLogBase)
        XCTAssertEqual(try CubeLUTImporter.parse(text).isTechnicalLogBase, cube.isTechnicalLogBase)
        XCTAssertGreaterThan(cube.sample(SIMD3(repeating: 0.50)).x, 0.60)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(text.utf8).write(to: directory.appendingPathComponent("technical.cube"))
        // Classify the cube contents rather than relying on entry metadata.
        let base = LUTEntry(id: "technical", name: "Technical Base", slot: .base, fileName: "technical.cube")
        let look = try XCTUnwrap(LUTEntry.builtIns.first { $0.id == "amber-fade" })
        var grade = GradeSettings()
        grade.halation = 0
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: nil, grade: grade,
                                                        comparing: false, directory: directory), 0)
        for halation in [0.0, 0.48] {
            grade.halation = halation
            let lookOnly = LiveCapturePolicy.lutHeadroomBiasEV(base: nil, look: look, grade: grade,
                                                             comparing: false, directory: directory)
            XCTAssertLessThan(lookOnly, 0)
            XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: look, grade: grade,
                                                            comparing: false, directory: directory), lookOnly, accuracy: 1e-10)
            XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: look, grade: grade,
                                                            comparing: true, directory: directory), 0)
        }
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: nil, grade: grade,
                                                        comparing: false, directory: directory), -0.12, accuracy: 1e-10)
    }

    func testControllerAppliesAndClampsLUTBiasWithoutChangingUserBias() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let telemetry = M4TelemetryRecorder(directory: directory)
        let ae = ExposureAEController()
        ae.telemetry = telemetry
        ae.smoothMode = true
        ae.setActive(true)
        let context = ae.configure(mode: .hlg, fps: 30,
            limits: AEHardwareLimits(minISO: 25, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1 / 30),
            initial: AEExposure(seconds: 1 / 50, iso: 100))
        var counts = [UInt32](repeating: 0, count: 256)
        counts[96] = 80; counts[150] = 15; counts[180] = 5
        ae.setUserExposureBiasEV(0.1)
        var baseline: Double?
        let percentile = try XCTUnwrap(AEMeter(mode: .hlg).percentiles(counts))
        for (index, pair) in [(0.0, 0.0), (-0.3, -0.3), (-2.0, -0.6), (2.0, 0.25), (Double.nan, 0.0)].enumerated() {
            ae.setLutHeadroomBiasEV(pair.0)
            ae.submit(counts: counts, pts: CMTime(value: Int64(index + 1), timescale: 30), context: context)
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in ae.controlQueue.async { c.resume() } }
            let exported = try await telemetry.export(to: directory.appendingPathComponent("exports"))
            let lines = try String(contentsOf: exported, encoding: .utf8).split(whereSeparator: \.isNewline)
            let fields = try XCTUnwrap(lines.last).split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            func value(_ key: String) -> Double {
                Double(fields[M4TelemetryRow.columns.firstIndex(of: key)!])!
            }
            XCTAssertEqual(value("lutBiasEV"), pair.1)
            XCTAssertEqual(value("userExposureBiasEV"), 0.1)
            let error = value("deltaEV")
            XCTAssertEqual(error, AEMeter.s9Error(percentile, mode: .hlg, biasEV: 0.1 + pair.1), accuracy: 1e-10)
            if index == 0 { baseline = error }
            if pair.1 < 0 { XCTAssertLessThan(error, try XCTUnwrap(baseline)) }
        }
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
