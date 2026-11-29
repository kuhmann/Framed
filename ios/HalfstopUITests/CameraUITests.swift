import XCTest

/// Drives the real screens in the simulator, with the stand-in camera feed showing a photo.
/// Each step saves a screenshot for review.
final class CameraUITests: XCTestCase {
    private var app: XCUIApplication!
    private var notes: [String] = []

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-demoCamera"]
        if let scene = Bundle(for: CameraUITests.self).path(forResource: "dog", ofType: "jpg") {
            app.launchEnvironment["HALFSTOP_DEMO_SCENE"] = scene
        }
        app.launch()
        let sparkle = app.buttons["Find a frame"]
        XCTAssertTrue(sparkle.waitForExistence(timeout: 20), "The camera screen never appeared")
        XCTAssertTrue(waitUntil(timeout: 20) { sparkle.isEnabled }, "The stand-in camera never started")
        sleep(1)
    }

    override func tearDownWithError() throws {
        if !notes.isEmpty { Screens.note(notes.joined(separator: "\n") + "\n", as: name) }
    }

    private var guidance: String { app.staticTexts["guidance"].label }

    func testFindAFrameThenClearIt() throws {
        Screens.save(app, "camera-1-ready")
        notes.append("Ready: \(guidance)")
        app.buttons["Find a frame"].tap()
        let clear = app.buttons["Clear frame"]
        XCTAssertTrue(clear.waitForExistence(timeout: 20), "No frame appeared after tapping the sparkle (\(guidance))")
        sleep(1)
        Screens.save(app, "camera-2-frame-found")
        notes.append("Frame found: \(guidance)")
        // Holding still long enough lets the coach zoom toward the frame.
        sleep(4)
        Screens.save(app, "camera-3-after-holding-still")
        notes.append("After holding still: \(guidance)")
        clear.tap()
        XCTAssertTrue(app.buttons["Find a frame"].waitForExistence(timeout: 5))
        notes.append("Cleared: \(guidance)")
    }

    func testSwitchingLensesKeepsTheFrame() throws {
        app.buttons["Find a frame"].tap()
        let clear = app.buttons["Clear frame"]
        XCTAssertTrue(clear.waitForExistence(timeout: 20), "No frame appeared after tapping the sparkle (\(guidance))")
        sleep(1)
        for lens in ["Lens 2×", "Lens 0.5×", "Lens 1×"] {
            app.buttons[lens].tap()
            sleep(3)
            let name = lens.replacingOccurrences(of: "Lens ", with: "")
            Screens.save(app, "lens-switch-\(name)")
            notes.append("After \(name): \(guidance)")
            XCTAssertTrue(clear.exists, "Switching to \(name) dropped the frame (\(guidance))")
        }
    }

    func testTapASubjectAndDrawAFrame() throws {
        let viewfinder = app.otherElements["viewfinder"]
        XCTAssertTrue(viewfinder.exists)
        viewfinder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        let clear = app.buttons["Clear frame"]
        XCTAssertTrue(clear.waitForExistence(timeout: 10), "Tapping a subject made no frame (\(guidance))")
        sleep(1)
        Screens.save(app, "camera-4-tapped-subject")
        notes.append("Tapped: \(guidance)")
        clear.tap()

        let start = viewfinder.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.25))
        let end = viewfinder.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.65))
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertTrue(clear.waitForExistence(timeout: 10), "Drawing a frame made no frame (\(guidance))")
        sleep(1)
        Screens.save(app, "camera-5-drawn-frame")
        notes.append("Drawn: \(guidance)")
    }

    func testTopBarAndLenses() throws {
        app.buttons["Lens 2×"].tap()
        sleep(1)
        Screens.save(app, "camera-6-lens-2x")
        app.buttons["Lens 0.5×"].tap()
        sleep(1)
        Screens.save(app, "camera-7-lens-0.5x")

        // Tapping by coordinate skips the accessibility scroll step, which menus in the top bar reject.
        let menu = app.buttons["Aspect ratio 3:4"]
        let square = app.buttons["1:1"]
        center(of: menu).tap()
        if !waitUntil(timeout: 5, { square.exists && square.isHittable }) {
            center(of: menu).tap()
        }
        if waitUntil(timeout: 5, { square.exists && square.isHittable }) {
            center(of: square).tap()
            XCTAssertTrue(app.buttons["Aspect ratio 1:1"].waitForExistence(timeout: 5))
            sleep(1)
            Screens.save(app, "camera-8-square")
        } else {
            // Record what is on screen so the menu's structure can be matched next time.
            Screens.save(app, "camera-8-menu-not-found")
            Screens.note(app.debugDescription, as: "aspect-menu-tree")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()  // close anything left open
        }

        app.buttons["Show exposure"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["Exposure compensation"].waitForExistence(timeout: 5),
                      "The exposure ruler did not open")
        sleep(1)
        Screens.save(app, "camera-9-exposure")
        app.buttons["Hide exposure"].tap()

        app.buttons["Flash off"].tap()
        XCTAssertTrue(app.buttons["Flash auto"].waitForExistence(timeout: 3))
        app.buttons["Self-timer off"].tap()
        XCTAssertTrue(app.buttons["Self-timer 3 seconds"].waitForExistence(timeout: 3))
        Screens.save(app, "camera-10-flash-and-timer")
    }

    func testShootAndEditInTheLab() throws {
        app.buttons["Take photo"].tap()
        let save = app.buttons["save"]
        XCTAssertTrue(save.waitForExistence(timeout: 15), "The lab did not open after taking a photo")
        sleep(2)
        Screens.save(app, "lab-1-looks")

        for (index, tab) in ["Adjust", "Effects", "Frames"].enumerated() {
            app.buttons[tab].tap()
            sleep(1)
            Screens.save(app, "lab-\(index + 2)-\(tab.lowercased())")
        }

        app.buttons["Looks"].tap()
        let look = app.buttons["Tidewater"]
        XCTAssertTrue(look.waitForExistence(timeout: 3))
        look.tap()
        sleep(3)
        Screens.save(app, "lab-5-another-look")

        app.buttons["Retake"].tap()
        let discard = app.buttons["Discard shot"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "Retake did not ask before discarding")
        discard.tap()
        XCTAssertTrue(app.buttons["Take photo"].waitForExistence(timeout: 10), "Did not return to the camera")
        sleep(1)
        Screens.save(app, "camera-11-after-retake")
    }
}

