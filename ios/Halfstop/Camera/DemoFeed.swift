#if DEBUG
import CoreVideo
import UIKit

/// A stand-in camera for simulator tests: a still photo seen through a 3:4 window that zooms.
/// Launch with `-demoCamera` to use it. It only exists in debug builds, so it never ships.
final class DemoFeed {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-demoCamera") }

    /// Zoom 1 is the widest lens and the main camera sits at 2, like a phone with an ultra-wide.
    let mainZoom: CGFloat = 2
    let maxZoom: CGFloat = 12
    let outputSize = CGSize(width: 720, height: 960)

    private let scene: CGImage
    private let lock = NSLock()
    private var currentZoom: CGFloat = 2
    private var timer: DispatchSourceTimer?

    /// Uses the photo at `HALFSTOP_DEMO_SCENE` when it can be read, otherwise the bundled sample.
    init?() {
        let path = ProcessInfo.processInfo.environment["HALFSTOP_DEMO_SCENE"]
        guard let image = (path.flatMap { UIImage(contentsOfFile: $0) } ?? UIImage(named: "Sample"))?.cgImage else { return nil }
        scene = image
    }

    var zoom: CGFloat {
        lock.lock()
        defer { lock.unlock() }
        return currentZoom
    }

    func setZoom(_ value: CGFloat) {
        lock.lock()
        currentZoom = min(maxZoom, max(1, value))
        lock.unlock()
    }

    /// The part of the photo in view, in photo pixels.
    private var window: CGRect {
        let w = CGFloat(scene.width), h = CGFloat(scene.height)
        let widest = w / h > 0.75 ? CGSize(width: h * 0.75, height: h) : CGSize(width: w, height: w / 0.75)
        let size = CGSize(width: widest.width / zoom, height: widest.height / zoom)
        return CGRect(x: (w - size.width) / 2, y: (h - size.height) / 2, width: size.width, height: size.height).integral
    }

    /// Sends about 15 frames a second on `queue`: the analysis buffer and the same frame as an image.
    func start(on queue: DispatchQueue, frame: @escaping (CVPixelBuffer, CGImage) -> Void) {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(66))
        timer.setEventHandler { [weak self] in
            guard let self = self, let rendered = self.render() else { return }
            frame(rendered.buffer, rendered.image)
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    /// The current view at full photo resolution, as the "photo" a capture returns.
    func snapshot() -> CGImage? { scene.cropping(to: window) }

    private func render() -> (buffer: CVPixelBuffer, image: CGImage)? {
        guard let crop = scene.cropping(to: window) else { return nil }
        let width = Int(outputSize.width), height = Int(outputSize.height)
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
        ]
        var created: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &created) == kCVReturnSuccess,
              let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { return nil }
        return (buffer, image)
    }
}
#endif
