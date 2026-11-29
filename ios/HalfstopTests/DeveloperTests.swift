import CoreImage
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Halfstop

/// The lab's Core Image recipe: crops, orientation, looks, every slider, borders and export.
final class DeveloperTests: XCTestCase {
    /// Red top-left, green top-right, blue bottom-left, white bottom-right.
    private func quadrants(width: Int = 400, height: Int = 300) -> CGImage {
        Pixels.draw(width: width, height: height) { context in
            let w = CGFloat(width) / 2, h = CGFloat(height) / 2
            let colors: [(UIColor, CGRect)] = [
                (.red, CGRect(x: 0, y: 0, width: w, height: h)),
                (.green, CGRect(x: w, y: 0, width: w, height: h)),
                (.blue, CGRect(x: 0, y: h, width: w, height: h)),
                (.white, CGRect(x: w, y: h, width: w, height: h)),
            ]
            for (color, rect) in colors {
                context.setFillColor(color.cgColor)
                context.fill(rect)
            }
        }
    }

    private func render(_ image: CIImage, _ settings: DevelopSettings) throws -> CGImage {
        try XCTUnwrap(Developer.cgImage(Developer.develop(image, settings)), "Render failed")
    }

    private func assertColor(_ c: (r: Double, g: Double, b: Double), _ r: Double, _ g: Double, _ b: Double,
                             _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(c.r, r, accuracy: 0.12, "\(message) red", file: file, line: line)
        XCTAssertEqual(c.g, g, accuracy: 0.12, "\(message) green", file: file, line: line)
        XCTAssertEqual(c.b, b, accuracy: 0.12, "\(message) blue", file: file, line: line)
    }

    /// A photo with real tones, small enough to render quickly.
    private func photo() throws -> CIImage {
        let image = Fixtures.portraitCrop(try Fixtures.image("portrait"))
        return Developer.downscaled(CIImage(cgImage: image), longEdge: 400)
    }

    // MARK: Crops and orientation

