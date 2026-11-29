import CoreImage
import CoreVideo
import Vision
import UIKit
import XCTest
@testable import Halfstop

/// Where tests leave images and reports for review. CI sets `TEST_RUNNER_ARTIFACTS_DIR`,
/// which reaches the test process as `ARTIFACTS_DIR`.
enum Artifacts {
    static let directory: URL = {
        let fallback = FileManager.default.temporaryDirectory.appendingPathComponent("halfstop-artifacts")
        let url = ProcessInfo.processInfo.environment["ARTIFACTS_DIR"].map { URL(fileURLWithPath: $0) } ?? fallback
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func save(_ image: CGImage, as name: String) {
        guard let data = UIImage(cgImage: image).pngData() else { return }
        try? data.write(to: directory.appendingPathComponent(name + ".png"))
        let attachment = XCTAttachment(image: UIImage(cgImage: image))
        attachment.name = name
        attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: "Saved \(name)") { $0.add(attachment) }
    }

    static func write(_ text: String, as name: String) {
        try? text.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
}

private final class BundleToken {}

enum Fixtures {
    /// The CC0 photos in Fixtures/. See CREDITS.md there.
    static let names = ["portrait", "dog", "coffee", "market", "landscape", "walkers"]

    static func image(_ name: String) throws -> CGImage {
        let bundle = Bundle(for: BundleToken.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "jpg"), "Missing fixture \(name).jpg")
        let image = try XCTUnwrap(UIImage(contentsOfFile: url.path)?.cgImage, "Could not decode \(name).jpg")
        return image
    }

    /// The largest centered 3:4 portrait crop, the shape of the camera's analysis frames.
    static func portraitCrop(_ image: CGImage) -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let target: CGFloat = 3.0 / 4.0
        let rect: CGRect
        if w / h > target {
            let width = (h * target).rounded(.down)
            rect = CGRect(x: ((w - width) / 2).rounded(.down), y: 0, width: width, height: h)
        } else {
            let height = (w / target).rounded(.down)
            rect = CGRect(x: 0, y: ((h - height) / 2).rounded(.down), width: w, height: height)
        }
        return image.cropping(to: rect) ?? image
    }
}

enum Pixels {
    static let rgb = CGColorSpaceCreateDeviceRGB()

    /// A BGRA buffer showing `image` stretched to `width` by `height`. Row 0 is the top.
    static func buffer(from image: CGImage, width: Int, height: Int) throws -> CVPixelBuffer {
        let buffer = try makeBuffer(width: width, height: height)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = try XCTUnwrap(CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    static func makeBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        return try XCTUnwrap(buffer)
    }

    /// Draws into a new image with a top-left origin.
    static func draw(width: Int, height: Int, _ body: (CGContext) -> Void) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { body($0.cgContext) }.cgImage!
    }

    /// A flat gray scene with one saturated disc, centered at `center` (normalized, top-left origin).
    static func disc(at center: CGPoint, radius: CGFloat = 0.08, width: Int = 600, height: Int = 800) -> CGImage {
        draw(width: width, height: height) { context in
            context.setFillColor(UIColor(white: 0.55, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let r = radius * CGFloat(width)
            let c = CGPoint(x: center.x * CGFloat(width), y: center.y * CGFloat(height))
            context.setFillColor(UIColor(red: 0.95, green: 0.15, blue: 0.1, alpha: 1).cgColor)
            context.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        }
    }

    /// RGBA bytes of `image` drawn at `width` by `height`. Row 0 is the top.
    static func rgba(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return data
    }

    private static func pixelRange(_ region: CGRect, width: Int, height: Int) -> (Range<Int>, Range<Int>) {
        let x0 = max(0, Int(region.minX * CGFloat(width))), x1 = min(width, max(x0 + 1, Int(region.maxX * CGFloat(width))))
        let y0 = max(0, Int(region.minY * CGFloat(height))), y1 = min(height, max(y0 + 1, Int(region.maxY * CGFloat(height))))
        return (x0..<x1, y0..<y1)
    }

    /// Average RGB of a normalized region (top-left origin), each channel 0 to 1.
    static func average(_ image: CGImage, in region: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> (r: Double, g: Double, b: Double) {
        let w = image.width, h = image.height
        let data = rgba(image, width: w, height: h)
        let (xs, ys) = pixelRange(region, width: w, height: h)
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for y in ys {
            for x in xs {
                let i = (y * w + x) * 4
                r += Double(data[i]); g += Double(data[i + 1]); b += Double(data[i + 2]); n += 1
            }
        }
        n = max(n, 1)
        return (r / n / 255, g / n / 255, b / n / 255)
    }

    /// Mean absolute difference per channel between two images over a normalized region, 0 to 1.
    /// Images of different sizes are compared at a common small size.
    static func difference(_ a: CGImage, _ b: CGImage, in region: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> Double {
        let sameSize = a.width == b.width && a.height == b.height
        let w = sameSize ? a.width : 160
        let h = sameSize ? a.height : max(1, Int(160 * CGFloat(a.height) / CGFloat(a.width)))
        let pa = rgba(a, width: w, height: h), pb = rgba(b, width: w, height: h)
        let (xs, ys) = pixelRange(region, width: w, height: h)
        var total = 0.0, n = 0.0
        for y in ys {
            for x in xs {
                let i = (y * w + x) * 4
                for c in 0..<3 { total += abs(Double(pa[i + c]) - Double(pb[i + c])) }
                n += 3
            }
        }
        return total / max(n, 1) / 255
    }
}

/// Some simulators ship a placeholder saliency model that returns the same heat map for every
/// image. Tests that need real saliency skip themselves there.
enum Saliency {
    static let isPlaceholder: Bool = {
        func heat(_ image: CGImage) -> [Float]? {
            guard let buffer = try? Pixels.buffer(from: image, width: 300, height: 400) else { return nil }
            let request = VNGenerateAttentionBasedSaliencyImageRequest()
            try? VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up).perform([request])
            guard let map = request.results?.first?.pixelBuffer else { return nil }
            CVPixelBufferLockBaseAddress(map, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
            let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map), stride = CVPixelBufferGetBytesPerRow(map)
            guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
            return (0..<h).flatMap { y in
                Array(UnsafeBufferPointer(start: (base + y * stride).assumingMemoryBound(to: Float32.self), count: w))
            }
        }
        let a = heat(Pixels.disc(at: CGPoint(x: 0.2, y: 0.2)))
        let b = heat(Pixels.disc(at: CGPoint(x: 0.8, y: 0.8)))
        return a != nil && a == b
    }()
}
