import UIKit
import XCTest
@testable import Halfstop

private func gap(_ frame: CGRect) -> CGFloat {
    max(abs(frame.midX - 0.5), abs(frame.midY - 0.5))
}

/// The coach must point the right way, and following it must bring the frame closer.
final class CoachDirectionTests: XCTestCase {
    func testPointsTowardADrawnFrameAndFollowingItClosesTheGap() throws {
        let cases: [(offset: CGPoint, expected: String)] = [
            (CGPoint(x: 0.2, y: 0), "Move your phone right"),
            (CGPoint(x: -0.2, y: 0), "Move your phone left"),
            (CGPoint(x: 0, y: 0.2), "Move your phone down"),
            (CGPoint(x: 0, y: -0.2), "Move your phone up"),
        ]
        for (offset, expected) in cases {
            let camera = VirtualCamera(scene: try Fixtures.image("market"))
            camera.setZoom(2.5)  // leaves room to pan in every direction
            let coach = CompositionCoach()
            let drawn = CGRect(x: 0.05 + offset.x, y: 0.05 + offset.y, width: 0.9, height: 0.9)
            var reading = coach.analyze(try camera.frame(), command: .custom(drawn))
            XCTAssertNotNil(reading.frame, "\(expected): the drawn frame was not accepted (\(reading.instruction))")

            reading = coach.analyze(try camera.frame(), command: nil)
            XCTAssertEqual(reading.instruction, expected)
            let start = gap(try XCTUnwrap(reading.frame, "\(expected): lost the subject on a still view"))

            for _ in 0..<12 {
                Photographer.follow(reading.instruction, camera: camera)
                reading = coach.analyze(try camera.frame(), command: nil)
                if reading.frame == nil { break }
            }
            let end = gap(try XCTUnwrap(reading.frame, "\(expected): lost the subject while panning (\(reading.instruction))"))
            XCTAssertLessThan(end, start - 0.06, "\(expected): following the guidance did not bring the frame closer")
        }
    }

    /// Switching to a longer lens used to drop a frame that grew past the view. Now the coach
    /// keeps it or finds a new one around the same subject that fits the new lens.
    func testSwitchingLensesKeepsAFrame() throws {
        for factor in [2.0, 0.5] as [CGFloat] {
            let camera = VirtualCamera(scene: try Fixtures.image("market"))
            camera.setZoom(2)
            let coach = CompositionCoach()
            let drawn = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
            var reading = coach.analyze(try camera.frame(), command: .custom(drawn))
            XCTAssertNotNil(reading.frame)
            let applied = camera.applyZoom(factor)
            reading = coach.analyze(try camera.frame(), command: .lensChanged(applied))
            let frame = try XCTUnwrap(reading.frame, "\(factor)×: the lens switch dropped the frame (\(reading.instruction))")
            let visible = frame.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            XCTAssertFalse(visible.isNull, "\(factor)×: the frame is out of view")
            XCTAssertLessThanOrEqual(frame.width, 1.3, "\(factor)×: the frame no longer fits the view")
            XCTAssertGreaterThanOrEqual(frame.width, 0.15, "\(factor)×: the frame shrank to a sliver")
            reading = coach.analyze(try camera.frame(), command: nil)
            XCTAssertNotNil(reading.frame, "\(factor)×: lost the subject right after the switch (\(reading.instruction))")
        }
    }

    func testClearingDropsTheFrame() throws {
        let camera = VirtualCamera(scene: try Fixtures.image("market"))
        let coach = CompositionCoach()
        _ = coach.analyze(try camera.frame(), command: .custom(CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)))
        let reading = coach.analyze(try camera.frame(), command: .notice(CompositionCoach.startMessage))
        XCTAssertNil(reading.frame)
        XCTAssertEqual(reading.instruction, CompositionCoach.startMessage)
    }
}

/// The whole loop on real photos: widen, scout, follow the line, zoom, lock in.
/// Results are pictures and a report, so this only fails on crashes.
final class CoachSimulationTests: XCTestCase {
    private struct Outcome {
        var photo: String
        var result: String
        var frames = 0
        var zooms = 0
        var steps = ""
    }

    func testFindAFrameOnEveryPhoto() throws {
        var outcomes: [Outcome] = []
        for name in Fixtures.names {
            outcomes.append(try simulate(name))
        }
        var report = "# Find a frame, simulated\n\n"
        report += "A pretend photographer starts at 1× on the middle of each photo, taps the sparkle, "
        report += "and follows each instruction by moving \(Int(Photographer.step * 1000) / 10)% of the view per frame.\n\n"
        report += "| Photo | Result | Frames | Zooms | What the coach said |\n| --- | --- | --- | --- | --- |\n"
        for o in outcomes {
            report += "| \(o.photo) | \(o.result) | \(o.frames) | \(o.zooms) | \(o.steps) |\n"
        }
        Artifacts.write(report, as: "coach-simulation.md")
    }

