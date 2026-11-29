import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Photos
import UIKit

enum Border: String, CaseIterable, Identifiable {
    case none = "None"
    case white = "White"
    case paper = "Paper"
    case black = "Black"

    var id: String { rawValue }
}

struct DevelopSettings: Equatable {
    var stock: FilmStock
    var strength: Double = 1
    var adjustments = Adjustments()
    var border: Border = .none
    var dateStamp = false
    var date = Date()
    /// Normalized with a top-left origin. Applied before anything else.
    var crop: CGRect? = nil
}

/// Turns a photo and a film stock into a developed image. Every step is Core Image,
/// so the same recipe renders the live preview and the full-size export.
enum Developer {
    static let context = CIContext(options: [.cacheIntermediates: false])

    static func develop(_ original: CIImage, _ settings: DevelopSettings) -> CIImage {
        let input = settings.crop.map { cropped(original, to: $0) } ?? original
        let stock = settings.stock.adjusted(by: settings.adjustments)
        let extent = input.extent
        let longEdge = max(extent.width, extent.height)
        var image = input

        if stock.exposure != 0 {
            let f = CIFilter.exposureAdjust()
            f.inputImage = image
            f.ev = stock.exposure
            image = f.outputImage ?? image
        }

        if stock.warmth != 0 || stock.tint != 0 {
            // Telling Core Image the scene was lit by a bluer source warms the result.
            let f = CIFilter.temperatureAndTint()
            f.inputImage = image
            f.neutral = CIVector(x: CGFloat(6500 + stock.warmth), y: CGFloat(stock.tint))
            f.targetNeutral = CIVector(x: 6500, y: 0)
            image = f.outputImage ?? image
        }

        let controls = CIFilter.colorControls()
        controls.inputImage = image
        controls.saturation = stock.mono ? 0 : stock.saturation
        controls.contrast = stock.contrast
        controls.brightness = 0
        image = controls.outputImage ?? image

        if stock.fade > 0 {
            let fade = CGFloat(stock.fade)
            let f = CIFilter.toneCurve()
            f.inputImage = image
            f.point0 = CGPoint(x: 0, y: fade)
            f.point1 = CGPoint(x: 0.25, y: 0.25 + fade * 0.5)
            f.point2 = CGPoint(x: 0.5, y: 0.5)
            f.point3 = CGPoint(x: 0.75, y: 0.75 - fade * 0.15)
            f.point4 = CGPoint(x: 1, y: 1 - fade * 0.4)
            image = f.outputImage ?? image
        }

        let tone = settings.adjustments
        if tone.highlights != 0 || tone.shadows != 0 {
            // A gentle curve: shadows move the lower quarter point, highlights the upper one.
            let f = CIFilter.toneCurve()
            f.inputImage = image
            f.point0 = CGPoint(x: 0, y: 0)
            f.point1 = CGPoint(x: 0.25, y: 0.25 + CGFloat(tone.shadows) * 0.09)
            f.point2 = CGPoint(x: 0.5, y: 0.5 + CGFloat(tone.shadows + tone.highlights) * 0.02)
            f.point3 = CGPoint(x: 0.75, y: 0.75 + CGFloat(tone.highlights) * 0.09)
            f.point4 = CGPoint(x: 1, y: 1 + CGFloat(min(0, tone.highlights)) * 0.06)
            image = f.outputImage ?? image
        }

        if !stock.mono {
            if let color = stock.shadows, stock.shadowAmount > 0 {
                image = splitTone(image, color: color, amount: stock.shadowAmount, highlights: false)
            }
            if let color = stock.highlights, stock.highlightAmount > 0 {
                image = splitTone(image, color: color, amount: stock.highlightAmount, highlights: true)
            }
        }

        if stock.glow > 0 {
            let f = CIFilter.bloom()
            f.inputImage = image
            f.radius = Float(longEdge * 0.012)
            f.intensity = stock.glow
            image = (f.outputImage ?? image).cropped(to: extent)
        }

        if tone.leak > 0 {
            image = addLightLeak(image, amount: tone.leak)
        }

        if stock.vignette > 0 {
            let f = CIFilter.vignetteEffect()
            f.inputImage = image
            f.center = CGPoint(x: extent.midX, y: extent.midY)
            f.radius = Float(longEdge * 0.62)
            f.intensity = stock.vignette
            f.falloff = 0.6
            image = f.outputImage ?? image
        }

        if stock.grain > 0 {
            image = addGrain(image, amount: stock.grain)
        }

        if settings.strength < 1 {
            let f = CIFilter.dissolveTransition()
            f.inputImage = input
            f.targetImage = image
            f.time = Float(max(0, settings.strength))
            image = f.outputImage ?? image
        }

        image = image.cropped(to: extent)
        if settings.dateStamp { image = addDateStamp(image, date: settings.date) }
        return addBorder(image, settings.border)
    }

