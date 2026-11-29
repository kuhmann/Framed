import UIKit
import XCTest
@testable import Halfstop

/// Hard rules for the frame finder, checked on a synthetic scene with a known subject.
final class FrameFinderTests: XCTestCase {
    private let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    private func scene(discAt center: CGPoint) throws -> (SceneMap, CGImage) {
        let image = Pixels.disc(at: center)
        let buffer = try Pixels.buffer(from: image, width: 600, height: 800)
        return (try XCTUnwrap(SceneMap(pixelBuffer: buffer), "Vision could not read the scene"), image)
    }

    func testFindsTheDiscAsTheSubject() throws {
        try XCTSkipIf(Saliency.isPlaceholder, "This simulator's saliency model ignores the image. Check subjects on a phone.")
        let center = CGPoint(x: 0.3, y: 0.4)
        let (map, _) = try scene(discAt: center)
        let subject = Subject.primary(in: map)
        XCTAssertTrue(subject.box.insetBy(dx: -0.03, dy: -0.03).contains(center), "Subject \(subject.box) misses the disc at \(center)")
        XCTAssertFalse(subject.isPerson)
        // The disc spans about 0.16 by 0.12 of the frame. A subject box many times bigger means it latched onto the background.
        XCTAssertLessThan(subject.box.width * subject.box.height, 0.12)
    }

    func testFrameKeepsTheHomeShapeAndHoldsTheSubject() throws {
        for aspect in PhotoAspect.allCases {
            for baseline in [1.0, 0.5] as [CGFloat] {
                let (map, _) = try scene(discAt: CGPoint(x: 0.35, y: 0.45))
                var subject = Subject.primary(in: map)
                subject.box = subject.box.intersection(full)
                let home = aspect.home
                let result = FrameFinder.best(for: subject, in: map, home: home, baseline: baseline)
                let label = "\(aspect.rawValue) at baseline \(baseline)"

                XCTAssertEqual(result.frame.width / result.frame.height, home.width / home.height, accuracy: 0.001, label)
                XCTAssertGreaterThanOrEqual(result.frame.minX, -0.1501, label)
                XCTAssertGreaterThanOrEqual(result.frame.minY, -0.1501, label)
                XCTAssertLessThanOrEqual(result.frame.maxX, 1.1501, label)
                XCTAssertLessThanOrEqual(result.frame.maxY, 1.1501, label)
                if result.improvesOnCurrent {
                    XCTAssertTrue(result.frame.contains(subject.box), "\(label): frame \(result.frame) cuts the subject \(subject.box)")
                }
                XCTAssertTrue((0...1).contains(result.placement.x) && (0...1).contains(result.placement.y),
                              "\(label): the subject's focus point lands outside the frame")
            }
        }
    }

    func testPlacesASmallSubjectOnAThirdsPoint() throws {
        // A centered photo of a small disc is the textbook case for moving it to a third.
        let (map, _) = try scene(discAt: CGPoint(x: 0.5, y: 0.5))
        let subject = Subject.primary(in: map)
        let result = FrameFinder.best(for: subject, in: map, home: full, baseline: 1)
        let anchors = [CGPoint(x: 1.0 / 3, y: 1.0 / 3), CGPoint(x: 2.0 / 3, y: 1.0 / 3),
                       CGPoint(x: 1.0 / 3, y: 2.0 / 3), CGPoint(x: 2.0 / 3, y: 2.0 / 3),
                       CGPoint(x: 0.5, y: 0.5)]
        let distance = anchors.map { hypot($0.x - result.placement.x, $0.y - result.placement.y) }.min() ?? 1
        XCTAssertLessThan(distance, 0.12, "Focus lands at \(result.placement), far from any thirds point")
    }

    func testWideningLetsTheFrameZoomIn() throws {
        // After widening to survey, the photographer's own framing is half the view. A good frame
        // for a small subject should not grow back past the full wide view.
        let (map, _) = try scene(discAt: CGPoint(x: 0.5, y: 0.5))
        let subject = Subject.primary(in: map)
        let result = FrameFinder.best(for: subject, in: map, home: full, baseline: 0.5)
        XCTAssertLessThan(result.frame.width, 0.95)
    }

    func testTapPicksWhatIsUnderTheFinger() throws {
        let (map, _) = try scene(discAt: CGPoint(x: 0.7, y: 0.3))
        let tapped = Subject.at(CGPoint(x: 0.7, y: 0.3), in: map)
        XCTAssertTrue(tapped.box.contains(CGPoint(x: 0.7, y: 0.3)))
        // Tapping empty background still gives a usable box around the finger.
        let empty = Subject.at(CGPoint(x: 0.2, y: 0.85), in: map)
        XCTAssertTrue(empty.box.contains(CGPoint(x: 0.2, y: 0.85)))
        XCTAssertGreaterThan(empty.box.width, 0.05)
    }
}

