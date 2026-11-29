import XCTest
@testable import Halfstop

/// Aspect crops and the mapping between camera frames and the screen.
final class GeometryTests: XCTestCase {
    private let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    func testEachAspectKeepsItsShapeInsideTheSensor() {
        for aspect in PhotoAspect.allCases {
            let home = aspect.home
            // Normalized width and height are fractions of a 3:4 sensor.
            let shape = (home.width * 3) / (home.height * 4)
            XCTAssertEqual(shape, aspect.ratio, accuracy: 0.0001, aspect.rawValue)
            XCTAssertTrue(unit.contains(home.insetBy(dx: 0.0001, dy: 0.0001)), aspect.rawValue)
            XCTAssertEqual(home.midX, 0.5, accuracy: 0.0001, aspect.rawValue)
            XCTAssertEqual(home.midY, 0.5, accuracy: 0.0001, aspect.rawValue)
            XCTAssertEqual(max(home.width, home.height), 1, accuracy: 0.0001, "\(aspect.rawValue) should use the full sensor on one side")
        }
        XCTAssertEqual(PhotoAspect.threeFour.home, unit)
    }

    func testFillMappingRoundTrips() {
        let mapping = FillMapping(view: CGSize(width: 390, height: 520), frame: CGSize(width: 1080, height: 1440))
        for point in [CGPoint(x: 0, y: 0), CGPoint(x: 0.25, y: 0.8), CGPoint(x: 1, y: 1)] {
            let back = mapping.normalized(mapping.point(point))
            XCTAssertEqual(back.x, point.x, accuracy: 0.0001)
            XCTAssertEqual(back.y, point.y, accuracy: 0.0001)
        }
        // Same shape as the view: the whole frame fills the view exactly.
        let full = mapping.rect(unit)
        XCTAssertEqual(full.minX, 0, accuracy: 0.01)
        XCTAssertEqual(full.minY, 0, accuracy: 0.01)
        XCTAssertEqual(full.width, 390, accuracy: 0.01)
        XCTAssertEqual(full.height, 520, accuracy: 0.01)
    }

    func testFillMappingCropsLikeAspectFill() {
        // A 9:16 frame in a 3:4 view overflows top and bottom by the same amount.
        let mapping = FillMapping(view: CGSize(width: 300, height: 400), frame: CGSize(width: 900, height: 1600))
        let full = mapping.rect(unit)
        XCTAssertEqual(full.width, 300, accuracy: 0.01)
        XCTAssertGreaterThan(full.height, 400)
        XCTAssertEqual(full.midY, 200, accuracy: 0.01)
        XCTAssertEqual(mapping.point(CGPoint(x: 0.5, y: 0.5)).y, 200, accuracy: 0.01)
    }

    func testFramesAreFlippedForVision() {
        let box = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        let flipped = SceneMap.flipped(box)
        XCTAssertEqual(flipped.minY, 0.4, accuracy: 0.0001)
        XCTAssertEqual(SceneMap.flipped(flipped).minY, box.minY, accuracy: 0.0001)
    }
}

/// The pan, zoom and lock-in rules, driven with plain rectangles.
final class GuidanceTests: XCTestCase {
    private let home = CGRect(x: 0, y: 0, width: 1, height: 1)

    private func frame(dx: CGFloat = 0, dy: CGFloat = 0, size: CGFloat = 1) -> CGRect {
        CGRect(x: 0.5 + dx - size / 2, y: 0.5 + dy - size / 2, width: size, height: size)
    }

    func testPointsTowardTheFrame() {
        var guidance = Guidance()
        XCTAssertEqual(guidance.update(frame: frame(dx: 0.2), home: home).message, "Move your phone right")
        XCTAssertEqual(guidance.update(frame: frame(dx: -0.2), home: home).message, "Move your phone left")
        XCTAssertEqual(guidance.update(frame: frame(dy: 0.2), home: home).message, "Move your phone down")
        XCTAssertEqual(guidance.update(frame: frame(dy: -0.2), home: home).message, "Move your phone up")
        // The larger offset wins.
        XCTAssertEqual(guidance.update(frame: frame(dx: 0.1, dy: -0.2), home: home).message, "Move your phone up")
    }