    func testCropsUseATopLeftOrigin() throws {
        let source = LabSource(image: CIImage(cgImage: quadrants()), fromCamera: false)
        let topLeft = try render(source.image, DevelopSettings(stock: .plain, crop: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)))
        assertColor(Pixels.average(topLeft), 1, 0, 0, "Top-left crop")
        XCTAssertEqual(topLeft.width, 200)
        XCTAssertEqual(topLeft.height, 150)
        let bottomRight = try render(source.image, DevelopSettings(stock: .plain, crop: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)))
        assertColor(Pixels.average(bottomRight), 1, 1, 1, "Bottom-right crop")
    }

    func testAspectCropKeepsTheMiddle() throws {
        let source = LabSource(image: CIImage(cgImage: quadrants(width: 300, height: 400)), fromCamera: true,
                               crop: PhotoAspect.square.home)
        let image = try render(source.image, DevelopSettings(stock: .plain, crop: source.crop))
        XCTAssertEqual(image.width, image.height, "A 1:1 crop of a 3:4 photo should be square")
        XCTAssertEqual(image.width, 300)
    }

    func testCameraOrientationIsApplied() throws {
        // Stored sideways with EXIF orientation 6, the way a phone sensor often writes photos.
        let stored = quadrants(width: 400, height: 300)
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, stored, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let source = try XCTUnwrap(LabSource(data: data as Data, fromCamera: true))
        XCTAssertEqual(source.image.extent.width, 300, "Orientation 6 should turn the photo upright")
        XCTAssertEqual(source.image.extent.height, 400)
        XCTAssertEqual(source.image.extent.origin, .zero)
        let upright = try render(source.image, DevelopSettings(stock: .plain))
        // Turning the stored image a quarter clockwise puts its top-left red in the top-right.
        assertColor(Pixels.average(upright, in: CGRect(x: 0.6, y: 0.05, width: 0.35, height: 0.35)), 1, 0, 0, "Top-right after rotation")
        assertColor(Pixels.average(upright, in: CGRect(x: 0.05, y: 0.6, width: 0.35, height: 0.35)), 1, 1, 1, "Bottom-left after rotation")
    }

    // MARK: Looks

    func testEveryLookRendersAtFullSize() throws {
        let base = try photo()
        let plain = try render(base, DevelopSettings(stock: .plain))
        var sheet: [(String, CGImage)] = []
        for stock in FilmStock.all {
            let image = try render(base, DevelopSettings(stock: stock))
            XCTAssertEqual(image.width, plain.width, stock.name)
            XCTAssertEqual(image.height, plain.height, stock.name)
            let mean = Pixels.average(image)
            XCTAssertTrue(mean.r > 0.03 && mean.r < 0.97, "\(stock.name) came out blank")
            if stock.mono {
                XCTAssertEqual(mean.r, mean.g, accuracy: 0.03, "\(stock.name) should be black and white")
                XCTAssertEqual(mean.g, mean.b, accuracy: 0.03, "\(stock.name) should be black and white")
            }
            sheet.append((stock.name, image))
        }
        Artifacts.save(Self.contactSheet(sheet, columns: 4), as: "lab-looks")
    }

    func testStrengthZeroIsTheOriginal() throws {
        let base = try photo()
        let original = Pixels.average(try render(base, DevelopSettings(stock: .plain)))
        let faded = Pixels.average(try render(base, DevelopSettings(stock: FilmStock.all[5], strength: 0)))
        XCTAssertEqual(original.r, faded.r, accuracy: 0.01)
        XCTAssertEqual(original.b, faded.b, accuracy: 0.01)
    }

    // MARK: Sliders

    func testEverySliderChangesThePhoto() throws {
        let base = try photo()
        let neutral = try render(base, DevelopSettings(stock: .plain))
        var sheet: [(String, CGImage)] = [("Plain", neutral)]
        for tool in Adjustments.Tool.allCases {
            for value in [tool.range.lowerBound, tool.range.upperBound] where value != 0 {
                var adjustments = Adjustments()
                adjustments[tool] = value
                let image = try render(base, DevelopSettings(stock: .plain, adjustments: adjustments))
                XCTAssertEqual(image.width, neutral.width, tool.rawValue)
                let change = Pixels.difference(image, neutral)
                XCTAssertGreaterThan(change, 0.004, "\(tool.rawValue) at \(value) barely changes the photo")
                sheet.append(("\(tool.rawValue) \(value > 0 ? "+" : "")\(Int(value * 100))", image))
            }
        }
        Artifacts.save(Self.contactSheet(sheet, columns: 5), as: "lab-sliders")
    }

    func testSlidersMoveTheRightWay() throws {
        let base = try photo()
        func mean(_ tool: Adjustments.Tool, _ value: Double, in region: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) throws -> (r: Double, g: Double, b: Double) {
            var adjustments = Adjustments()
            adjustments[tool] = value
            return Pixels.average(try render(base, DevelopSettings(stock: .plain, adjustments: adjustments)), in: region)
        }
        func luma(_ c: (r: Double, g: Double, b: Double)) -> Double { 0.3 * c.r + 0.59 * c.g + 0.11 * c.b }
        func chroma(_ c: (r: Double, g: Double, b: Double)) -> Double { max(c.r, c.g, c.b) - min(c.r, c.g, c.b) }

        XCTAssertGreaterThan(luma(try mean(.exposure, 1)), luma(try mean(.exposure, -1)) + 0.1, "Exposure")
        let warm = try mean(.warmth, 1), cool = try mean(.warmth, -1)
        XCTAssertGreaterThan(warm.r - warm.b, cool.r - cool.b + 0.05, "Warmth")
        XCTAssertGreaterThan(chroma(try mean(.saturation, 1)), chroma(try mean(.saturation, -1)) + 0.03, "Saturation")
        let corner = CGRect(x: 0, y: 0.85, width: 0.15, height: 0.15)
        XCTAssertLessThan(luma(try mean(.vignette, 1, in: corner)), luma(try mean(.exposure, 0.0001, in: corner)) - 0.02, "Vignette")
        let topLeft = CGRect(x: 0, y: 0, width: 0.2, height: 0.2)
        XCTAssertGreaterThan(try mean(.leak, 1, in: topLeft).r, try mean(.exposure, 0.0001, in: topLeft).r + 0.03, "Light leak")
    }

    func testFadeLiftsBlacksAndGrainAddsTexture() throws {
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 200))
        var fade = Adjustments()
        fade.fade = 1
        XCTAssertGreaterThan(Pixels.average(try render(black, DevelopSettings(stock: .plain, adjustments: fade))).g, 0.05, "Fade")

        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 200))
        var grain = Adjustments()
        grain.grain = 1
        let grainy = try render(gray, DevelopSettings(stock: .plain, adjustments: grain))
        let flat = try render(gray, DevelopSettings(stock: .plain))
        XCTAssertGreaterThan(Pixels.difference(grainy, flat), 0.01, "Grain")
    }

    // MARK: Borders, stamp and export

    func testBordersAddTheRightMargins() throws {
        let base = CIImage(cgImage: quadrants(width: 600, height: 800))
        let expected: [Border: (Int, Int)] = [
            .none: (600, 800),
            .white: (600 + 42, 800 + 42),
            .black: (600 + 42, 800 + 42),
            .paper: (600 + 72, 800 + 36 + 120),
        ]
        var sheet: [(String, CGImage)] = []
        for border in Border.allCases {
            let image = try render(base, DevelopSettings(stock: .plain, border: border))
            let size = try XCTUnwrap(expected[border])
            XCTAssertEqual(Double(image.width), Double(size.0), accuracy: 1, border.rawValue)
            XCTAssertEqual(Double(image.height), Double(size.1), accuracy: 1, border.rawValue)
            sheet.append((border.rawValue, image))
        }
        // The paper border's deep margin belongs at the bottom.
        let paper = try render(base, DevelopSettings(stock: .plain, border: .paper))
        assertColor(Pixels.average(paper, in: CGRect(x: 0.2, y: 0.92, width: 0.6, height: 0.05)), 0.96, 0.95, 0.92, "Paper bottom margin")
        Artifacts.save(Self.contactSheet(sheet, columns: 4), as: "lab-borders")
    }

    func testDateStampSitsBottomRight() throws {
        let base = try photo()
        let plain = try render(base, DevelopSettings(stock: .plain))
        let stamped = try render(base, DevelopSettings(stock: .plain, dateStamp: true))
        let corner = CGRect(x: 0.55, y: 0.88, width: 0.42, height: 0.1)
        XCTAssertGreaterThan(Pixels.difference(stamped, plain, in: corner), 0.02, "No stamp in the bottom-right corner")
        XCTAssertLessThan(Pixels.difference(stamped, plain, in: CGRect(x: 0, y: 0, width: 0.4, height: 0.4)), 0.002, "The stamp leaked elsewhere")
        Artifacts.save(stamped, as: "lab-date-stamp")
    }

    func testExportKeepsFullSize() throws {
        let base = CIImage(cgImage: quadrants(width: 600, height: 800))
        let developed = Developer.develop(base, DevelopSettings(stock: FilmStock.all[1], border: .white))
        let data = try XCTUnwrap(Developer.jpegData(developed))
        let decoded = try XCTUnwrap(UIImage(data: data)?.cgImage)
        XCTAssertEqual(decoded.width, 642)
        XCTAssertEqual(decoded.height, 842)
        let url = try Developer.exportFile(developed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Lab screen model

    @MainActor
    func testLabPreparesPreviewAndEveryThumbnail() async throws {
        let source = LabSource(image: try photo(), fromCamera: false)
        let model = LabModel(source: source)
        model.update()
        let deadline = Date().addingTimeInterval(30)
        while (model.preview == nil || model.thumbnails.count < FilmStock.all.count) && Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertNotNil(model.preview)
        XCTAssertNotNil(model.original)
        XCTAssertEqual(model.thumbnails.count, FilmStock.all.count)
        XCTAssertEqual(model.border, .white)
    }

    // MARK: Pictures

    static func contactSheet(_ items: [(String, CGImage)], columns: Int) -> CGImage {
        let cell = CGSize(width: 220, height: 300)
        let rows = (items.count + columns - 1) / columns
        return Pixels.draw(width: Int(cell.width) * columns, height: Int(cell.height) * rows) { context in
            context.setFillColor(UIColor(white: 0.1, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: cell.width * CGFloat(columns), height: cell.height * CGFloat(rows)))
            for (i, item) in items.enumerated() {
                let x = CGFloat(i % columns) * cell.width, y = CGFloat(i / columns) * cell.height
                let image = item.1
                let fit = min((cell.width - 16) / CGFloat(image.width), (cell.height - 40) / CGFloat(image.height))
                let size = CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
                UIImage(cgImage: image).draw(in: CGRect(x: x + (cell.width - size.width) / 2, y: y + 8, width: size.width, height: size.height))
                (item.0 as NSString).draw(at: CGPoint(x: x + 8, y: y + cell.height - 26), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: UIColor.white,
                ])
            }
        }
    }
}
