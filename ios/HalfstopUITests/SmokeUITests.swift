import XCTest

final class SmokeUITests: XCTestCase {
    func testLaunchShowsTheCameraScreen() throws {
        let app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Permission") { alert in
            for label in ["Allow", "OK", "Allow While Using App"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
        app.launch()
        app.tap()  // lets the interruption monitor handle any permission alert
        XCTAssertTrue(app.buttons["Take photo"].waitForExistence(timeout: 20))
        sleep(2)
        save(app, "smoke-launch")
    }

    private func save(_ app: XCUIApplication, _ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["ARTIFACTS_DIR"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: url)
        }
    }
}