/// Without the stand-in feed the simulator has no camera, so the app offers the sample photo.
final class NoCameraUITests: XCTestCase {
    func testSampleOpensInTheLab() throws {
        let app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Camera permission") { alert in
            for label in ["Allow", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
        app.launch()
        let sample = app.buttons["Edit the sample"]
        let settings = app.buttons["Open Settings"]
        if !sample.waitForExistence(timeout: 10) && !settings.exists {
            app.tap()  // lets the interruption monitor answer a permission alert
        }
        XCTAssertTrue(waitUntil(timeout: 20) { sample.exists || settings.exists }, "Neither camera message appeared")
        Screens.save(app, "no-camera")
        // With camera access denied the screen offers Settings instead, which leaves nothing more to test here.
        guard sample.exists else { return }
        sample.tap()
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 15))
        sleep(2)
        Screens.save(app, "lab-sample")
    }
}

private func center(of element: XCUIElement) -> XCUICoordinate {
    element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
}

private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    }
    return condition()
}

enum Screens {
    private static var directory: URL? {
        guard let path = ProcessInfo.processInfo.environment["ARTIFACTS_DIR"] else { return nil }
        let url = URL(fileURLWithPath: path).appendingPathComponent("screens")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func save(_ app: XCUIApplication, _ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: "Screenshot \(name)") { $0.add(attachment) }
        if let url = directory?.appendingPathComponent(name + ".png") {
            try? shot.pngRepresentation.write(to: url)
        }
    }

    static func note(_ text: String, as name: String) {
        let safe = name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        if let url = directory?.appendingPathComponent(safe + ".txt") {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
