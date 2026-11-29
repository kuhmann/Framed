import CoreGraphics

struct Tint: Hashable {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat

    init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) {
        self.r = r
        self.g = g
        self.b = b
    }
}

/// A look, described as a short recipe the developer applies in order.
struct FilmStock: Identifiable, Hashable {
    let id: String
    let name: String
    let note: String
    var exposure: Float = 0          // stops
    var contrast: Float = 1
    var saturation: Float = 1
    var mono = false
    var warmth: Float = 0            // kelvin shift, positive warms
    var tint: Float = 0              // positive leans magenta
    var fade: Float = 0              // lifts blacks, 0 to 0.15
    var shadows: Tint? = nil
    var shadowAmount: Float = 0
    var highlights: Tint? = nil
    var highlightAmount: Float = 0
    var grain: Float = 0             // 0 to 1
    var vignette: Float = 0          // 0 to 1
    var glow: Float = 0              // 0 to 1

    static let plain = FilmStock(id: "plain", name: "Plain", note: "Your photo as shot")

    static let all: [FilmStock] = [
        plain,
        FilmStock(id: "harbor", name: "Harbor 200", note: "Warm daylight with gently lifted shadows",
                  exposure: 0.1, contrast: 1.05, saturation: 1.1, warmth: 900, tint: 4, fade: 0.04,
                  shadows: Tint(0.25, 0.35, 0.45), shadowAmount: 0.12,
                  highlights: Tint(1, 0.85, 0.6), highlightAmount: 0.2,
                  grain: 0.25, vignette: 0.25),
        FilmStock(id: "tidewater", name: "Tidewater", note: "Teal shadows and pale, clean skin",
                  contrast: 1.08, saturation: 0.85, warmth: -400, fade: 0.05,
                  shadows: Tint(0.1, 0.45, 0.5), shadowAmount: 0.35,
                  highlights: Tint(1, 0.8, 0.65), highlightAmount: 0.18,
                  grain: 0.2, vignette: 0.2),
        FilmStock(id: "pastel", name: "Pastel 400", note: "Bright, airy and soft on contrast",
                  exposure: 0.3, contrast: 0.88, saturation: 0.8, warmth: 300, tint: 8, fade: 0.08,
                  highlights: Tint(1, 0.82, 0.85), highlightAmount: 0.15,
                  grain: 0.3),
        FilmStock(id: "slide", name: "Velvet Slide", note: "Deep blacks and dense color",
                  exposure: -0.1, contrast: 1.22, saturation: 1.3, warmth: 200,
                  grain: 0.12, vignette: 0.35),
        FilmStock(id: "afterglow", name: "Afterglow", note: "Faded dusk with a soft halo",
                  exposure: 0.05, contrast: 0.95, saturation: 0.95, warmth: 700, tint: 12, fade: 0.1,
                  shadows: Tint(0.45, 0.2, 0.45), shadowAmount: 0.25,
                  grain: 0.3, vignette: 0.3, glow: 0.5),
        FilmStock(id: "quiet", name: "Quiet Mono", note: "Soft black and white",
                  contrast: 0.95, mono: true, fade: 0.05,
                  grain: 0.35, vignette: 0.2),
        FilmStock(id: "grit", name: "Grit Mono", note: "Hard black and white with heavy grain",
                  exposure: -0.05, contrast: 1.35, mono: true,
                  grain: 0.7, vignette: 0.4),
    ]
}

/// The photographer's tweaks on top of a look. 0 always means "leave the look alone".
struct Adjustments: Equatable {
    var exposure: Double = 0
    var contrast: Double = 0
    var highlights: Double = 0
    var shadows: Double = 0
    var saturation: Double = 0
    var warmth: Double = 0
    var tint: Double = 0
    var fade: Double = 0
    var grain: Double = 0
    var glow: Double = 0
    var leak: Double = 0
    var vignette: Double = 0

    enum Group {
        case adjust
        case effects
    }

    enum Tool: String, CaseIterable, Identifiable {
        case exposure = "Exposure"
        case contrast = "Contrast"
        case highlights = "Highlights"
        case shadows = "Shadows"
        case saturation = "Saturation"
        case warmth = "Warmth"
        case tint = "Tint"
        case fade = "Fade"
        case grain = "Grain"
        case glow = "Glow"
        case leak = "Light leak"
        case vignette = "Vignette"

        var id: String { rawValue }

        var group: Group {
            switch self {
            case .grain, .glow, .leak, .vignette: return .effects
            default: return .adjust
            }
        }

        var symbol: String {
            switch self {
            case .exposure: return "plusminus.circle"
            case .contrast: return "circle.lefthalf.filled"
            case .highlights: return "sun.max"
            case .shadows: return "moon"
            case .saturation: return "drop"
            case .warmth: return "thermometer.medium"
            case .tint: return "paintpalette"
            case .fade: return "cloud.fog"
            case .grain: return "circle.dotted"
            case .glow: return "sparkle"
            case .leak: return "flame"
            case .vignette: return "circle.dashed"
            }
        }

        var range: ClosedRange<Double> {
            switch self {
            case .fade, .grain, .glow, .leak, .vignette: return 0...1
            default: return -1...1
            }
        }

        static func tools(in group: Group) -> [Tool] {
            allCases.filter { $0.group == group }
        }
    }

    subscript(tool: Tool) -> Double {
        get {
            switch tool {
            case .exposure: return exposure
            case .contrast: return contrast
            case .highlights: return highlights
            case .shadows: return shadows
            case .saturation: return saturation
            case .warmth: return warmth
            case .tint: return tint
            case .fade: return fade
            case .grain: return grain
            case .glow: return glow
            case .leak: return leak
            case .vignette: return vignette
            }
        }
        set {
            switch tool {
            case .exposure: exposure = newValue
            case .contrast: contrast = newValue
            case .highlights: highlights = newValue
            case .shadows: shadows = newValue
            case .saturation: saturation = newValue
            case .warmth: warmth = newValue
            case .tint: tint = newValue
            case .fade: fade = newValue
            case .grain: grain = newValue
            case .glow: glow = newValue
            case .leak: leak = newValue
            case .vignette: vignette = newValue
            }
        }
    }

    func isChanged(in group: Group) -> Bool {
        Tool.tools(in: group).contains { self[$0] != 0 }
    }
}

extension FilmStock {
    /// Folds the adjustments that map onto the look's own recipe into a copy of it.
    /// Highlights, shadows and light leak are applied separately by the developer.
    func adjusted(by a: Adjustments) -> FilmStock {
        var stock = self
        stock.exposure += Float(a.exposure)
        stock.contrast = max(0.5, stock.contrast + Float(a.contrast) * 0.3)
        stock.saturation = max(0, stock.saturation + Float(a.saturation) * 0.5)
        stock.warmth += Float(a.warmth) * 1500
        stock.tint += Float(a.tint) * 30
        stock.fade = min(0.2, stock.fade + Float(a.fade) * 0.12)
        stock.grain = min(1, stock.grain + Float(a.grain))
        stock.glow = min(1, stock.glow + Float(a.glow))
        stock.vignette = min(1, stock.vignette + Float(a.vignette))
        return stock
    }
}
