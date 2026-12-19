import XCTest

/// Device-only: runs the offline Live self-test, then locks the phone the way
/// a wearer would before pocketing it. The app writes its own log; read it
/// with devicectl afterwards. Skipped unless TEST_RUNNER_IRIS_LOCK_TEST=1.
final class LockSelfTest: XCTestCase {
    @MainActor
    func testLivePipelineKeepsRunningWhileLocked() throws {
        guard ProcessInfo.processInfo.environment["IRIS_LOCK_TEST"] == "1" else { throw XCTSkip("Real-device lock test only") }
        let app = XCUIApplication()
        app.launchArguments = ["--live-selftest", "--live-selftest-seconds=150"]
        app.launch()
        Thread.sleep(forTimeInterval: 20)
        // Private test-only API that presses the side button.
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Thread.sleep(forTimeInterval: 125)
    }
}