    private static func cropped(_ image: CIImage, to crop: CGRect) -> CIImage {
        let e = image.extent
        let rect = CGRect(x: e.minX + crop.minX * e.width, y: e.minY + (1 - crop.maxY) * e.height,
                          width: crop.width * e.width, height: crop.height * e.height)
            .intersection(e).integral
        guard !rect.isNull, rect.width > 8, rect.height > 8 else { return image }
        return image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    /// A warm wash of light bleeding in from the top corner, as if the camera back opened.
    private static func addLightLeak(_ image: CIImage, amount: Double) -> CIImage {
        let extent = image.extent
        let longEdge = max(extent.width, extent.height)
        let a = CGFloat(min(1, max(0, amount)))
        let f = CIFilter.radialGradient()
        // Core Image's origin is the bottom left, so the top corner is at maxY.
        f.center = CGPoint(x: extent.minX + extent.width * 0.08, y: extent.maxY - extent.height * 0.1)
        f.radius0 = 0
        f.radius1 = Float(longEdge * 0.75)
        f.color0 = CIColor(red: 1, green: 0.42, blue: 0.12, alpha: 0.85 * a)
        f.color1 = CIColor(red: 1, green: 0.42, blue: 0.12, alpha: 0)
        guard let leak = f.outputImage?.cropped(to: extent) else { return image }
        let blend = CIFilter.screenBlendMode()
        blend.inputImage = leak
        blend.backgroundImage = image
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    /// An orange, slightly glowing date in the corner, like a point-and-shoot's imprint.
    private static func addDateStamp(_ image: CIImage, date: Date) -> CIImage {
        let extent = image.extent
        let formatter = DateFormatter()
        formatter.dateFormat = "d MM ''yy"
        let text = formatter.string(from: date) as NSString
        let fontSize = max(10, min(extent.width, extent.height) * 0.042)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: UIColor(red: 1, green: 0.56, blue: 0.18, alpha: 0.95)
        ]
        let size = text.size(withAttributes: attributes)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: ceil(size.width), height: ceil(size.height)), format: format)
        let rendered = renderer.image { _ in text.draw(at: .zero, withAttributes: attributes) }
        guard let cgImage = rendered.cgImage else { return image }