/// Runs the real photos through the frame finder and saves each result for a person to judge.
/// Only basic rules fail the test. The pictures and the report are the real output.
final class FrameFinderQualityTests: XCTestCase {
    func testRealPhotos() throws {
        var report = "# Frame finder on test photos\n\n"
        report += "| Photo | Survey | Objects | Faces | Person | Subject | Frame | Focus at | Moved | ms |\n"
        report += "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |\n"
        for name in Fixtures.names {
            let photo = Fixtures.portraitCrop(try Fixtures.image(name))
            let buffer = try Pixels.buffer(from: photo, width: 720, height: 960)
            let map = try XCTUnwrap(SceneMap(pixelBuffer: buffer), "\(name): Vision could not read the scene")
            var subject = Subject.primary(in: map)
            let clipped = subject.box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            if !clipped.isNull { subject.box = clipped }
            for baseline in [1.0, 0.5] as [CGFloat] {
                let start = Date()
                let result = FrameFinder.best(for: subject, in: map, home: PhotoAspect.threeFour.home, baseline: baseline)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                if result.improvesOnCurrent {
                    XCTAssertTrue(result.frame.contains(subject.box), "\(name): the frame cuts the subject")
                }
                let survey = baseline < 1 ? "wide" : "as framed"
                report += "| \(name) | \(survey) | \(map.objects.count) | \(map.faces.count) | \(subject.isPerson ? "yes" : "no") "
                report += "| \(Self.text(subject.box)) | \(Self.text(result.frame)) "
                report += "| \(String(format: "%.2f, %.2f", result.placement.x, result.placement.y)) "
                report += "| \(result.improvesOnCurrent ? "yes" : "no") | \(ms) |\n"
                let picture = Self.annotate(photo, map: map, subject: subject, result: result, baseline: baseline)
                Artifacts.save(picture, as: "frame-\(name)-\(baseline < 1 ? "wide" : "framed")")
            }
        }
        report += "\nIn the pictures: yellow is the suggested frame with its thirds, red is the focus point, "
        report += "white is the subject, cyan boxes are objects Vision found, green boxes are faces, "
        report += "and the dashed gray box is the photographer's own framing.\n"
        Artifacts.write(report, as: "frame-finder.md")
    }

    static func text(_ r: CGRect) -> String {
        String(format: "%.2f %.2f %.2f×%.2f", r.minX, r.minY, r.width, r.height)
    }

    /// The photo with everything the finder saw and chose drawn on top, with room around it
    /// for frames that reach past the view.
    static func annotate(_ photo: CGImage, map: SceneMap, subject: Subject,
                         result: FrameFinder.Result, baseline: CGFloat) -> CGImage {
        let w: CGFloat = 480, h: CGFloat = 640, pad: CGFloat = 80
        return Pixels.draw(width: Int(w + pad * 2), height: Int(h + pad * 2)) { context in
            context.setFillColor(UIColor(white: 0.12, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: w + pad * 2, height: h + pad * 2))
            UIImage(cgImage: photo).draw(in: CGRect(x: pad, y: pad, width: w, height: h))
            func box(_ r: CGRect) -> CGRect { CGRect(x: pad + r.minX * w, y: pad + r.minY * h, width: r.width * w, height: r.height * h) }

            context.setLineWidth(1.5)
            context.setStrokeColor(UIColor.cyan.cgColor)
            map.objects.forEach { context.stroke(box($0)) }
            context.setStrokeColor(UIColor.green.cgColor)
            map.faces.forEach { context.stroke(box($0)) }
            context.setLineWidth(2)
            context.setStrokeColor(UIColor.white.cgColor)
            context.stroke(box(subject.box))

            let b = min(1, max(0.2, baseline))
            let own = CGRect(x: 0.5 - b / 2, y: 0.5 - b / 2, width: b, height: b)
            context.setStrokeColor(UIColor.lightGray.cgColor)
            context.setLineDash(phase: 0, lengths: [6, 5])
            context.stroke(box(own))
            context.setLineDash(phase: 0, lengths: [])

            let frame = box(result.frame)
            context.setStrokeColor(UIColor.systemYellow.cgColor)
            context.setLineWidth(3)
            context.stroke(frame)
            context.setLineWidth(1)
            for i in 1...2 {
                let x = frame.minX + frame.width * CGFloat(i) / 3
                let y = frame.minY + frame.height * CGFloat(i) / 3
                context.move(to: CGPoint(x: x, y: frame.minY)); context.addLine(to: CGPoint(x: x, y: frame.maxY))
                context.move(to: CGPoint(x: frame.minX, y: y)); context.addLine(to: CGPoint(x: frame.maxX, y: y))
            }
            context.strokePath()

            let focus = subject.focusPoint
            context.setFillColor(UIColor.red.cgColor)
            context.fillEllipse(in: CGRect(x: pad + focus.x * w - 5, y: pad + focus.y * h - 5, width: 10, height: 10))
        }
    }
}
