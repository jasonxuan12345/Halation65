import XCTest

final class CameraUIFlowTests: XCTestCase {
    private var activeApp: XCUIApplication?

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownWithError() throws {
        activeApp?.terminate()
        activeApp = nil
        XCUIDevice.shared.orientation = .portrait
    }

    private func exposureOverlayToggle(app: XCUIApplication) -> XCUIElement {
        app.switches["settings.exposureOverlay"].firstMatch
    }

    private func scrollExposureOverlayIntoView(app: XCUIApplication) {
        let toggle = exposureOverlayToggle(app: app)
        for _ in 0..<5 where !toggle.exists || !toggle.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(toggle.exists)
        XCTAssertTrue(toggle.isHittable)
    }

    private func tapExposureOverlaySwitchOn(app: XCUIApplication) {
        scrollExposureOverlayIntoView(app: app)
        let toggle = exposureOverlayToggle(app: app)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    private func enableExposureOverlay(app: XCUIApplication) {
        XCTAssertFalse(shutterReadoutButton(app: app).exists)
        let settings = app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        settings.tap()
        XCTAssertTrue(app.staticTexts["视频格式"].waitForExistence(timeout: 3))
        tapExposureOverlaySwitchOn(app: app)
        tapSettingsBack(app: app)
        assertRecordReady(app: app)
        XCTAssertTrue(shutterReadoutButton(app: app).waitForExistence(timeout: 3))
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        activeApp = app
        if app.state != .notRunning { app.terminate() }
        app.launch()
        assertRecordReady(app: app, timeout: 15)
        return app
    }

    private func capture(_ name: String, app: XCUIApplication) {
        Thread.sleep(forTimeInterval: 0.35)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func lutDeckButton(app: XCUIApplication) -> XCUIElement {
        app.buttons["camera.adjustments"].firstMatch
    }

    private func lutCapsule(app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "camera.lut.capsule").firstMatch
    }

    private func focalLensRail(app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "camera.lenses").firstMatch
    }

