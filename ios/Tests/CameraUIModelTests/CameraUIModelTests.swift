import XCTest
@testable import Halation65UI

@MainActor
private final class TestCameraTransport: CameraUITransport {
    var isDemo = true
    var onEvent: ((CameraUIEvent) -> Void)?
    var starts = 0
    var stops = 0
    var focused = 0
    var configures = 0
    var photos = 0
    var captureModes: [CaptureMode] = []
    var selectedLenses: [FocalLengthOption] = []
    var exposures: [ExposureSettings] = []
    var grades: [GradeSettings] = []
    var whiteBalanceLocks = 0
    var cameraPositions: [CameraPosition] = []
    func submit(_ command: CameraUICommand) {
        switch command {
        case .startRecording: starts += 1
        case .stopRecording: stops += 1
        case .focus(_): focused += 1
        case .configure(_): configures += 1
        case .capturePhoto: photos += 1
        case .setCaptureMode(let mode): captureModes.append(mode)
        case .selectLens(let lens): selectedLenses.append(lens)
        case .setCameraPosition(let position): cameraPositions.append(position)
        case .setExposure(let exposure): exposures.append(exposure)
        case .applyGrade(let grade): grades.append(grade)
        case .lockWhiteBalance(let grade): grades.append(grade); whiteBalanceLocks += 1
        default: break
        }
    }
}

final class CameraUIModelTests: XCTestCase {
    @MainActor func testManualWhiteBalanceUsesSessionSnapshotAndPreservesOtherEdits() throws {
        let transport = TestCameraTransport()
        transport.isDemo = false
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        model.receive(.availability(true, "ready"))
        transport.grades.removeAll()
        model.telemetry.actualTemperature = 2700 // deliberately stale hardware poll
        model.setGrade(\GradeSettings.autoWhiteBalance, false)
        XCTAssertEqual(transport.whiteBalanceLocks, 1)
        XCTAssertEqual(transport.grades.last?.temperature, 5500, "Transport must request a live lock, not copy a stale poll")
        model.setGrade(\GradeSettings.grain, 0.3)
        model.receive(.whiteBalanceLocked(temperature: 4317, tint: 12.4))
        XCTAssertEqual(model.grade.temperature, 4317)
        XCTAssertEqual(model.grade.tint, 12.4)
        XCTAssertEqual(model.grade.grain, 0.3)
        XCTAssertEqual(transport.grades.count, 2, "Hardware acknowledgement must not re-submit gains")
        model.setGrade(\GradeSettings.autoWhiteBalance, true)
        model.receive(.whiteBalanceLocked(temperature: 3000, tint: -20))
        XCTAssertEqual(model.grade.temperature, 4317, "A late lock cannot replace resumed AWB state")
    }

