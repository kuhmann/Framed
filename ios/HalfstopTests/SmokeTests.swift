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
}