    private func simulate(_ name: String) throws -> Outcome {
        let camera = VirtualCamera(scene: try Fixtures.image(name))
        let coach = CompositionCoach()
        var said: [String] = []

        // Like the app: widen to the ultra-wide, then scout with the old framing as the baseline.
        let before = camera.zoom
        camera.setZoom(1)
        let startWindow = camera.window
        _ = coach.analyze(try camera.frame(), command: .notice("Looking for a frame"))
        var reading = coach.analyze(try camera.frame(), command: .scout(baseline: camera.zoom / before))
        said.append(reading.instruction)
        guard let suggested = reading.frame else {
            return Outcome(photo: name, result: "No frame", steps: reading.instruction)
        }
        let suggestedInScene = CGRect(x: startWindow.minX + suggested.minX * startWindow.width,
                                      y: startWindow.minY + suggested.minY * startWindow.height,
                                      width: suggested.width * startWindow.width,
                                      height: suggested.height * startWindow.height)

        var pending: [(command: CompositionCoach.Command, wait: Int)] = []
        var zooms = 0
        var result = "Timed out"
        var frames = 0
        for index in 1...400 {
            frames = index
            Photographer.follow(reading.instruction, camera: camera)
            var command: CompositionCoach.Command?
            for i in pending.indices { pending[i].wait -= 1 }
            if let i = pending.firstIndex(where: { $0.wait <= 0 }) { command = pending.remove(at: i).command }

            reading = coach.analyze(try camera.frame(), command: command)
            said.append(reading.instruction)
            if let factor = reading.zoomRequest {
                zooms += 1
                // The app reports the zoom back a few processed frames later.
                pending.append((.zoomed(camera.applyZoom(factor)), 4))
            }
            if reading.aligned { result = "Locked in"; break }
            if reading.frame == nil { result = "Lost: \(reading.instruction)"; break }
        }

        Artifacts.save(trajectory(camera, suggested: suggestedInScene, start: startWindow), as: "coach-\(name)-path")
        if let view = camera.snapshot() {
            Artifacts.save(overlay(view, reading: reading), as: "coach-\(name)-final")
        }
        return Outcome(photo: name, result: result, frames: frames, zooms: zooms, steps: Self.summarize(said))
    }

    /// "Move your phone right ×14 → Hold still to zoom in ×8 → ..."
    static func summarize(_ said: [String]) -> String {
        var runs: [(String, Int)] = []
        for line in said {
            if let last = runs.last, last.0 == line { runs[runs.count - 1].1 += 1 } else { runs.append((line, 1)) }
        }
        return runs.map { $0.1 > 1 ? "\($0.0) ×\($0.1)" : $0.0 }.joined(separator: " → ")
    }

    /// The whole photo with the starting view (gray), the suggested frame (dashed yellow),
    /// the path of the view (white), and where it ended (solid yellow).
    private func trajectory(_ camera: VirtualCamera, suggested: CGRect, start: CGRect) -> CGImage {
        let scale = 900 / CGFloat(camera.scene.width)
        let w = Int(CGFloat(camera.scene.width) * scale), h = Int(CGFloat(camera.scene.height) * scale)
        func s(_ r: CGRect) -> CGRect { CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale) }
        return Pixels.draw(width: w, height: h) { context in
            UIImage(cgImage: camera.scene).draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            context.setLineWidth(1)
            context.setStrokeColor(UIColor.white.withAlphaComponent(0.35).cgColor)
            for (i, window) in camera.path.enumerated() where i % 6 == 0 { context.stroke(s(window)) }
            context.setLineWidth(2)
            context.setStrokeColor(UIColor.lightGray.cgColor)
            context.stroke(s(start))
            context.setStrokeColor(UIColor.systemYellow.cgColor)
            context.setLineDash(phase: 0, lengths: [8, 6])
            context.stroke(s(suggested))
            context.setLineDash(phase: 0, lengths: [])
            context.setLineWidth(3)
            if let last = camera.path.last { context.stroke(s(last)) }
        }
    }

    /// The final view with the coach's frame, focus point and target drawn on it.
    private func overlay(_ view: CGImage, reading: CompositionCoach.Reading) -> CGImage {
        let w: CGFloat = 480, h: CGFloat = 640
        return Pixels.draw(width: Int(w), height: Int(h)) { context in
            UIImage(cgImage: view).draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            func r(_ n: CGRect) -> CGRect { CGRect(x: n.minX * w, y: n.minY * h, width: n.width * w, height: n.height * h) }
            if let frame = reading.frame {
                context.setStrokeColor((reading.aligned ? UIColor.systemYellow : UIColor.systemYellow.withAlphaComponent(0.55)).cgColor)
                context.setLineWidth(3)
                context.stroke(r(frame))
            }
            if let focus = reading.focus, let target = reading.target {
                context.setStrokeColor(UIColor.systemYellow.cgColor)
                context.setLineWidth(2)
                context.setLineDash(phase: 0, lengths: [5, 6])
                context.move(to: CGPoint(x: focus.x * w, y: focus.y * h))
                context.addLine(to: CGPoint(x: target.x * w, y: target.y * h))
                context.strokePath()
                context.setLineDash(phase: 0, lengths: [])
                context.setFillColor(UIColor.red.cgColor)
                context.fillEllipse(in: CGRect(x: focus.x * w - 5, y: focus.y * h - 5, width: 10, height: 10))
            }
            let text = reading.instruction as NSString
            text.draw(at: CGPoint(x: 12, y: h - 30), withAttributes: [
                .font: UIFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: UIColor.systemYellow,
            ])
        }
    }
}