    @MainActor func testInitialRecipeIsNeutralStandard() throws {
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: try directory())
        XCTAssertEqual(model.grade, GradeSettings())
        XCTAssertEqual(model.grade.baseID, LUTEntry.noneID)
        XCTAssertEqual(model.grade.lookID, LUTEntry.noneID)
        for value in [model.grade.baseStrength, model.grade.lookStrength, model.grade.deSharpen,
                      model.grade.microContrast, model.grade.vignette, model.grade.halation, model.grade.grain] {
            XCTAssertEqual(value, 0)
        }
        XCTAssertTrue(model.grade.autoWhiteBalance)
        XCTAssertEqual(model.recipeName, "标准原色")
        XCTAssertEqual(model.selectedRecipeID, CameraRecipe.builtIns.first?.id)
        XCTAssertFalse(model.isRecipeModified)
        model.flushSave()
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: model.storageDirectory)
        XCTAssertEqual(restored.grade, model.grade)
        XCTAssertEqual(restored.selectedRecipeID, model.selectedRecipeID)
    }

    func testStandardIsFirstAndVintageWarmSunKeepsItsFullRecipe() throws {
        let standard = try XCTUnwrap(CameraRecipe.builtIns.first)
        XCTAssertEqual(standard.id, UUID(uuidString: "65000000-0000-0000-0000-000000000000"))
        XCTAssertEqual(standard.name, "标准原色")
        XCTAssertEqual(standard.grade, GradeSettings())
        XCTAssertTrue(standard.isBuiltIn)
        XCTAssertEqual(CameraRecipe.builtIns.map(\.name), ["标准原色", "松下色彩", "复古暖阳", "电影日常", "日常负片", "日系青绿", "霓虹夜景", "人文黑白"])
        let lumix = CameraRecipe.builtIns[1]
        XCTAssertEqual(lumix.id, UUID(uuidString: "65000000-0000-0000-0000-000000000007"))
        XCTAssertEqual(lumix.name, "松下色彩")
        XCTAssertEqual(lumix.grade.baseID, "lumix-standard")
        XCTAssertEqual(lumix.grade.lookID, LUTEntry.noneID)
        XCTAssertEqual(lumix.grade.baseStrength, 1)
        XCTAssertEqual(lumix.grade.lookStrength, 0)
        XCTAssertEqual(lumix.grade.deSharpen, 0.18)
        XCTAssertEqual(lumix.grade.microContrast, 0.10)
        XCTAssertEqual(lumix.grade.vignette, 0)
        XCTAssertEqual(lumix.grade.halation, 0)
        XCTAssertEqual(lumix.grade.grain, 0)
        XCTAssertTrue(lumix.isBuiltIn)
        let warm = CameraRecipe.builtIns[2]
        XCTAssertEqual(warm.id, UUID(uuidString: "65000000-0000-0000-0000-000000000001"))
        XCTAssertTrue(warm.isBuiltIn)
        XCTAssertEqual(warm.grade, GradeSettings(baseID: "soft-neutral", lookID: "amber-fade",
                       baseStrength: 1, lookStrength: 0.72, deSharpen: 0.42, microContrast: 0.15,
                       vignette: 0.30, halation: 0.48, grain: 0.32))
    }

    @MainActor func testLensSelectionRejectsUnknownOrTamperedOptionsAndRecordingChanges() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        let valid = try XCTUnwrap(model.capabilities.lenses.last)
        model.selectLens(valid)
        XCTAssertEqual(model.lens, valid)
        XCTAssertEqual(transport.selectedLenses, [valid])
        model.selectLens(valid)
        var forged = valid
        forged.zoomFactor = 100
        model.selectLens(forged)
        forged = valid; forged.id = "unknown"
        model.selectLens(forged)
        model.toggleRecording()
        model.selectLens(.demoWide)
        XCTAssertEqual(model.lens, valid)
        XCTAssertEqual(transport.selectedLenses, [valid])
    }

    @MainActor func testCapabilityUpdatesPreserveSupportedLensAndFallBackToNativeWide() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        let crop = try XCTUnwrap(model.capabilities.lenses.last)
        model.selectLens(crop)
        var capabilities = CameraUICapabilities()
        model.receive(.capabilities(capabilities))
        XCTAssertEqual(model.lens, crop)
        let native = FocalLengthOption(id: "device-wide", focalLengthMM: 26, kind: .wide, zoomFactor: 1)
        let ultra = FocalLengthOption(id: "device-ultra", focalLengthMM: 13, kind: .ultraWide, zoomFactor: 1)
        capabilities.lenses = [ultra, native]
        model.receive(.capabilities(capabilities))
        XCTAssertEqual(model.lens, native)
        XCTAssertEqual(transport.selectedLenses, [crop], "Capability publication must not enqueue reconfiguration")
        capabilities.lenses = [ultra]
        model.receive(.capabilities(capabilities))
        XCTAssertEqual(model.lens, ultra)
        capabilities.lenses = []
        model.receive(.capabilities(capabilities))
        model.selectLens(native)
        XCTAssertEqual(model.lens, ultra)
        XCTAssertTrue(model.capabilities.lenses.isEmpty)
    }

    @MainActor func testPreferencesAppliedUsesAcceptedPhysicalLens() throws {
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: try directory())
        let tele = FocalLengthOption(id: "tele", focalLengthMM: 120, kind: .telephoto, zoomFactor: 1)
        var capabilities = CameraUICapabilities()
        capabilities.lenses = [.demoWide, tele]
        model.receive(.capabilities(capabilities))
        model.receive(.preferencesApplied(CameraPreferences(), lens: tele))
        XCTAssertEqual(model.lens, tele)
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("H65-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    @MainActor func testStartStopWaitForWriterEventsAndRejectDoubleTaps() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        model.toggleRecording()
        model.toggleRecording()
        XCTAssertEqual(transport.starts, 1)
        XCTAssertEqual(model.phase, .starting)
        transport.onEvent?(.recordingStarted(Date()))
        XCTAssertEqual(model.phase, .recording)
        let original = model.grade
        model.setGrade(\.lookStrength, 0.1)
        model.setPreference(\.frameRate, 60)
        model.applyRecipe(model.recipes[1])
        model.show(.settings)
        XCTAssertEqual(model.grade, original)
        XCTAssertEqual(model.preferences.frameRate, 24)
        XCTAssertNil(model.panel)
        model.toggleRecording()
        model.toggleRecording()
        XCTAssertEqual(transport.stops, 1)
        XCTAssertEqual(model.phase, .stopping)
        XCTAssertFalse(model.canAdjust)
        transport.onEvent?(.recordingStopped(message: "finished"))
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.canAdjust)
    }

    @MainActor func testBackgroundWhileStartingRejectsLateStart() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        model.toggleRecording()
        model.sceneActive(false)
        transport.onEvent?(.recordingStarted(Date()))
        XCTAssertEqual(model.phase, .stopping)
        XCTAssertEqual(transport.stops, 1)
        XCTAssertNil(model.recordingStartedAt)
        transport.onEvent?(.recordingStopped(message: "interrupted"))
        XCTAssertEqual(model.phase, .idle)
    }

    @MainActor func testStartingCanBeCancelledAfterDebounceAndRejectsLateStart() throws {
        let transport = TestCameraTransport()
        let origin = Date(timeIntervalSince1970: 1_000)
        var now = origin
        let model = CameraUIModel(transport: transport, storageDirectory: try directory(), now: { now })
        model.toggleRecording()
        now = origin.addingTimeInterval(0.349)
        model.toggleRecording()
        XCTAssertEqual(model.phase, .starting)
        XCTAssertEqual(transport.starts, 1)
        XCTAssertEqual(transport.stops, 0)

        now = origin.addingTimeInterval(0.351)
        model.toggleRecording()
        model.toggleRecording()
        XCTAssertEqual(model.phase, .stopping)
        XCTAssertEqual(transport.stops, 1)
        transport.onEvent?(.recordingStarted(now))
        XCTAssertEqual(model.phase, .stopping)
        XCTAssertNil(model.recordingStartedAt)
        transport.onEvent?(.recordingStopped(message: "cancelled"))
        XCTAssertEqual(model.phase, .idle)

        model.toggleRecording()
        model.toggleRecording()
        XCTAssertEqual(model.phase, .starting)
        XCTAssertEqual(transport.starts, 2)
        XCTAssertEqual(transport.stops, 1, "A new attempt must get its own debounce window")
    }

    @MainActor func testHardwareExposureBiasUpdatesPersistWithoutFeedback() throws {
        let transport = TestCameraTransport()
        let storage = try directory()
        let model = CameraUIModel(transport: transport, storageDirectory: storage)
        let initialCommands = transport.exposures.count
        let initialExposure = model.exposure
        transport.onEvent?(.exposureBiasChanged(-1.25))
        XCTAssertEqual(model.exposure.bias, -1.25)
        XCTAssertEqual(model.exposure.shutter, initialExposure.shutter)
        XCTAssertEqual(model.exposure.iso, initialExposure.iso)
        XCTAssertEqual(transport.exposures.count, initialCommands)
        transport.onEvent?(.exposureBiasChanged(.nan))
        XCTAssertEqual(model.exposure.bias, -1.25)
        model.flushSave()
        let restoredTransport = TestCameraTransport()
        let restored = CameraUIModel(transport: restoredTransport, storageDirectory: storage)
        XCTAssertEqual(restored.exposure.bias, -1.25)
        XCTAssertEqual(restoredTransport.exposures.last?.bias, -1.25)

        // A hardware event already queued at shutter press must still update
        // the model, even though adjustment controls are now locked.
        model.toggleRecording()
        transport.onEvent?(.exposureBiasChanged(0.75))
        XCTAssertEqual(model.phase, .starting)
        XCTAssertEqual(model.exposure.bias, 0.75)
        XCTAssertEqual(transport.exposures.count, initialCommands)
    }

    @MainActor func testCriticalThermalStopsAndBlocksRestart() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        model.toggleRecording()
        transport.onEvent?(.recordingStarted(Date()))
        transport.onEvent?(.thermal(.critical))
        XCTAssertEqual(model.phase, .stopping)
        XCTAssertEqual(transport.stops, 1)
        transport.onEvent?(.recordingStopped(message: "hot"))
        model.toggleRecording()
        XCTAssertEqual(transport.starts, 1)
        XCTAssertEqual(model.phase, .idle)
    }

    @MainActor func testFirstDimmedPressOnlyWakesAndDoesNotFocusOrStop() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        model.toggleRecording()
        transport.onEvent?(.recordingStarted(Date()))
        transport.onEvent?(.dimmed(true))
        model.focus(at: .init(x: 0.5, y: 0.5))
        model.toggleRecording()
        XCTAssertFalse(model.isDimmed)
        XCTAssertEqual(model.phase, .recording)
        XCTAssertEqual(transport.focused, 0)
        XCTAssertEqual(transport.stops, 0)
    }

    @MainActor func testRecipesPersistAndBuiltInsCannotBeDeleted() throws {
        let storage = try directory()
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        model.setGrade(\.grain, 0.73)
        model.saveRecipe(named: "自己的配方")
        model.deleteRecipe(model.recipes[0])
        XCTAssertEqual(model.recipes.count, CameraRecipe.builtIns.count + 1)
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(restored.recipeName, "自己的配方")
        XCTAssertEqual(restored.grade.grain, 0.73)
        XCTAssertEqual(restored.recipes.count, CameraRecipe.builtIns.count + 1)
        let data = try restored.exportRecipe(restored.recipes.last!)
        let transfer = try JSONDecoder().decode(RecipeTransfer.self, from: data)
        XCTAssertEqual(transfer.grade.grain, 0.73)
        XCTAssertEqual(transfer.baseName, "无")
    }

    @MainActor func testLockAndFrameRateCannotProduceImpossibleShutter() throws {
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: try directory())
        model.setExposure(\.locked, true)
        model.setExposure(\.iso, 800)
        XCTAssertEqual(model.exposure.iso, 100)
        model.setExposure(\.locked, false)
        model.setPreference(\.frameRate, 60)
        model.setExposure(\.shutter, 24)
        XCTAssertGreaterThanOrEqual(model.exposure.shutter, 60)
    }

    func testCubeParserRejectsTruncationNonFiniteAndOneDimensionalData() throws {
        XCTAssertThrowsError(try CubeLUTImporter.validate("LUT_3D_SIZE 17\n0 0 0\n"))
        XCTAssertThrowsError(try CubeLUTImporter.validate("LUT_1D_SIZE 17\n"))
        XCTAssertThrowsError(try CubeLUTImporter.validate("LUT_3D_SIZE 17\nnan 0 0\n"))
        XCTAssertThrowsError(try CubeLUTImporter.validate("LUT_3D_SIZE 1\n0 0 0\n"))
        let valid = "TITLE \"Test\"\nLUT_3D_SIZE 17\n" + String(repeating: "0.5 0.5 0.5\n", count: 17 * 17 * 17)
        let parsed = try CubeLUTImporter.validate(valid)
        XCTAssertEqual(parsed.size, 17)
        XCTAssertEqual(parsed.title, "Test")
        XCTAssertThrowsError(try CubeLUTImporter.validate(valid + "0 0 0\n"))
        XCTAssertThrowsError(try CubeLUTImporter.validate("DOMAIN_MIN 1 1 1\nDOMAIN_MAX 0 0 0\n" + valid))
    }

    func testInvalidLUTNeverCreatesLibraryEntryOrFile() throws {
        let storage = try directory()
        let source = storage.appendingPathComponent("broken.cube")
        try "LUT_3D_SIZE 17\n0 0 0\n".write(to: source, atomically: true, encoding: .utf8)
        let destination = storage.appendingPathComponent("LUTs")
        XCTAssertThrowsError(try CubeLUTImporter.importFile(source, slot: .base, directory: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    @MainActor func testImportCopiesLUTAndMissingFileFallsBackOnRelaunch() async throws {
        let storage = try directory()
        let source = storage.appendingPathComponent("identity.cube")
        let cube = "TITLE \"Identity\"\nLUT_3D_SIZE 17\n" + String(repeating: "0 0 0\n", count: 4913)
        try cube.write(to: source, atomically: true, encoding: .utf8)
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        await model.importLUT(source, slot: .base)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.importedLUTs.count, 1)
        let entry = try XCTUnwrap(model.importedLUTs.first)
        XCTAssertEqual(model.grade.baseID, entry.id)
        model.setGrade(\.baseStrength, 0.8)
        await model.importLUT(source, slot: .look)
        model.setGrade(\.lookStrength, 0.6)
        let look = try XCTUnwrap(model.importedLUTs.first { $0.slot == .look })
        model.saveRecipe(named: "External LUT Recipe")
        let recipeID = try XCTUnwrap(model.selectedRecipeID)
        let file = model.lutDirectory.appendingPathComponent(try XCTUnwrap(entry.fileName))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.removeItem(at: model.lutDirectory.appendingPathComponent(try XCTUnwrap(look.fileName)))
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(restored.grade.baseID, LUTEntry.noneID)
        XCTAssertEqual(restored.grade.baseStrength, 0)
        XCTAssertEqual(restored.grade.lookID, LUTEntry.noneID)
        XCTAssertEqual(restored.grade.lookStrength, 0)
        XCTAssertTrue(restored.importedLUTs.isEmpty)
        XCTAssertEqual(restored.recipes.first { $0.id == recipeID }?.grade.baseID, LUTEntry.noneID)
        XCTAssertEqual(restored.recipes.first { $0.id == recipeID }?.grade.baseStrength, 0)
        XCTAssertEqual(restored.recipes.first { $0.id == recipeID }?.grade.lookID, LUTEntry.noneID)
        XCTAssertEqual(restored.recipes.first { $0.id == recipeID }?.grade.lookStrength, 0)
        restored.resetAdjustment()
        XCTAssertEqual(restored.grade.baseID, LUTEntry.noneID)
        XCTAssertEqual(restored.grade.baseStrength, 0)
    }

    @MainActor func testImportedLUTNamesPreferFileStemOverInternalTitle() async throws {
        let storage = try directory()
        let cube = "TITLE \"Generated by Resolve\"\nLUT_3D_SIZE 17\n" + String(repeating: "0 0 0\n", count: 4913)
        let kodak = storage.appendingPathComponent("Kodak_2383.cube")
        let fuji = storage.appendingPathComponent("Fuji_3513.cube")
        try cube.write(to: kodak, atomically: true, encoding: .utf8)
        try cube.write(to: fuji, atomically: true, encoding: .utf8)
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        await model.importLUT(kodak, slot: .base)
        await model.importLUT(fuji, slot: .base)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.importedLUTs.map(\.name), ["Kodak_2383", "Fuji_3513"])
    }

    @MainActor func testDuplicateLUTNameIsNumberedAndUTF8BOMImports() async throws {
        let storage = try directory()
        let cube = "TITLE \"Generated by Resolve\"\nLUT_3D_SIZE 17\n" + String(repeating: "0 0 0\n", count: 4913)
        let kodak = storage.appendingPathComponent("Kodak_2383.cube")
        try cube.write(to: kodak, atomically: true, encoding: .utf8)
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        await model.importLUT(kodak, slot: .base)
        await model.importLUT(kodak, slot: .base)
        XCTAssertEqual(model.importedLUTs.map(\.name), ["Kodak_2383", "Kodak_2383 2"])
        let bomSource = storage.appendingPathComponent("BomLUT.cube")
        try ("\u{FEFF}" + cube).write(to: bomSource, atomically: true, encoding: .utf8)
        await model.importLUT(bomSource, slot: .look)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.importedLUTs.last?.name, "BomLUT")
        XCTAssertEqual(model.importedLUTs.count, 3)
    }

    @MainActor func testDeleteReferencedLUTFallsBackToNone() async throws {
        let storage = try directory()
        let cube = "TITLE \"Generated by Resolve\"\nLUT_3D_SIZE 17\n" + String(repeating: "0 0 0\n", count: 4913)
        let baseSource = storage.appendingPathComponent("CustomBase.cube")
        let lookSource = storage.appendingPathComponent("CustomLook.cube")
        try cube.write(to: baseSource, atomically: true, encoding: .utf8)
        try cube.write(to: lookSource, atomically: true, encoding: .utf8)
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        await model.importLUT(baseSource, slot: .base)
        await model.importLUT(lookSource, slot: .look)
        let baseEntry = try XCTUnwrap(model.importedLUTs.first { $0.slot == .base })
        let lookEntry = try XCTUnwrap(model.importedLUTs.first { $0.slot == .look })
        XCTAssertEqual(model.grade.baseID, baseEntry.id)
        XCTAssertEqual(model.grade.lookID, lookEntry.id)
        model.setGrade(\.baseStrength, 0.8)
        model.setGrade(\.lookStrength, 0.6)
        model.saveRecipe(named: "Uses Imported LUTs")
        let recipeID = try XCTUnwrap(model.selectedRecipeID)
        let baseFile = model.lutDirectory.appendingPathComponent(try XCTUnwrap(baseEntry.fileName))
        let lookFile = model.lutDirectory.appendingPathComponent(try XCTUnwrap(lookEntry.fileName))
        model.deleteLUT(baseEntry)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.importedLUTs.contains { $0.id == baseEntry.id })
        XCTAssertFalse(FileManager.default.fileExists(atPath: baseFile.path))
        XCTAssertEqual(model.grade.baseID, LUTEntry.noneID)
        XCTAssertEqual(model.grade.baseStrength, 0)
        XCTAssertEqual(model.recipes.first { $0.id == recipeID }?.grade.baseID, LUTEntry.noneID)
        XCTAssertEqual(model.recipes.first { $0.id == recipeID }?.grade.baseStrength, 0)
        model.deleteLUT(lookEntry)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.importedLUTs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: lookFile.path))
        XCTAssertEqual(model.grade.lookID, LUTEntry.noneID)
        XCTAssertEqual(model.grade.lookStrength, 0)
        XCTAssertEqual(model.recipes.first { $0.id == recipeID }?.grade.lookID, LUTEntry.noneID)
        XCTAssertEqual(model.recipes.first { $0.id == recipeID }?.grade.lookStrength, 0)
    }

    @MainActor func testCompareIsClearedOnNavigationAndSceneInterruption() throws {
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: try directory())
        model.show(.adjustments)
        model.setComparing(true)
        XCTAssertTrue(model.isComparing)
        model.show(.settings)
        XCTAssertFalse(model.isComparing)
        model.show(.adjustments)
        model.setComparing(true)
        model.sceneActive(false)
        XCTAssertFalse(model.isComparing)
    }

    func testSuggestedSlotClassifiesLogAsBaseAndLooksAsLook() {
        XCTAssertEqual(CubeLUTImporter.suggestedSlot(fileName: "AppleLog_to_Rec709.cube", title: nil), .base)
        XCTAssertEqual(CubeLUTImporter.suggestedSlot(fileName: "SLog3_Base.cube", title: nil), .base)
        XCTAssertEqual(CubeLUTImporter.suggestedSlot(fileName: "Kodak_Warm.cube", title: nil), .look)
        XCTAssertEqual(CubeLUTImporter.suggestedSlot(fileName: "Rec709_to_Log.cube", title: nil), .look)
    }

    @MainActor func testImportLUTsClassifiesDedupesAndLeavesGradeUnchanged() async throws {
        let storage = try directory()
        let cube = "TITLE \"Identity\"\nLUT_3D_SIZE 17\n" + String(repeating: "0 0 0\n", count: 4913)
        let apple = storage.appendingPathComponent("AppleLog_to_Rec709.cube")
        let slog = storage.appendingPathComponent("SLog3_Base.cube")
        let kodak = storage.appendingPathComponent("Kodak_Warm.cube")
        try cube.write(to: apple, atomically: true, encoding: .utf8)
        try cube.write(to: slog, atomically: true, encoding: .utf8)
        try cube.write(to: kodak, atomically: true, encoding: .utf8)
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        let original = model.grade
        let imported = await model.importLUTs([apple, slog, kodak, kodak])
        XCTAssertEqual(imported, 4)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.notice, "已导入 4 个 LUT")
        XCTAssertEqual(model.grade, original)
        XCTAssertEqual(model.importedLUTs.map(\.name), ["AppleLog_to_Rec709", "SLog3_Base", "Kodak_Warm", "Kodak_Warm 2"])
        XCTAssertEqual(model.importedLUTs.map(\.slot), [.base, .base, .look, .look])
    }

    @MainActor func testRenameLUTAndSetLUTSlotPersistWithoutBreakingRecipes() async throws {
        let storage = try directory()
        let cube = "TITLE \"Identity\"\nLUT_3D_SIZE 17\n" + String(repeating: "0 0 0\n", count: 4913)
        let kodak = storage.appendingPathComponent("Kodak_Warm.cube")
        let apple = storage.appendingPathComponent("AppleLog_to_Rec709.cube")
        try cube.write(to: kodak, atomically: true, encoding: .utf8)
        try cube.write(to: apple, atomically: true, encoding: .utf8)
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        let imported = await model.importLUTs([kodak, apple])
        XCTAssertEqual(imported, 2)
        let entry = try XCTUnwrap(model.importedLUTs.first { $0.name == "Kodak_Warm" })
        XCTAssertFalse(entry.isTechnicalLogBase)
        XCTAssertEqual(entry.slot, .look)
        model.selectLUT(entry, for: .base)
        model.saveRecipe(named: "Uses Reclassified LUT")
        let recipe = try XCTUnwrap(model.recipes.last)
        model.renameLUT(entry, to: "  Custom Name  ")
        XCTAssertEqual(model.importedLUTs.first { $0.id == entry.id }?.name, "Custom Name")
        model.renameLUT(try XCTUnwrap(model.importedLUTs.first { $0.id == entry.id }), to: "Soft Neutral")
        XCTAssertEqual(model.errorMessage, "已有同名 LUT，请使用其他名称。")
        XCTAssertEqual(model.importedLUTs.first { $0.id == entry.id }?.name, "Custom Name")
        model.renameLUT(try XCTUnwrap(model.importedLUTs.first { $0.id == entry.id }), to: "   ")
        XCTAssertEqual(model.errorMessage, "请输入 LUT 名称。")
        model.setLUTSlot(try XCTUnwrap(model.importedLUTs.first { $0.id == entry.id }), to: .base)
        XCTAssertEqual(model.importedLUTs.first { $0.id == entry.id }?.slot, .base)
        model.setLUTSlot(try XCTUnwrap(model.importedLUTs.first { $0.id == entry.id }), to: .look)
        XCTAssertEqual(model.importedLUTs.first { $0.id == entry.id }?.slot, .look)
        model.errorMessage = nil
        model.newRecipe()
        model.applyRecipe(recipe)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.grade.baseID, entry.id)
        let technical = try XCTUnwrap(model.importedLUTs.first { $0.name == "AppleLog_to_Rec709" })
        XCTAssertTrue(technical.isTechnicalLogBase)
        XCTAssertEqual(technical.slot, .base)
        model.setLUTSlot(technical, to: .look)
        XCTAssertEqual(model.errorMessage, "Log 还原型 LUT 仅支持作为底色（还原）。")
        XCTAssertEqual(model.importedLUTs.first { $0.id == technical.id }?.slot, .base)
        model.selectLUT(technical, for: .look)
        XCTAssertEqual(model.errorMessage, "该 LUT 为 Log 还原型，只能用于底色（还原），不能叠加在风格层。")
        XCTAssertNotEqual(model.grade.lookID, technical.id)
        model.flushSave()
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(restored.importedLUTs.first { $0.id == entry.id }?.name, "Custom Name")
        XCTAssertEqual(restored.importedLUTs.first { $0.id == entry.id }?.slot, .look)
        XCTAssertEqual(restored.importedLUTs.first { $0.id == entry.id }?.isTechnicalLogBase, false)
        XCTAssertEqual(restored.importedLUTs.first { $0.id == technical.id }?.slot, .base)
        XCTAssertEqual(restored.importedLUTs.first { $0.id == technical.id }?.isTechnicalLogBase, true)
        XCTAssertEqual(restored.grade.baseID, entry.id)
        XCTAssertNotEqual(restored.notice, "部分 LUT 文件缺失，当前配置已恢复内置 LUT")
        restored.applyRecipe(try XCTUnwrap(restored.recipes.first { $0.id == recipe.id }))
        XCTAssertEqual(restored.grade.baseID, entry.id)
        XCTAssertNil(restored.errorMessage)
    }

    @MainActor func testUnnamedLogCurveIsSniffedAndLockedToBase() async throws {
        let storage = try directory()
        let source = storage.appendingPathComponent("Unnamed_01.cube")
        try technicalLogCube().write(to: source, atomically: true, encoding: .utf8)
        XCTAssertEqual(CubeLUTImporter.suggestedSlot(fileName: "Unnamed_01", title: nil), .look)
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        let imported = await model.importLUTs([source])
        XCTAssertEqual(imported, 1)
        let entry = try XCTUnwrap(model.importedLUTs.first)
        XCTAssertEqual(entry.name, "Unnamed_01")
        XCTAssertTrue(entry.isTechnicalLogBase)
        XCTAssertEqual(entry.slot, .base)
        model.setLUTSlot(entry, to: .look)
        XCTAssertEqual(model.errorMessage, "Log 还原型 LUT 仅支持作为底色（还原）。")
        XCTAssertEqual(model.importedLUTs.first?.slot, .base)
        model.selectLUT(entry, for: .look)
        XCTAssertEqual(model.errorMessage, "该 LUT 为 Log 还原型，只能用于底色（还原），不能叠加在风格层。")
        XCTAssertNotEqual(model.grade.lookID, entry.id)
    }

    func testLegacyLUTEntryDefaultsTechnicalFlagToFalse() throws {
        let json = """
        {"cubeSize":17,"fileName":"old.cube","id":"legacy","name":"Old Look","slot":"look"}
        """
        let entry = try JSONDecoder().decode(LUTEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.id, "legacy")
        XCTAssertEqual(entry.name, "Old Look")
        XCTAssertEqual(entry.slot, .look)
        XCTAssertEqual(entry.fileName, "old.cube")
        XCTAssertEqual(entry.cubeSize, 17)
        XCTAssertFalse(entry.isTechnicalLogBase)
    }

    @MainActor func testRestoreDemotesTechnicalLogLeftInLookSlot() async throws {
        let storage = try directory()
        let source = storage.appendingPathComponent("Kodak_Warm.cube")
        let cube = "TITLE \"Identity\"\nLUT_3D_SIZE 17\n" + String(repeating: "0 0 0\n", count: 4913)
        try cube.write(to: source, atomically: true, encoding: .utf8)
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        let imported = await model.importLUTs([source])
        XCTAssertEqual(imported, 1)
        let entry = try XCTUnwrap(model.importedLUTs.first)
        model.selectLUT(entry, for: .look)
        model.flushSave()
        let url = storage.appendingPathComponent("ui-state.json")
        var archive = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var grade = archive["grade"] as! [String: Any]
        grade["lookID"] = entry.id
        archive["grade"] = grade
        var luts = archive["importedLUTs"] as! [[String: Any]]
        luts[0]["slot"] = "look"
        luts[0]["isTechnicalLogBase"] = true
        archive["importedLUTs"] = luts
        try JSONSerialization.data(withJSONObject: archive).write(to: url)
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertNil(restored.errorMessage)
        XCTAssertEqual(restored.importedLUTs.first?.isTechnicalLogBase, true)
        XCTAssertEqual(restored.importedLUTs.first?.slot, .base)
        XCTAssertEqual(restored.grade.lookID, LUTEntry.noneID)
        XCTAssertEqual(restored.grade.lookStrength, 0)
    }

    private func technicalLogCube() -> String {
        let size = 17
        let nodes = [0.0, 0.02, 0.05, 0.08, 0.12, 0.28, 0.46, 0.62, 0.74, 0.82, 0.86, 0.89, 0.91, 0.93, 0.945, 0.955, 0.965]
        let saturation = 1.4
        func tone(_ x: Double) -> Double {
            let clamped = min(max(x, 0), 1)
            let position = clamped * Double(size - 1)
            let lower = min(Int(position), size - 1)
            let upper = min(lower + 1, size - 1)
            let fraction = position - Double(lower)
            return nodes[lower] + (nodes[upper] - nodes[lower]) * fraction
        }
        func luma(_ r: Double, _ g: Double, _ b: Double) -> Double {
            0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        var lines = ["LUT_3D_SIZE 17"]
        let denom = Double(size - 1)
        for blue in 0..<size {
            for green in 0..<size {
                for red in 0..<size {
                    let r = Double(red) / denom
                    let g = Double(green) / denom
                    let b = Double(blue) / denom
                    let y = luma(r, g, b)
                    let yOut = tone(y)
                    lines.append(String(
                        format: "%.6f %.6f %.6f",
                        locale: Locale(identifier: "en_US_POSIX"),
                        yOut + saturation * (r - y),
                        yOut + saturation * (g - y),
                        yOut + saturation * (b - y)
                    ))
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    @MainActor func testSetQualityPresetMapsCaptureColorAndCodecOnce() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        XCTAssertEqual(model.preferences.captureColor, .hlg)
        XCTAssertEqual(model.preferences.codec, .hevc10)
        XCTAssertEqual(model.qualityPreset, VideoQualityPreset.standard)
        XCTAssertEqual(model.availableQualityPresets, Array(VideoQualityPreset.allCases))
        let afterInit = transport.configures
        model.setQualityPreset(.appleLog)
        XCTAssertEqual(model.preferences.captureColor, .appleLog)
        XCTAssertEqual(model.preferences.codec, .hevc10)
        XCTAssertEqual(model.qualityPreset, .appleLog)
        XCTAssertEqual(transport.configures, afterInit + 1)
        model.setQualityPreset(.eco)
        XCTAssertEqual(model.preferences.captureColor, .standard)
        XCTAssertEqual(model.preferences.codec, .hevc8)
        XCTAssertEqual(model.qualityPreset, .eco)
        XCTAssertEqual(transport.configures, afterInit + 2)
        model.setQualityPreset(.standard)
        XCTAssertEqual(model.preferences.captureColor, .hlg)
        XCTAssertEqual(model.preferences.codec, .hevc10)
        var caps = CameraUICapabilities()
        caps.captureColors = [.hlg, .standard]
        model.receive(.capabilities(caps))
        XCTAssertEqual(model.availableQualityPresets, [VideoQualityPreset.standard, .eco])
        model.setQualityPreset(.appleLog)
        XCTAssertEqual(model.preferences.captureColor, .hlg)
        XCTAssertEqual(model.preferences.codec, .hevc10)
        caps.captureColors = [.standard]
        model.receive(.capabilities(caps))
        XCTAssertEqual(model.availableQualityPresets, [VideoQualityPreset.eco])
    }

    @MainActor func testSetAudioRecordingTogglesMuteAndMicrophone() throws {
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: try directory())
        XCTAssertTrue(model.audioRecordingEnabled)
        XCTAssertEqual(model.preferences.microphone, "内置立体声")
        model.setAudioRecording(false)
        XCTAssertFalse(model.audioRecordingEnabled)
        XCTAssertEqual(model.preferences.microphone, "静音")
        XCTAssertEqual(model.preferences.sanitized.microphone, "静音")
        model.setAudioRecording(true)
        XCTAssertTrue(model.audioRecordingEnabled)
        XCTAssertEqual(model.preferences.microphone, "内置立体声")
        var caps = CameraUICapabilities()
        caps.microphones = ["内置单声道", "静音"]
        model.receive(.capabilities(caps))
        model.setAudioRecording(false)
        model.setAudioRecording(true)
        XCTAssertEqual(model.preferences.microphone, "内置单声道")
    }

    @MainActor func testClearLUTPersistsNoneIDThroughRestore() throws {
        let storage = try directory()
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(model.lutName(LUTEntry.noneID), "无")
        model.clearLUT(for: .base)
        XCTAssertEqual(model.grade.baseID, LUTEntry.noneID)
        XCTAssertEqual(model.lutName(model.grade.baseID), "无")
        model.saveRecipe(named: "No Base LUT")
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(restored.grade.baseID, LUTEntry.noneID)
        XCTAssertEqual(restored.selectedRecipe?.grade.baseID, LUTEntry.noneID)
        XCTAssertEqual(restored.lutName(restored.grade.baseID), "无")
        XCTAssertNotEqual(restored.notice, "部分 LUT 文件缺失，当前配置已恢复内置 LUT")
    }

    @MainActor func testCaptureModeSwitchPersistsAndBlocksWhileRecording() throws {
        let storage = try directory()
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(model.captureMode, .video)
        model.setCaptureMode(.photo)
        XCTAssertEqual(model.captureMode, .photo)
        model.flushSave()
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(restored.captureMode, .photo)
        restored.setCaptureMode(.video)
        restored.flushSave()
        restored.toggleRecording()
        restored.setCaptureMode(.photo)
        XCTAssertEqual(restored.captureMode, .video)
        let url = storage.appendingPathComponent("ui-state.json")
        var archive = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        archive.removeValue(forKey: "captureMode")
        try JSONSerialization.data(withJSONObject: archive).write(to: url)
        let legacy = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(legacy.captureMode, .video)
    }

    @MainActor func testPhotoShutterSendsCapturePhotoAndRestores() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        model.setCaptureMode(.photo)
        model.triggerShutter()
        XCTAssertEqual(transport.photos, 1)
        XCTAssertEqual(transport.starts, 0)
        XCTAssertTrue(model.isCapturingPhoto)
        XCTAssertFalse(model.canAdjust)
        XCTAssertEqual(model.photoFlashCount, 1)
        model.triggerShutter()
        XCTAssertEqual(transport.photos, 1)
        let url = URL(fileURLWithPath: "/tmp/H65_test.heic")
        transport.onEvent?(.photoCaptured(url, message: "照片已保存到相册"))
        XCTAssertFalse(model.isCapturingPhoto)
        XCTAssertTrue(model.canAdjust)
        XCTAssertEqual(model.notice, "照片已保存到相册")
        XCTAssertEqual(model.lastPhotoURL, url)
        model.triggerShutter()
        XCTAssertEqual(transport.photos, 2)
        transport.onEvent?(.failure("拍照失败"))
        XCTAssertFalse(model.isCapturingPhoto)
        XCTAssertEqual(model.errorMessage, "拍照失败")
    }

    @MainActor func testToggleLivePhotoPersistsAndLegacyDefaultsFalse() throws {
        let storage = try directory()
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertFalse(model.preferences.livePhoto)
        model.toggleLivePhoto()
        XCTAssertTrue(model.preferences.livePhoto)
        model.flushSave()
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertTrue(restored.preferences.livePhoto)
        let url = storage.appendingPathComponent("ui-state.json")
        var archive = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var prefs = archive["preferences"] as! [String: Any]
        prefs.removeValue(forKey: "livePhoto")
        archive["preferences"] = prefs
        try JSONSerialization.data(withJSONObject: archive).write(to: url)
        let legacy = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertFalse(legacy.preferences.livePhoto)
    }

    @MainActor func testSetCaptureModeSubmitsTransportCommand() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        XCTAssertEqual(transport.captureModes.last, .video)
        model.setCaptureMode(.photo)
        XCTAssertEqual(transport.captureModes.last, .photo)
    }

    @MainActor func testAppIconPersistsAndLegacyDefaultsToFlat() throws {
        let storage = try directory()
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(model.preferences.appIcon, .flat)
        model.setAppIcon(.skeuomorphic)
        XCTAssertEqual(model.preferences.appIcon, .skeuomorphic)
        model.flushSave()
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(restored.preferences.appIcon, .skeuomorphic)
        let url = storage.appendingPathComponent("ui-state.json")
        var archive = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var prefs = archive["preferences"] as! [String: Any]
        prefs.removeValue(forKey: "appIcon")
        archive["preferences"] = prefs
        try JSONSerialization.data(withJSONObject: archive).write(to: url)
        let legacy = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(legacy.preferences.appIcon, .flat)
    }

    @MainActor func testCameraPositionToggleAndBackLensRestore() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        let ultra = try XCTUnwrap(model.capabilities.lenses.first { $0.focalLengthMM == 13 })
        model.selectLens(ultra)
        model.toggleCameraPosition()
        XCTAssertEqual(model.cameraPosition, .front)
        XCTAssertEqual(model.lens, .demoFront)
        XCTAssertEqual(model.lens.focalLengthMM, 23)
        XCTAssertEqual(transport.cameraPositions.last, .front)
        model.toggleCameraPosition()
        XCTAssertEqual(model.cameraPosition, .back)
        XCTAssertEqual(model.lens.focalLengthMM, 13)
        XCTAssertEqual(transport.cameraPositions.last, .back)
        model.toggleCameraPosition()
        XCTAssertEqual(model.cameraPosition, .front)
        model.receive(.preferencesApplied(model.preferences, lens: .demoWide))
        XCTAssertEqual(model.cameraPosition, .back)
    }

    @MainActor func testSetCameraPositionFrontHonorsCapabilityGuard() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        model.receive(.capabilities(CameraUICapabilities(supportsFrontCamera: false)))
        model.setCameraPosition(.front)
        XCTAssertEqual(model.cameraPosition, .back)
        XCTAssertTrue(transport.cameraPositions.isEmpty)
    }

    @MainActor func testFrontCameraMirrorPreferenceToggleAndLegacyDecode() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        XCTAssertFalse(model.preferences.frontCameraMirror)
        model.setPreference(\.frontCameraMirror, true)
        XCTAssertTrue(model.preferences.frontCameraMirror)
        XCTAssertEqual(transport.configures, 2)
        let json = """
        {"resolution":"4K","frameRate":24,"codec":"HEVC · 10-bit","captureColor":"HLG","aspect":"完整画幅"}
        """
        let decoded = try JSONDecoder().decode(CameraPreferences.self, from: Data(json.utf8))
        XCTAssertFalse(decoded.frontCameraMirror)
    }

    @MainActor func testFacePriorityAEPreferenceDefaultsTrueAndLegacyDecode() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        XCTAssertTrue(CameraPreferences().facePriorityAE)
        XCTAssertTrue(model.preferences.facePriorityAE)
        model.setPreference(\.facePriorityAE, false)
        XCTAssertFalse(model.preferences.facePriorityAE)
        let json = """
        {"resolution":"4K","frameRate":24,"codec":"HEVC · 10-bit","captureColor":"HLG","aspect":"完整画幅"}
        """
        let decoded = try JSONDecoder().decode(CameraPreferences.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.facePriorityAE)
    }

    @MainActor func testCinemaAWBPreferenceDefaultsTrueAndLegacyDecode() throws {
        let transport = TestCameraTransport()
        let model = CameraUIModel(transport: transport, storageDirectory: try directory())
        XCTAssertTrue(CameraPreferences().cinemaAWB)
        XCTAssertTrue(model.preferences.cinemaAWB)
        model.setPreference(\.cinemaAWB, false)
        XCTAssertFalse(model.preferences.cinemaAWB)
        let json = """
        {"resolution":"4K","frameRate":24,"codec":"HEVC · 10-bit","captureColor":"HLG","aspect":"完整画幅"}
        """
        let decoded = try JSONDecoder().decode(CameraPreferences.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.cinemaAWB)
    }

    @MainActor func testAWBWarmModePreferenceDefaultsAndLegacyDecode() throws {
        XCTAssertEqual(CameraPreferences().awbWarmMode, .standard)
        let json = """
        {"resolution":"4K","frameRate":24,"codec":"HEVC · 10-bit","captureColor":"HLG","aspect":"完整画幅"}
        """
        let decoded = try JSONDecoder().decode(CameraPreferences.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.awbWarmMode, .standard)
    }
}
