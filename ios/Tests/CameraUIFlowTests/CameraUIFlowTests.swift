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
        let attachment = XCTAttachment(screenshot: app.screenshot())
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
        let alert = app.alerts["保存配方"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        let name = alert.textFields.firstMatch
        name.tap()
        if let current = name.value as? String {
            name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        name.typeText("UI Test Recipe")
        alert.buttons["保存"].tap()
        app.buttons["收起面板"].tap()
        app.buttons["camera.deck.配方库"].tap()
        let recipe = app.staticTexts["UI Test Recipe"]
        if !recipe.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(recipe.waitForExistence(timeout: 3))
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
        capture("02-landscape-home", app: app)
        app.buttons["camera.deck.调节"].tap()
        XCTAssertTrue(app.staticTexts["BASE / 基础"].waitForExistence(timeout: 3))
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
        capture("08-landscape-library", app: app)
        app.buttons["收起面板"].tap()
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["视频格式"].waitForExistence(timeout: 3))
        capture("07-landscape-settings", app: app)
        app.buttons["返回取景"].tap()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 3))
        XCUIDevice.shared.orientation = .portrait
        app.buttons["1/48"].tap()
        XCTAssertTrue(app.staticTexts["快门速度"].waitForExistence(timeout: 3))
        capture("05-portrait-exposure", app: app)
    }
}