        let margin = min(extent.width, extent.height) * 0.05
        let stamp = CIImage(cgImage: cgImage).transformed(by: CGAffineTransform(
            translationX: extent.maxX - margin - size.width, y: extent.minY + margin))
        let glow = stamp.applyingGaussianBlur(sigma: Double(fontSize) * 0.15)
        return stamp.composited(over: glow.composited(over: image)).cropped(to: extent)
    }

    // MARK: Steps

    private static func splitTone(_ image: CIImage, color: Tint, amount: Float, highlights: Bool) -> CIImage {
        let extent = image.extent
        let solid = CIImage(color: CIColor(red: color.r, green: color.g, blue: color.b)).cropped(to: extent)
        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = solid
        blend.backgroundImage = image
        guard let tinted = blend.outputImage else { return image }

        // A luminance mask confines the tint to the shadows or the highlights.
        let gray = CIFilter.colorControls()
        gray.inputImage = image
        gray.saturation = 0
        gray.contrast = 1
        gray.brightness = 0
        guard var mask = gray.outputImage else { return image }
        if !highlights {
            let invert = CIFilter.colorInvert()
            invert.inputImage = mask
            mask = invert.outputImage ?? mask
        }
        let a = CGFloat(amount)
        let weight = CIFilter.colorMatrix()
        weight.inputImage = mask
        weight.rVector = CIVector(x: a, y: 0, z: 0, w: 0)
        weight.gVector = CIVector(x: 0, y: a, z: 0, w: 0)
        weight.bVector = CIVector(x: 0, y: 0, z: a, w: 0)
        weight.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        weight.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        guard let weightedMask = weight.outputImage else { return image }

        let mix = CIFilter.blendWithMask()
        mix.inputImage = tinted
        mix.backgroundImage = image
        mix.maskImage = weightedMask
        return mix.outputImage?.cropped(to: extent) ?? image
    }

    private static func addGrain(_ image: CIImage, amount: Float) -> CIImage {
        let extent = image.extent
        guard let noise = CIFilter.randomGenerator().outputImage else { return image }
        // Grain size grows with the photo, so a preview and its export look alike.
        let scale = max(1, max(extent.width, extent.height) / 1600)
        let scaled = noise.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        // Gray noise centered on 0.5. Soft light leaves 0.5 unchanged, so only the
        // deviation shows up as grain.
        let k = CGFloat(amount) * 0.5
        let mono = CIFilter.colorMatrix()
        mono.inputImage = scaled
        mono.rVector = CIVector(x: 0, y: k, z: 0, w: 0)
        mono.gVector = CIVector(x: 0, y: k, z: 0, w: 0)
        mono.bVector = CIVector(x: 0, y: k, z: 0, w: 0)
        mono.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        mono.biasVector = CIVector(x: 0.5 - k / 2, y: 0.5 - k / 2, z: 0.5 - k / 2, w: 1)
        guard let grain = mono.outputImage?.cropped(to: extent) else { return image }

        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = grain
        blend.backgroundImage = image
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    private static func addBorder(_ image: CIImage, _ border: Border) -> CIImage {
        let extent = image.extent
        let short = min(extent.width, extent.height)
        let side: CGFloat
        let bottom: CGFloat
        let color: CIColor
        switch border {
        case .none:
            return image
        case .white:
            side = short * 0.035
            bottom = side
            color = CIColor(red: 1, green: 1, blue: 1)
        case .paper:
            side = short * 0.06
            bottom = short * 0.2
            color = CIColor(red: 0.96, green: 0.95, blue: 0.92)
        case .black:
            side = short * 0.035
            bottom = side
            color = CIColor(red: 0.04, green: 0.04, blue: 0.04)
        }
        // Core Image's origin is the bottom left, so the deeper print margin sits at minY.
        let canvas = CGRect(x: extent.minX - side, y: extent.minY - bottom,
                            width: extent.width + side * 2, height: extent.height + side + bottom)
        let backing = CIImage(color: color).cropped(to: canvas)
        return image.composited(over: backing)
            .transformed(by: CGAffineTransform(translationX: -canvas.minX, y: -canvas.minY))
    }

    // MARK: Output

    static func downscaled(_ image: CIImage, longEdge: CGFloat) -> CIImage {
        let current = max(image.extent.width, image.extent.height)
        guard current > longEdge else { return image }
        let f = CIFilter.lanczosScaleTransform()
        f.inputImage = image
        f.scale = Float(longEdge / current)
        f.aspectRatio = 1
        guard let output = f.outputImage else { return image }
        return output.transformed(by: CGAffineTransform(translationX: -output.extent.minX, y: -output.extent.minY))
    }

    static func cgImage(_ image: CIImage) -> CGImage? {
        context.createCGImage(image, from: image.extent.integral)
    }

    /// Writes a full-size JPEG to the temporary folder for the share sheet.
    static func exportFile(_ image: CIImage) throws -> URL {
        guard let data = jpegData(image) else { throw SaveError.encodingFailed }
        let name = "Halfstop-\(Int(Date().timeIntervalSince1970)).jpg"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func jpegData(_ image: CIImage) -> Data? {
        let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        return context.jpegRepresentation(
            of: image, colorSpace: space,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92]
        )
    }

    enum SaveError: LocalizedError {
        case noAccess
        case encodingFailed

        var errorDescription: String? {
            switch self {
            case .noAccess: return "Halfstop can't add to your library. Allow access in Settings, then save again."
            case .encodingFailed: return "This photo couldn't be encoded. Try a different look or border."
            }
        }
    }

    static func saveToPhotos(_ image: CIImage) async throws {
        guard let data = jpegData(image) else { throw SaveError.encodingFailed }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.noAccess }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }
}
