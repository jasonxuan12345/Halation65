import XCTest
@testable import Halation65UI

@MainActor
private final class TestCameraTransport: CameraUITransport {
    let isDemo = true
    var onEvent: ((CameraUIEvent) -> Void)?
    var starts = 0
    var stops = 0
    var focused = 0
    var configures = 0
    func submit(_ command: CameraUICommand) {
        switch command {
        case .startRecording: starts += 1
        case .stopRecording: stops += 1
        case .focus(_): focused += 1
        case .configure(_): configures += 1
        default: break
        }
    }
}

final class CameraUIModelTests: XCTestCase {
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
        XCTAssertEqual(model.recipes.count, 5)
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(restored.recipeName, "自己的配方")
        XCTAssertEqual(restored.grade.grain, 0.73)
        XCTAssertEqual(restored.recipes.count, 5)
        let data = try restored.exportRecipe(restored.recipes.last!)
        let transfer = try JSONDecoder().decode(RecipeTransfer.self, from: data)
        XCTAssertEqual(transfer.grade.grain, 0.73)
        XCTAssertEqual(transfer.baseName, "Soft Neutral")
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
        model.saveRecipe(named: "External LUT Recipe")
        let file = model.lutDirectory.appendingPathComponent(try XCTUnwrap(entry.fileName))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.removeItem(at: file)
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(restored.grade.baseID, "soft-neutral")
        XCTAssertTrue(restored.importedLUTs.isEmpty)
        restored.resetAdjustment()
        XCTAssertEqual(restored.grade.baseID, "soft-neutral")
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

    @MainActor func testDeleteReferencedLUTFallsBackToBuiltIns() async throws {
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
        model.saveRecipe(named: "Uses Imported LUTs")
        let recipeID = try XCTUnwrap(model.selectedRecipeID)
        let baseFile = model.lutDirectory.appendingPathComponent(try XCTUnwrap(baseEntry.fileName))
        let lookFile = model.lutDirectory.appendingPathComponent(try XCTUnwrap(lookEntry.fileName))
        model.deleteLUT(baseEntry)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.importedLUTs.contains { $0.id == baseEntry.id })
        XCTAssertFalse(FileManager.default.fileExists(atPath: baseFile.path))
        XCTAssertEqual(model.grade.baseID, "soft-neutral")
        XCTAssertEqual(model.recipes.first { $0.id == recipeID }?.grade.baseID, "soft-neutral")
        model.deleteLUT(lookEntry)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.importedLUTs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: lookFile.path))
        XCTAssertEqual(model.grade.lookID, "amber-fade")
        XCTAssertEqual(model.recipes.first { $0.id == recipeID }?.grade.lookID, "amber-fade")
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
        let source = storage.appendingPathComponent("AppleLog_to_Rec709.cube")
        try cube.write(to: source, atomically: true, encoding: .utf8)
        let model = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        let imported = await model.importLUTs([source])
        XCTAssertEqual(imported, 1)
        let entry = try XCTUnwrap(model.importedLUTs.first)
        XCTAssertEqual(entry.slot, .base)
        model.selectLUT(entry, for: .base)
        model.saveRecipe(named: "Uses Reclassified LUT")
        let recipe = try XCTUnwrap(model.recipes.last)
        model.renameLUT(entry, to: "  Custom Name  ")
        XCTAssertEqual(model.importedLUTs.first?.name, "Custom Name")
        model.renameLUT(try XCTUnwrap(model.importedLUTs.first), to: "Soft Neutral")
        XCTAssertEqual(model.errorMessage, "已有同名 LUT，请使用其他名称。")
        XCTAssertEqual(model.importedLUTs.first?.name, "Custom Name")
        model.renameLUT(try XCTUnwrap(model.importedLUTs.first), to: "   ")
        XCTAssertEqual(model.errorMessage, "请输入 LUT 名称。")
        model.setLUTSlot(try XCTUnwrap(model.importedLUTs.first), to: .look)
        XCTAssertEqual(model.importedLUTs.first?.slot, .look)
        model.errorMessage = nil
        model.newRecipe()
        model.applyRecipe(recipe)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.grade.baseID, entry.id)
        model.flushSave()
        let restored = CameraUIModel(transport: TestCameraTransport(), storageDirectory: storage)
        XCTAssertEqual(restored.importedLUTs.first?.name, "Custom Name")
        XCTAssertEqual(restored.importedLUTs.first?.slot, .look)
        XCTAssertEqual(restored.grade.baseID, entry.id)
        XCTAssertNotEqual(restored.notice, "部分 LUT 文件缺失，当前配置已恢复内置 LUT")
        restored.applyRecipe(try XCTUnwrap(restored.recipes.first { $0.id == recipe.id }))
        XCTAssertEqual(restored.grade.baseID, entry.id)
        XCTAssertNil(restored.errorMessage)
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
}
