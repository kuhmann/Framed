import CoreVideo
import UIKit
import XCTest
@testable import Halfstop

/// A pretend phone camera looking at a large photo. Panning slides a 3:4 window across the photo
/// and zooming shrinks it, so the coach sees what it would see as someone moves the phone.
final class VirtualCamera {
    let scene: CGImage
    let outputSize = (width: 480, height: 640)
    /// 1 is the widest lens. The main camera sits at 2, like a phone with an ultra-wide.
    private(set) var zoom: CGFloat = 2
    let maxZoom: CGFloat = 12
    /// Window center in scene pixels.
    private(set) var center: CGPoint
    /// Window centers over time, for the trajectory picture.
    private(set) var path: [CGRect] = []

    init(scene: CGImage) {
        self.scene = scene
        center = CGPoint(x: CGFloat(scene.width) / 2, y: CGFloat(scene.height) / 2)
    }

    /// The window at zoom 1. It covers 60% of the largest 3:4 rectangle that fits the photo, so
    /// there is scene left to pan into on every side, as there is in the real world.
    private var widest: CGSize {
        let w = CGFloat(scene.width), h = CGFloat(scene.height)
        let fit = w / h > 0.75 ? CGSize(width: h * 0.75, height: h) : CGSize(width: w, height: w / 0.75)
        return CGSize(width: fit.width * 0.6, height: fit.height * 0.6)
    }

    var window: CGRect {
        let size = CGSize(width: widest.width / zoom, height: widest.height / zoom)
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    /// Moves the phone by a fraction of the current view. Positive x is right, positive y is down.
    /// Returns false when the edge of the photo stops the move.
    @discardableResult
    func pan(dx: CGFloat, dy: CGFloat) -> Bool {
        let before = center
        center.x += dx * window.width
        center.y += dy * window.height
        clamp()
        return before != center
    }

    /// Zooms by a factor around the view's center and returns the factor that actually happened.
    func applyZoom(_ factor: CGFloat) -> CGFloat {
        let before = zoom
        zoom = min(maxZoom, max(1, zoom * factor))
        clamp()
        return zoom / before
    }

    func setZoom(_ value: CGFloat) {
        zoom = min(maxZoom, max(1, value))
        clamp()
    }

    private func clamp() {
        let half = CGSize(width: window.width / 2, height: window.height / 2)
        center.x = min(CGFloat(scene.width) - half.width, max(half.width, center.x))
        center.y = min(CGFloat(scene.height) - half.height, max(half.height, center.y))
    }

    /// The current view as an upright BGRA frame, like the app's analysis frames.
    func frame() throws -> CVPixelBuffer {
        path.append(window)
        let crop = try XCTUnwrap(scene.cropping(to: window.integral))
        return try Pixels.buffer(from: crop, width: outputSize.width, height: outputSize.height)
    }

    /// The current view as an image, for pictures.
    func snapshot() -> CGImage? { scene.cropping(to: window.integral) }
}

/// Plays the photographer: does what the coach says, a little at a time.
enum Photographer {
    /// How far one frame of movement shifts the view.
    static let step: CGFloat = 0.012

    static func follow(_ instruction: String, camera: VirtualCamera) {
        switch instruction {
        case "Move your phone right": camera.pan(dx: step, dy: 0)
        case "Move your phone left": camera.pan(dx: -step, dy: 0)
        case "Move your phone down": camera.pan(dx: 0, dy: step)
        case "Move your phone up": camera.pan(dx: 0, dy: -step)
        default: break  // hold still
        }
    }
}
