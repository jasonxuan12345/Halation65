import XCTest

final class CameraUIFlowTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownWithError() throws { XCUIDevice.shared.orientation = .portrait }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 10))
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

    func testSaveRecipeAndFindItInLibrary() {
        let app = launch()
        capture("01-portrait-home", app: app)
        app.buttons["camera.deck.调节"].tap()
        capture("03-portrait-color", app: app)
        app.buttons["保存配方"].tap()
        let name = app.textFields["recipe.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        if let current = name.value as? String {
            name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        name.typeText("UI Test Recipe")
        app.buttons["recipe.save"].tap()
        app.buttons["收起面板"].tap()
        app.buttons["camera.deck.配方库"].tap()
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
        XCTAssertFalse(app.buttons["camera.deck.调节"].exists)
        app.buttons["camera.deck.节能"].tap()
        XCTAssertTrue(app.buttons["恢复亮屏"].waitForExistence(timeout: 3))
        capture("10-portrait-dimmed", app: app)
        app.buttons["恢复亮屏"].tap()
        XCTAssertTrue(app.buttons["停止录制"].exists)
        record.tap()
        XCTAssertTrue(app.buttons["camera.deck.调节"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["演示结束 · 未生成视频"].exists)
    }

    func testLandscapeDrawerAndSettingsNavigation() {
        let app = launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        assertOrientation(landscape: true, app: app)
        capture("02-landscape-home", app: app)
        app.buttons["camera.deck.调节"].tap()
        XCTAssertTrue(app.staticTexts["底色（还原）"].waitForExistence(timeout: 3))
        capture("09-landscape-color", app: app)
        app.buttons["质感"].tap()
        XCTAssertTrue(app.staticTexts["细节柔化"].exists)
        capture("11-landscape-texture", app: app)
        app.buttons["白平衡"].tap()
        XCTAssertTrue(app.switches["自动白平衡"].waitForExistence(timeout: 3))
        capture("12-landscape-whitebalance", app: app)
        app.buttons["收起面板"].tap()
        app.buttons["camera.deck.配方库"].tap()
        XCTAssertTrue(app.staticTexts["配方库"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["管理 LUT"].waitForExistence(timeout: 3))
        capture("08-landscape-library", app: app)
        app.buttons["收起面板"].tap()
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["视频格式"].waitForExistence(timeout: 3))
        capture("07-landscape-settings", app: app)
        app.buttons["返回取景"].tap()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 3))
        XCUIDevice.shared.orientation = .portrait
        assertOrientation(landscape: false, app: app)
        app.buttons["1/48"].tap()
        XCTAssertTrue(app.staticTexts["快门速度"].waitForExistence(timeout: 3))
        capture("05-portrait-exposure", app: app)
    }

    private func assertOrientation(landscape: Bool, app: XCUIApplication) {
        let predicate = NSPredicate { _, _ in
            let frame = app.windows.firstMatch.frame
            return landscape ? frame.width > frame.height : frame.height > frame.width
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed,
                       "The app must actually rotate before testing its layout.")
    }
}
