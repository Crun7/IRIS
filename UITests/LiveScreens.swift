import XCTest

/// Live screens in both languages, for review and the README.
@MainActor
final class LiveScreens: XCTestCase {
    private func shoot(_ app: XCUIApplication, _ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let pic = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        pic.name = name
        pic.lifetime = .keepAlways
        add(pic)
    }

    private func run(_ language: [String], prefix: String) {
        let app = XCUIApplication()
        app.launchArguments = language
        app.launch()
        let entry = app.buttons["openLive"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        shoot(app, prefix + "home")
        entry.tap()
        XCTAssertTrue(app.buttons["startLive"].waitForExistence(timeout: 5))
        shoot(app, prefix + "liveSetup")
        app.buttons["liveConnection"].tap()
        XCTAssertTrue(app.buttons["saveLiveConnection"].waitForExistence(timeout: 5))
        shoot(app, prefix + "liveConnection")
        app.terminate()
        app.launchArguments = language + ["--live-demo"]
        app.launch()
        XCTAssertTrue(app.buttons["endLive"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 3)
        shoot(app, prefix + "liveCall")
        app.buttons["endLive"].tap()
        XCTAssertTrue(app.buttons["startLive"].waitForExistence(timeout: 8))
    }

    func testLiveScreensChinese() {
        run(["-AppleLanguages", "(zh-Hans,en)", "-AppleLocale", "zh_CN", "-iris.interfaceLanguage", "zh-Hans"], prefix: "zh")
    }
    func testLiveScreensEnglish() {
        run(["-AppleLanguages", "(en,zh-Hans)", "-AppleLocale", "en_GB", "-iris.interfaceLanguage", "en"], prefix: "en")
    }
}
