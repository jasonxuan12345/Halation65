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
        app.buttons["返回取景"].tap()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 3))
        XCTAssertTrue(shutterReadoutButton(app: app).waitForExistence(timeout: 3))
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        activeApp = app
        if app.state != .notRunning { app.terminate() }
        app.launch()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 15))
        return app
    }

    private func capture(_ name: String, app: XCUIApplication) {
        // XCTest's element queries can complete while the 220ms drawer animation
        // is still compositing. Capture its settled appearance, not a transition.
        Thread.sleep(forTimeInterval: 0.35)
        // Capture the display, not the application accessibility element. The
        // latter can use a stale portrait crop after a landscape rotation.
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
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
        XCTAssertEqual(viewfinder.frame.minY, app.windows.firstMatch.frame.minY, accuracy: 1,
                       "The portrait preview must start at the screen's top edge")
        let topBar = app.descendants(matching: .any).matching(identifier: "camera.topBar").firstMatch
        XCTAssertTrue(topBar.exists)
        XCTAssertGreaterThan(topBar.frame.minY, viewfinder.frame.minY)
        XCTAssertLessThan(topBar.frame.maxY, viewfinder.frame.midY)
        XCTAssertGreaterThan(app.staticTexts["演示"].frame.minY, topBar.frame.maxY,
                             "The demo badge must sit below the safe-area top bar")
        for identifier in ["camera.record", "camera.recipeMenu", "camera.recipeDial", "camera.lenses", "camera.captureMode", "camera.adjustments", "camera.lastPhoto"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: identifier).firstMatch.isHittable, identifier)
        }
        app.descendants(matching: .any).matching(identifier: "camera.lastPhoto").firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "camera.gallery").firstMatch
            .waitForExistence(timeout: 3))
        app.buttons.matching(identifier: "camera.gallery.close").firstMatch.tap()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 3))
        capture("16-portrait-full-width-preview", app: app)
    }

    func testLensControlExpandsSelectsAndDismissesWithoutFocusingInBothOrientations() {
        let app = launch()
        for landscape in [false, true] {
            XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
            assertOrientation(landscape: landscape, app: app)
            if landscape { enableExposureOverlay(app: app) }
            let adjustments = app.buttons["camera.adjustments"]
            XCTAssertTrue(adjustments.isHittable)
            let collapsed = assertLensControl(expanded: false, app: app)
            let leadingEdge = collapsed.frame.minX
            XCTAssertEqual(collapsed.frame.width, 44, accuracy: 1)
            XCTAssertEqual(collapsed.frame.height, 44, accuracy: 1)
            XCTAssertFalse(app.buttons["camera.lens.demo-ultra"].exists)

            collapsed.tap()
            let expanded = assertLensControl(expanded: true, app: app)
            XCTAssertTrue(expanded.isHittable)
            XCTAssertEqual(expanded.frame.height, 44, accuracy: 1)
            XCTAssertEqual(expanded.frame.minX, leadingEdge, accuracy: 1)
            XCTAssertLessThanOrEqual(expanded.frame.maxX, adjustments.frame.minX - 8)
            XCTAssertFalse(expanded.frame.intersects(adjustments.frame))
            if landscape {
                let shutter = shutterReadoutButton(app: app)
                XCTAssertTrue(shutter.waitForExistence(timeout: 2))
                XCTAssertFalse(expanded.frame.intersects(shutter.frame))
            }

            let lensID = landscape ? "demo-wide" : "demo-ultra"
            let focalLength = landscape ? "24mm" : "13mm"
            let lens = app.buttons["camera.lens.\(lensID)"]
            XCTAssertTrue(lens.isHittable)
            lens.tap()
            let selected = NSPredicate { _, _ in lens.isSelected }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: nil)], timeout: 3), .completed)
            XCTAssertEqual(assertLensControl(expanded: true, app: app).frame.minX, leadingEdge, accuracy: 1)
            capture(landscape ? "18-landscape-lenses-expanded" : "17-portrait-lenses-expanded", app: app)

            let viewfinder = app.descendants(matching: .any).matching(identifier: "camera.viewfinder").firstMatch
            let focus = app.descendants(matching: .any).matching(identifier: "camera.focusPoint").firstMatch
            let previewCenter = viewfinder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            XCTAssertFalse(focus.exists)
            previewCenter.tap()
            let dismissed = assertLensControl(expanded: false, app: app)
            XCTAssertTrue(dismissed.isHittable)
            XCTAssertTrue(dismissed.label.contains(focalLength))
            XCTAssertFalse(lens.exists)
            XCTAssertFalse(focus.exists, "Dismissing the lens tray must consume the tap without focusing")

            // The next tap still performs ordinary tap-to-focus.
            previewCenter.tap()
            XCTAssertTrue(focus.exists || focus.waitForExistence(timeout: 2))
            XCTAssertTrue(focus.waitForNonExistence(timeout: 4))
        }
    }

    func testSwitchCameraUpdatesDemoLensLabels() {
        let app = launch()
        let switchControl = app.buttons["camera.switchCamera"]
        XCTAssertTrue(switchControl.waitForExistence(timeout: 5))
        switchControl.tap()
        let lenses = app.buttons["camera.lenses"]
        XCTAssertTrue(lenses.waitForExistence(timeout: 3))
        let frontLabel = NSPredicate { _, _ in lenses.label.contains("23mm") }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: frontLabel, object: nil)], timeout: 3), .completed)
        lenses.tap()
        XCTAssertTrue(app.buttons["camera.lens.demo-front"].waitForExistence(timeout: 3))
        switchControl.tap()
        XCTAssertTrue(lenses.waitForExistence(timeout: 3))
        let backLabel = NSPredicate { _, _ in lenses.label.contains("24mm") }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: backLabel, object: nil)], timeout: 3), .completed)
    }

    func testLensControlCollapsesWhenOpeningPanelOrStartingRecording() {
        let app = launch()
        app.buttons["camera.lenses"].tap()
        _ = assertLensControl(expanded: true, app: app)
        let topBar = app.descendants(matching: .any).matching(identifier: "camera.topBar").firstMatch
        topBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        _ = assertLensControl(expanded: false, app: app)

        app.buttons["camera.lenses"].tap()
        _ = assertLensControl(expanded: true, app: app)
        app.buttons["camera.adjustments"].tap()
        XCTAssertTrue(app.buttons["收起面板"].waitForExistence(timeout: 3))
        app.buttons["收起面板"].tap()
        _ = assertLensControl(expanded: false, app: app)

        app.buttons["camera.lenses"].tap()
        _ = assertLensControl(expanded: true, app: app)
        app.buttons["camera.record"].tap()
        XCTAssertTrue(app.buttons["停止录制"].waitForExistence(timeout: 3))
        let collapsed = assertLensControl(expanded: false, app: app)
        XCTAssertFalse(collapsed.isEnabled)
        XCTAssertFalse(app.buttons["camera.lens.demo-wide"].exists)
        app.buttons["camera.record"].tap()
        XCTAssertTrue(app.buttons["camera.adjustments"].waitForExistence(timeout: 3))
        XCTAssertTrue(assertLensControl(expanded: false, app: app).isEnabled)
    }

    @discardableResult
    private func assertLensControl(expanded: Bool, app: XCUIApplication) -> XCUIElement {
        let control = app.descendants(matching: .any).matching(identifier: "camera.lenses").firstMatch
        let state = expanded ? "Expanded" : "Collapsed"
        let settled = NSPredicate { _, _ in
            control.exists && (control.value as? String) == state && abs(control.frame.height - 44) < 1
                && (expanded || abs(control.frame.width - 44) < 1)
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 8), .completed)
        return control
    }

    func testHomeRecipeMenuSelectsRecipeAndOpensLibrary() {
        let app = launch()
        let title = app.buttons["camera.recipeMenu"]
        capture("13-portrait-recipe-menu", app: app)
        title.tap()
        XCTAssertTrue(app.staticTexts["我的预设"].waitForExistence(timeout: 3))
        let arri = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "阿莱影调")).firstMatch
        let recipeList = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.tables.firstMatch
        for _ in 0..<8 where !arri.isHittable {
            XCTAssertTrue(recipeList.exists)
            recipeList.swipeUp()
        }
        XCTAssertTrue(arri.waitForExistence(timeout: 3))
        arri.tap()
        app.buttons["收起面板"].tap()
        let arriHUD = NSPredicate(format: "label CONTAINS %@", "ARRI")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: arriHUD, object: title)], timeout: 3), .completed)
        title.tap()
        XCTAssertTrue(app.staticTexts["我的预设"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["管理 LUT"].exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "panel.recipes").firstMatch
            .waitForExistence(timeout: 3))
    }

    func testTextureScrollFromDialRevealsHalationAndGrainInBothOrientations() {
        let app = launch()
        for landscape in [false, true] {
            XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
            assertOrientation(landscape: landscape, app: app)
            app.buttons["camera.adjustments"].tap()
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "panel.adjustments").firstMatch
                .waitForExistence(timeout: 3))
            app.buttons["质感"].tap()
            let namedScroll = app.scrollViews["adjustments.scroll"]
            let scroll = namedScroll.exists ? namedScroll : app.scrollViews.firstMatch
            XCTAssertTrue(scroll.waitForExistence(timeout: 3))
            let firstDial = app.descendants(matching: .any).matching(identifier: "dial.细节柔化").firstMatch
            // Bring the top into view when reopening a panel in the other orientation.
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
            XCTAssertLessThanOrEqual(grain.frame.maxY, app.buttons["保存预设"].frame.minY)
            capture(landscape ? "15-landscape-texture-bottom" : "14-portrait-texture-bottom", app: app)
            app.buttons["收起面板"].tap()
        }
    }

    func testTextureDialTapAndHorizontalDragAdjustValue() {
        let app = launch()
        app.buttons["camera.adjustments"].tap()
        app.buttons["质感"].tap()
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
        app.buttons["camera.adjustments"].tap()
        capture("03-portrait-color", app: app)
        app.buttons["保存预设"].tap()
        let name = app.textFields["recipe.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        if let current = name.value as? String {
            name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        name.typeText("UI Test Recipe")
        app.buttons["recipe.save"].tap()
        app.buttons["收起面板"].tap()
        app.buttons["camera.recipeMenu"].tap()
        let list = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.tables.firstMatch
        let recipe = app.descendants(matching: .any)["UI Test Recipe"]
        for _ in 0..<5 where !recipe.exists {
            if list.exists { list.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(recipe.waitForExistence(timeout: 5))
        if recipe.exists && !recipe.isHittable { app.swipeUp() }
        capture("04-portrait-library", app: app)
    }

    func testRecordDimWakeAndStop() {
        let app = launch()
        let record = app.buttons["camera.record"]
        record.tap()
        XCTAssertTrue(app.buttons["停止录制"].waitForExistence(timeout: 3))
        capture("06-portrait-recording", app: app)
        XCTAssertFalse(app.buttons["camera.adjustments"].exists)
        app.buttons["camera.deck.节能"].tap()
        XCTAssertTrue(app.buttons["恢复亮屏"].waitForExistence(timeout: 3))
        capture("10-portrait-dimmed", app: app)
        app.buttons["恢复亮屏"].tap()
        XCTAssertTrue(app.buttons["停止录制"].exists)
        record.tap()
        XCTAssertTrue(app.buttons["camera.adjustments"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["演示结束 · 未生成视频"].exists)
    }

    func testLandscapeDrawerAndSettingsNavigation() {
        let app = launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        assertOrientation(landscape: true, app: app)
        capture("02-landscape-home", app: app)
        app.buttons["camera.adjustments"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "panel.adjustments").firstMatch
            .waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "dial.底色（还原）").firstMatch
            .waitForExistence(timeout: 3))
        capture("09-landscape-color", app: app)
        app.buttons["质感"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "dial.细节柔化").firstMatch
            .waitForExistence(timeout: 3))
        capture("11-landscape-texture", app: app)
        app.buttons["白平衡"].tap()
        XCTAssertTrue(app.switches["自动白平衡"].waitForExistence(timeout: 3))
        capture("12-landscape-whitebalance", app: app)
        app.buttons["收起面板"].tap()
        app.buttons["camera.recipeMenu"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "panel.recipes").firstMatch
            .waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["我的预设"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["管理 LUT"].waitForExistence(timeout: 3))
        capture("08-landscape-library", app: app)
        app.buttons["收起面板"].tap()
        XCTAssertFalse(shutterReadoutButton(app: app).exists)
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["视频格式"].waitForExistence(timeout: 3))
        tapExposureOverlaySwitchOn(app: app)
        capture("07-landscape-settings", app: app)
        app.buttons["返回取景"].tap()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 3))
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