    private func openAdjustments(app: XCUIApplication) {
        if lutDeckButton(app: app).isHittable {
            lutDeckButton(app: app).tap()
        } else if lutCapsule(app: app).isHittable {
            lutCapsule(app: app).tap()
        } else {
            app.buttons["camera.adjustments"].tap()
        }
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "panel.adjustments").firstMatch
            .waitForExistence(timeout: 3))
        assertRecordBlockedByDrawer(app: app)
    }

    private func closeAdjustments(app: XCUIApplication) {
        app.buttons["完成"].tap()
        assertRecordReady(app: app)
    }

    private func openTextureTab(app: XCUIApplication) {
        let tab = app.descendants(matching: .any).matching(identifier: "adjustments.tab.质感").firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 3))
        tab.tap()
    }

    private func openRecipeLibraryFromSettings(app: XCUIApplication) {
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["视频格式"].waitForExistence(timeout: 3))
        let manage = app.buttons["settings.manageRecipes"].firstMatch
        for _ in 0..<6 where !manage.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(manage.waitForExistence(timeout: 3))
        manage.tap()
        XCTAssertTrue(app.staticTexts["我的预设"].waitForExistence(timeout: 3))
    }

    private func openRecipePanel(app: XCUIApplication) {
        openRecipeLibraryFromSettings(app: app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "panel.recipes").firstMatch
            .waitForExistence(timeout: 3))
    }

    private func settingsBackButton(app: XCUIApplication) -> XCUIElement {
        if app.buttons["返回取景"].exists { return app.buttons["返回取景"] }
        let bar = app.navigationBars.firstMatch
        if bar.buttons["返回"].exists { return bar.buttons["返回"] }
        if bar.buttons["Back"].exists { return bar.buttons["Back"] }
        return bar.buttons.element(boundBy: 0)
    }

    private func tapSettingsBack(app: XCUIApplication) {
        let back = settingsBackButton(app: app)
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        back.tap()
    }

    private func dismissRecipeLibrarySheet(app: XCUIApplication) {
        app.buttons["收起面板"].tap()
        XCTAssertTrue(settingsBackButton(app: app).waitForExistence(timeout: 3))
        tapSettingsBack(app: app)
        assertRecordReady(app: app)
    }

    func testPortraitPreviewFillsWidthAndControlsRemainHittable() {
        let app = launch()
        assertOrientation(landscape: false, app: app)
        let viewfinder = app.descendants(matching: .any).matching(identifier: "camera.viewfinder").firstMatch
        let fullWidth = NSPredicate { _, _ in
            viewfinder.exists && viewfinder.frame.width >= app.windows.firstMatch.frame.width - 2
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: fullWidth, object: nil)], timeout: 5), .completed)
        XCTAssertEqual(viewfinder.frame.height / viewfinder.frame.width, 16.0 / 9.0, accuracy: 0.02)
        let topBar = app.descendants(matching: .any).matching(identifier: "camera.topBar").firstMatch
        XCTAssertTrue(topBar.exists)
        let previewMinY = viewfinder.frame.minY
        XCTAssertLessThanOrEqual(previewMinY, topBar.frame.maxY + 2,
                                 "The portrait preview should sit directly below the top bar")
        XCTAssertGreaterThanOrEqual(previewMinY, 0)
        XCTAssertGreaterThan(app.staticTexts["演示"].frame.minY, topBar.frame.maxY,
                             "The demo badge must sit below the safe-area top bar")
        for identifier in ["camera.record", "camera.adjustments", "camera.lenses", "camera.captureMode", "camera.lut.capsule", "camera.lastPhoto"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: identifier).firstMatch.isHittable, identifier)
        }
        XCTAssertTrue(app.buttons["设置"].firstMatch.isHittable)
        app.descendants(matching: .any).matching(identifier: "camera.lastPhoto").firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "camera.gallery").firstMatch
            .waitForExistence(timeout: 3))
        app.buttons.matching(identifier: "camera.gallery.close").firstMatch.tap()
        assertRecordReady(app: app)
        capture("16-portrait-full-width-preview", app: app)
    }

    func testLensControlExpandsSelectsAndDismissesWithoutFocusingInBothOrientations() {
        let app = launch()
        for landscape in [false, true] {
            XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
            assertOrientation(landscape: landscape, app: app)
            if landscape { enableExposureOverlay(app: app) }

            let rail = focalLensRail(app: app)
            XCTAssertTrue(rail.waitForExistence(timeout: 3))
            XCTAssertTrue(rail.isHittable)

            let lensID = landscape ? "demo-wide" : "demo-ultra"
            let lens = app.buttons["camera.lens.\(lensID)"]
            XCTAssertTrue(lens.waitForExistence(timeout: 3) && lens.isHittable)
            XCTAssertTrue(app.buttons["camera.lens.demo-ultra"].exists || landscape)

            lens.tap()
            let selected = NSPredicate { evaluatedObject, _ in
                guard let lens = evaluatedObject as? XCUIElement else { return false }
                return lens.isSelected || (lens.value as? String) == "selected"
            }
            XCTAssertEqual(
                XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: lens)], timeout: 3),
                .completed)
            capture(landscape ? "18-landscape-lenses-expanded" : "17-portrait-lenses-expanded", app: app)

            let viewfinder = app.descendants(matching: .any).matching(identifier: "camera.viewfinder").firstMatch
            let focus = app.descendants(matching: .any).matching(identifier: "camera.focusPoint").firstMatch
            let previewCenter = viewfinder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            XCTAssertFalse(focus.exists)
            previewCenter.tap()
            XCTAssertTrue(lens.exists)
            XCTAssertTrue(focus.exists || focus.waitForExistence(timeout: 2), "Viewfinder taps must focus without collapsing the focal rail")
            XCTAssertTrue(focus.waitForNonExistence(timeout: 4))
        }
    }

    func testSwitchCameraUpdatesDemoLensLabels() {
        let app = launch()
        let switchControl = app.buttons["camera.switchCamera"]
        XCTAssertTrue(switchControl.waitForExistence(timeout: 5))
        switchControl.tap()
        let frontLens = app.descendants(matching: .any).matching(identifier: "camera.lens.demo-front").firstMatch
        XCTAssertTrue(frontLens.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["camera.lens.demo-wide"].exists)
        switchControl.tap()
        XCTAssertTrue(app.buttons["camera.lens.demo-wide"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["camera.lens.demo-ultra"].exists)
    }

    func testLensControlCollapsesWhenOpeningPanelOrStartingRecording() {
        let app = launch()
        XCTAssertTrue(focalLensRail(app: app).exists)
        openAdjustments(app: app)
        XCTAssertFalse(focalLensRail(app: app).exists)
        closeAdjustments(app: app)
        XCTAssertTrue(focalLensRail(app: app).waitForExistence(timeout: 3))

        openAdjustments(app: app)
        closeAdjustments(app: app)

        app.buttons["camera.record"].tap()
        XCTAssertTrue(app.buttons["停止录制"].waitForExistence(timeout: 3))
        XCTAssertFalse(focalLensRail(app: app).exists)
        XCTAssertFalse(app.buttons["camera.lens.demo-wide"].exists)
        app.buttons["camera.record"].firstMatch.tap()
        XCTAssertTrue(lutDeckButton(app: app).waitForExistence(timeout: 3))
        XCTAssertTrue(focalLensRail(app: app).waitForExistence(timeout: 3))
    }

    func testHomeRecipeMenuSelectsRecipeAndOpensLibrary() {
        let app = launch()
        capture("13-portrait-recipe-menu", app: app)
        openRecipeLibraryFromSettings(app: app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "panel.recipes").firstMatch
            .waitForExistence(timeout: 3))
        let arri = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "阿莱影调")).firstMatch
        let recipeList = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.tables.firstMatch
        for _ in 0..<8 where !arri.isHittable {
            XCTAssertTrue(recipeList.exists)
            recipeList.swipeUp()
        }
        XCTAssertTrue(arri.waitForExistence(timeout: 3))
        arri.tap()
        dismissRecipeLibrarySheet(app: app)
        let hudCapsule = lutCapsule(app: app)
        let arriHUD = NSPredicate(format: "label CONTAINS %@", "ARRI")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: arriHUD, object: hudCapsule)], timeout: 3), .completed)
        openRecipeLibraryFromSettings(app: app)
        XCTAssertTrue(app.staticTexts["我的预设"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["管理 LUT"].exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "panel.recipes").firstMatch
            .waitForExistence(timeout: 3))
        dismissRecipeLibrarySheet(app: app)
    }

    func testTextureScrollFromDialRevealsHalationAndGrainInBothOrientations() {
        let app = launch()
        for landscape in [false, true] {
            XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
            assertOrientation(landscape: landscape, app: app)
            openAdjustments(app: app)
            openTextureTab(app: app)
            let namedScroll = app.scrollViews["adjustments.scroll"]
            let scroll = namedScroll.exists ? namedScroll : app.scrollViews.firstMatch
            XCTAssertTrue(scroll.waitForExistence(timeout: 3))
            let firstDial = app.descendants(matching: .any).matching(identifier: "dial.细节柔化").firstMatch
            scroll.swipeDown()
            XCTAssertTrue(firstDial.isHittable)
            let previous = firstDial.value as? String
            let start = firstDial.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = start.withOffset(CGVector(dx: 0, dy: -110))
            start.press(forDuration: 0.05, thenDragTo: end)
            XCTAssertEqual(firstDial.value as? String, previous, "Vertical scrolling must not change the dial")
            let grain = app.descendants(matching: .any).matching(identifier: "dial.颗粒").firstMatch
            for _ in 0..<4 where !grain.isHittable || grain.frame.maxY > scroll.frame.maxY {
                scroll.swipeUp()
            }
            let halation = app.descendants(matching: .any).matching(identifier: "dial.光晕").firstMatch
            XCTAssertTrue(halation.isHittable)
            XCTAssertTrue(grain.isHittable)
            XCTAssertLessThanOrEqual(grain.frame.maxY, scroll.frame.maxY + 1)
            XCTAssertGreaterThanOrEqual(grain.frame.minY, app.buttons["完成"].frame.maxY)
            capture(landscape ? "15-landscape-texture-bottom" : "14-portrait-texture-bottom", app: app)
            closeAdjustments(app: app)
        }
    }

    func testTextureDialTapAndHorizontalDragAdjustValue() {
        let app = launch()
        openAdjustments(app: app)
        openTextureTab(app: app)
        let dial = app.descendants(matching: .any).matching(identifier: "dial.细节柔化").firstMatch
        XCTAssertTrue(dial.waitForExistence(timeout: 3))
        let left = dial.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
        let right = dial.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5))
        left.tap()
        let tappedValue = dial.value as? String
        left.press(forDuration: 0.05, thenDragTo: right)
        XCTAssertNotEqual(dial.value as? String, tappedValue)
        let draggedValue = dial.value as? String
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        XCTAssertNotEqual(dial.value as? String, draggedValue)
    }

    func testSaveRecipeAndFindItInLibrary() {
        let app = launch()
        capture("01-portrait-home", app: app)
        openAdjustments(app: app)
        capture("03-portrait-color", app: app)
        openTextureTab(app: app)
        let dial = app.descendants(matching: .any).matching(identifier: "dial.细节柔化").firstMatch
        XCTAssertTrue(dial.waitForExistence(timeout: 3))
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5)).tap()
        closeAdjustments(app: app)
        openRecipeLibraryFromSettings(app: app)
        app.buttons["新建预设"].tap()
        let name = app.textFields["recipe.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        if let current = name.value as? String {
            name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        name.typeText("UI Test Recipe")
        app.buttons["recipe.save"].tap()
        dismissRecipeLibrarySheet(app: app)
        openRecipeLibraryFromSettings(app: app)
        let list = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.tables.firstMatch
        let recipe = app.descendants(matching: .any)["UI Test Recipe"]
        for _ in 0..<5 where !recipe.exists {
            if list.exists { list.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(recipe.waitForExistence(timeout: 5))
        if recipe.exists && !recipe.isHittable { app.swipeUp() }
        capture("04-portrait-library", app: app)
        dismissRecipeLibrarySheet(app: app)
    }

    func testRecordDimWakeAndStop() {
        let app = launch()
        let record = app.buttons["camera.record"]
        record.tap()
        XCTAssertTrue(app.buttons["停止录制"].waitForExistence(timeout: 3))
        capture("06-portrait-recording", app: app)
        XCTAssertFalse(lutDeckButton(app: app).exists)
        app.buttons["camera.deck.节能"].tap()
        XCTAssertTrue(app.buttons["恢复亮屏"].waitForExistence(timeout: 3))
        capture("10-portrait-dimmed", app: app)
        app.buttons["恢复亮屏"].tap()
        XCTAssertTrue(app.buttons["停止录制"].exists)
        app.buttons["camera.record"].tap()
        XCTAssertTrue(lutDeckButton(app: app).waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["演示结束 · 未生成视频"].exists)
    }

    func testLandscapeDrawerAndSettingsNavigation() {
        let app = launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        assertOrientation(landscape: true, app: app)
        capture("02-landscape-home", app: app)
        openAdjustments(app: app)
        XCTAssertTrue(app.staticTexts["底色 · 相机"].waitForExistence(timeout: 3))
        capture("09-landscape-color", app: app)
        openTextureTab(app: app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "dial.细节柔化").firstMatch
            .waitForExistence(timeout: 3))
        capture("11-landscape-texture", app: app)
        app.buttons["adjustments.tab.白平衡"].tap()
        XCTAssertTrue(app.switches["自动白平衡"].waitForExistence(timeout: 3))
        capture("12-landscape-whitebalance", app: app)
        closeAdjustments(app: app)
        openRecipePanel(app: app)
        XCTAssertTrue(app.staticTexts["我的预设"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["管理 LUT"].waitForExistence(timeout: 3))
        capture("08-landscape-library", app: app)
        dismissRecipeLibrarySheet(app: app)
        XCTAssertFalse(shutterReadoutButton(app: app).exists)
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["视频格式"].waitForExistence(timeout: 3))
        tapExposureOverlaySwitchOn(app: app)
        capture("07-landscape-settings", app: app)
        tapSettingsBack(app: app)
        assertRecordReady(app: app)
        XCTAssertTrue(shutterReadoutButton(app: app).waitForExistence(timeout: 3))
        XCUIDevice.shared.orientation = .portrait
        assertOrientation(landscape: false, app: app)
        let shutter = shutterReadoutButton(app: app)
        XCTAssertTrue(shutter.waitForExistence(timeout: 3))
        shutter.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "panel.exposure").firstMatch
            .waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "dial.快门速度").firstMatch
            .waitForExistence(timeout: 3))
        capture("05-portrait-exposure", app: app)
    }

    func testNativeSettingsNavigationGalleryAndLUTDrawerCycles() {
        let app = launch()
        let settings = app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 3))

        for _ in 0..<8 {
            settings.tap()
            XCTAssertTrue(app.staticTexts["视频格式"].waitForExistence(timeout: 3))
            XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 3))
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "panel.settings").firstMatch
                .waitForExistence(timeout: 3))
            XCTAssertTrue(app.switches["settings.exposureOverlay"].firstMatch.exists
                          || app.switches.firstMatch.exists)
            tapSettingsBack(app: app)
            assertRecordReady(app: app)

            app.descendants(matching: .any).matching(identifier: "camera.lastPhoto").firstMatch.tap()
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "camera.gallery").firstMatch
                .waitForExistence(timeout: 3))
            app.buttons.matching(identifier: "camera.gallery.close").firstMatch.tap()
            assertRecordReady(app: app)
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "camera.gallery").firstMatch.exists)

            openAdjustments(app: app)
            XCTAssertTrue(app.staticTexts["双 LUT 调色"].waitForExistence(timeout: 3))
            closeAdjustments(app: app)
            assertRecordReady(app: app)
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "panel.adjustments").firstMatch.exists)
        }
        capture("19-native-settings-gallery-lut-cycles", app: app)
    }

    private func assertRecordReady(app: XCUIApplication, timeout: TimeInterval = 3) {
        let record = app.buttons["camera.record"]
        XCTAssertTrue(record.waitForExistence(timeout: timeout))
        let hittable = NSPredicate { _, _ in record.exists && record.isHittable }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: nil)], timeout: timeout),
                       .completed)
    }

    private func assertRecordBlockedByDrawer(app: XCUIApplication) {
        let record = app.buttons["camera.record"]
        let blocked = NSPredicate { _, _ in !record.exists || !record.isHittable }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: blocked, object: nil)], timeout: 3),
                       .completed)
        if record.exists {
            XCTAssertFalse(record.isHittable)
        }
    }

    private func shutterReadoutButton(app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '1/'")).firstMatch
    }

    private func assertOrientation(landscape: Bool, app: XCUIApplication) {
        let device = NSPredicate { _, _ in
            switch XCUIDevice.shared.orientation {
            case .landscapeLeft, .landscapeRight: return landscape
            case .portrait: return !landscape
            default: return false
            }
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: device, object: nil)], timeout: 8), .completed,
                       "The device must settle in the requested physical orientation.")
        let portraitWindow = NSPredicate { _, _ in
            let frame = app.windows.firstMatch.frame
            return frame.height > frame.width
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: portraitWindow, object: nil)], timeout: 8), .completed,
                       "The interface stays portrait-locked while controls follow device orientation.")
    }
}