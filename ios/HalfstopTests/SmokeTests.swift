import UIKit
import Vision
import XCTest
@testable import Halfstop

/// Proves the test setup itself works: artifacts reach CI, fixtures load, Vision runs.
final class SmokeTests: XCTestCase {
    func testArtifactsFolderIsWritable() throws {
        Artifacts.write("ok\n", as: "smoke.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: Artifacts.directory.appendingPathComponent("smoke.txt").path))
    }

    func testFixturesLoad() throws {
        for name in Fixtures.names {
            let image = try Fixtures.image(name)
            XCTAssertGreaterThan(image.width, 500, name)
        }
    }

    func testVisionReadsASyntheticScene() throws {
        let image = Pixels.disc(at: CGPoint(x: 0.3, y: 0.4))
        Artifacts.save(image, as: "smoke-disc")
        let buffer = try Pixels.buffer(from: image, width: 600, height: 800)

        // Run the attention request alone first so a simulator failure shows its real error.
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        #if targetEnvironment(simulator)
        request.usesCPUOnly = true
        #endif
        do {
            try VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up).perform([request])
        } catch {
            XCTFail("Attention saliency failed: \(error)")
        }

        let scene = try XCTUnwrap(SceneMap(pixelBuffer: buffer), "SceneMap returned nil")
        Artifacts.write("objects: \(scene.objects)\nfaces: \(scene.faces)\nattention: \(scene.totalAttention)\n",
                        as: "smoke-scene.txt")
    }

    /// Reports what the saliency models return on this machine, with and without the CPU-only
    /// setting, and saves the heat maps. It records rather than asserts.
    func testSaliencyDiagnostics() throws {
        var report = "# Saliency on this simulator\n\n| Image | CPU only | Heat map | Peak at | Spread | Objects | Error |\n| --- | --- | --- | --- | --- | --- | --- |\n"
        let images: [(String, CGImage)] = [
            ("disc", Pixels.disc(at: CGPoint(x: 0.3, y: 0.4))),
            ("dog", Fixtures.portraitCrop(try Fixtures.image("dog"))),
        ]
        for (name, image) in images {
            let buffer = try Pixels.buffer(from: image, width: 600, height: 800)
            for cpuOnly in [true, false] {
                let attention = VNGenerateAttentionBasedSaliencyImageRequest()
                let objectness = VNGenerateObjectnessBasedSaliencyImageRequest()
                attention.usesCPUOnly = cpuOnly
                objectness.usesCPUOnly = cpuOnly
                var error = ""
                do {
                    try VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up).perform([attention, objectness])
                } catch let caught {
                    error = "\(caught)".replacingOccurrences(of: "|", with: "/")
                }
                var size = "none", peak = "", spread = ""
                if let heat = attention.results?.first?.pixelBuffer {
                    let (map, summary) = Self.heatImage(heat)
                    size = "\(CVPixelBufferGetWidth(heat))×\(CVPixelBufferGetHeight(heat))"
                    peak = summary.peak
                    spread = summary.spread
                    if let map = map { Artifacts.save(map, as: "saliency-\(name)-\(cpuOnly ? "cpu" : "default")") }
                }
                let objects = objectness.results?.first?.salientObjects?.count ?? -1
                report += "| \(name) | \(cpuOnly) | \(size) | \(peak) | \(spread) | \(objects) | \(error) |\n"
            }
        }
        Artifacts.write(report, as: "saliency.md")
    }

    private static func heatImage(_ heat: CVPixelBuffer) -> (CGImage?, (peak: String, spread: String)) {
        CVPixelBufferLockBaseAddress(heat, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(heat, .readOnly) }
        let w = CVPixelBufferGetWidth(heat), h = CVPixelBufferGetHeight(heat)
        let stride = CVPixelBufferGetBytesPerRow(heat)
        guard CVPixelBufferGetPixelFormatType(heat) == kCVPixelFormatType_OneComponent32Float,
              let base = CVPixelBufferGetBaseAddress(heat) else { return (nil, ("", "unexpected format")) }
        var values = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = (base + y * stride).assumingMemoryBound(to: Float32.self)
            for x in 0..<w { values[y * w + x] = row[x] }
        }
        let maxValue = values.max() ?? 0, minValue = values.min() ?? 0
        let index = values.firstIndex(of: maxValue) ?? 0
        let peak = String(format: "%.2f, %.2f", Double(index % w) / Double(w), Double(index / w) / Double(h))
        let spread = String(format: "%.3f to %.3f", minValue, maxValue)
        let image = Pixels.draw(width: w * 8, height: h * 8) { context in
            for y in 0..<h {
                for x in 0..<w {
                    let v = maxValue > minValue ? CGFloat((values[y * w + x] - minValue) / (maxValue - minValue)) : 0
                    context.setFillColor(UIColor(white: v, alpha: 1).cgColor)
                    context.fill(CGRect(x: x * 8, y: y * 8, width: 8, height: 8))
                }
            }
        }
        return (image, (peak, spread))
    }
}