    func testLocksInAfterFiveSteadyFramesAndHolds() {
        var guidance = Guidance()
        for _ in 0..<4 {
            XCTAssertNotEqual(guidance.update(frame: frame(dx: 0.02), home: home).message, "Locked in. Take it")
        }
        XCTAssertEqual(guidance.update(frame: frame(dx: 0.02), home: home).message, "Locked in. Take it")
        XCTAssertTrue(guidance.isAligned)
        // A small wobble inside the exit threshold keeps the lock.
        _ = guidance.update(frame: frame(dx: 0.06), home: home)
        XCTAssertTrue(guidance.isAligned)
        // Past it, the lock lets go.
        _ = guidance.update(frame: frame(dx: 0.09), home: home)
        XCTAssertFalse(guidance.isAligned)
    }

    func testAShakyFrameResetsTheLockCount() {
        var guidance = Guidance()
        for _ in 0..<4 { _ = guidance.update(frame: frame(), home: home) }
        _ = guidance.update(frame: frame(dx: 0.2), home: home)
        for _ in 0..<4 { _ = guidance.update(frame: frame(), home: home) }
        XCTAssertFalse(guidance.isAligned)
        _ = guidance.update(frame: frame(), home: home)
        XCTAssertTrue(guidance.isAligned)
    }

    func testAsksToZoomAfterHoldingStill() {
        var guidance = Guidance()
        // Centered but half the size of the view: zoom in by 2.
        var step = Guidance.Step(message: "")
        for _ in 0..<7 {
            step = guidance.update(frame: frame(size: 0.5), home: home)
            XCTAssertEqual(step.message, "Hold still to zoom in")
            XCTAssertNil(step.zoom)
        }
        step = guidance.update(frame: frame(size: 0.5), home: home)
        XCTAssertEqual(step.message, "Zooming in")
        XCTAssertEqual(try XCTUnwrap(step.zoom), 2, accuracy: 0.0001)
        XCTAssertTrue(guidance.requestedZoom)

        var out = Guidance()
        for _ in 0..<7 { _ = out.update(frame: frame(size: 1.3), home: home) }
        step = out.update(frame: frame(size: 1.3), home: home)
        XCTAssertEqual(step.message, "Zooming out")
        XCTAssertEqual(try XCTUnwrap(step.zoom), 1 / 1.3, accuracy: 0.0001)
    }

    func testANearDiagonalOffsetDoesNotFlipDirections() {
        var guidance = Guidance()
        XCTAssertEqual(guidance.update(frame: frame(dx: 0.2, dy: 0.18), home: home).message, "Move your phone right")
        // The vertical offset edges ahead, but not by enough to switch the instruction.
        XCTAssertEqual(guidance.update(frame: frame(dx: 0.18, dy: 0.2), home: home).message, "Move your phone right")
        // Clearly vertical now.
        XCTAssertEqual(guidance.update(frame: frame(dx: 0.1, dy: 0.2), home: home).message, "Move your phone down")
    }

    func testAWobbleWhileHoldingStillKeepsCountingTowardTheZoom() {
        var guidance = Guidance()
        for _ in 0..<3 { _ = guidance.update(frame: frame(size: 0.5), home: home) }
        // A 0.07 drift would start a pan from scratch, but not once the hold has begun.
        XCTAssertEqual(guidance.update(frame: frame(dx: 0.07, size: 0.5), home: home).message, "Hold still to zoom in")
        XCTAssertEqual(guidance.update(frame: frame(dx: 0.12, size: 0.5), home: home).message, "Move your phone right")
    }

    func testPansBeforeZooming() {
        var guidance = Guidance()
        for _ in 0..<20 {
            let step = guidance.update(frame: frame(dx: 0.15, size: 0.5), home: home)
            XCTAssertEqual(step.message, "Move your phone right")
            XCTAssertNil(step.zoom)
        }
    }

    func testAtTheZoomLimitItAsksYouToMove() {
        var guidance = Guidance()
        guidance.zoomLimited = true
        XCTAssertEqual(guidance.update(frame: frame(size: 0.5), home: home).message, "Step closer")
        XCTAssertEqual(guidance.update(frame: frame(size: 1.4), home: home).message, "Step back")
    }

    func testWorksInsideANarrowerAspect() {
        // At 9:16 the photo is a centered strip of the sensor.
        let strip = PhotoAspect.nineSixteen.home
        var guidance = Guidance()
        let right = CGRect(x: strip.minX + 0.2, y: strip.minY, width: strip.width, height: strip.height)
        XCTAssertEqual(guidance.update(frame: right, home: strip).message, "Move your phone right")
        for _ in 0..<5 { _ = guidance.update(frame: strip, home: strip) }
        XCTAssertTrue(guidance.isAligned)
    }
}
