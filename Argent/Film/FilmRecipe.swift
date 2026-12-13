import Foundation

/// A film recipe using the same parameter vocabulary as Fujifilm X/GFX cameras, so recipes
/// published for those cameras can be entered value for value.
public struct FilmRecipe: Codable, Identifiable, Equatable, Hashable, Sendable {
    public enum DynamicRange: String, Codable, CaseIterable, Sendable {
        case dr100, dr200, dr400

        public var label: String {
            switch self {
            case .dr100: return "DR100"
            case .dr200: return "DR200"
            case .dr400: return "DR400"
            }
        }
    }

    public enum Strength: String, Codable, CaseIterable, Sendable {
        case off, weak, strong

        public var label: String {
            switch self {
            case .off: return "Off"
            case .weak: return "Weak"
            case .strong: return "Strong"
            }
        }

        var amount: Double {
            switch self {
            case .off: return 0
            case .weak: return 0.5
            case .strong: return 1
            }
        }
    }

    public enum GrainSize: String, Codable, CaseIterable, Sendable {
        case small, large

        public var label: String { self == .small ? "Small" : "Large" }
    }

    public enum WhiteBalance: Codable, Equatable, Hashable, Sendable {
        case auto
        case daylight
        case shade
        case cloudy
        case fluorescent
        case incandescent
        case kelvin(Int)

        /// Colour temperature to lock the camera to, or nil for automatic white balance.
        public var kelvin: Int? {
            switch self {
            case .auto: return nil
            case .daylight: return 5500
            case .shade: return 7500
            case .cloudy: return 6500
            case .fluorescent: return 4200
            case .incandescent: return 3000
            case .kelvin(let k): return k
            }
        }

        public var label: String {
            switch self {
            case .auto: return "Auto"
            case .daylight: return "Daylight"
            case .shade: return "Shade"
            case .cloudy: return "Cloudy"
            case .fluorescent: return "Fluorescent"
            case .incandescent: return "Incandescent"
            case .kelvin(let k): return "\(k) K"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var notes: String
    public var simulation: FilmSimulation
    public var dynamicRange: DynamicRange
    /// −2…+4 in 0.5 steps. Positive = harder, brighter highlights.
    public var highlight: Double
    /// −2…+4 in 0.5 steps. Positive = deeper shadows.
    public var shadow: Double
    /// −4…+4.
    public var color: Int
    public var whiteBalance: WhiteBalance
    /// −9…+9 (red ↔ cyan).
    public var wbShiftRed: Int
    /// −9…+9 (blue ↔ yellow).
    public var wbShiftBlue: Int
    public var colorChromeEffect: Strength
    public var colorChromeFXBlue: Strength
    public var grain: Strength
    public var grainSize: GrainSize
    /// −4…+4.
    public var sharpness: Int
    /// −4…+4 (high-ISO noise reduction).
    public var noiseReduction: Int
    /// −5…+5.
    public var clarity: Int
    /// Suggested exposure compensation in EV.
    public var exposureCompensation: Double
    /// Monochrome toning, warm ↔ cool, −9…+9.
    public var monoWarmCool: Int
    /// Monochrome toning, magenta ↔ green, −9…+9.
    public var monoMagentaGreen: Int
    public var isBuiltIn: Bool

    public init(id: UUID = UUID(),
                name: String,
                notes: String = "",
                simulation: FilmSimulation = .standard,
                dynamicRange: DynamicRange = .dr100,
                highlight: Double = 0,
                shadow: Double = 0,
                color: Int = 0,
                whiteBalance: WhiteBalance = .auto,
                wbShiftRed: Int = 0,
                wbShiftBlue: Int = 0,
                colorChromeEffect: Strength = .off,
                colorChromeFXBlue: Strength = .off,
                grain: Strength = .off,
                grainSize: GrainSize = .small,
                sharpness: Int = 0,
                noiseReduction: Int = 0,
                clarity: Int = 0,
                exposureCompensation: Double = 0,
                monoWarmCool: Int = 0,
                monoMagentaGreen: Int = 0,
                isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.notes = notes
        self.simulation = simulation
        self.dynamicRange = dynamicRange
        self.highlight = highlight
        self.shadow = shadow
        self.color = color
        self.whiteBalance = whiteBalance
        self.wbShiftRed = wbShiftRed
        self.wbShiftBlue = wbShiftBlue
        self.colorChromeEffect = colorChromeEffect
        self.colorChromeFXBlue = colorChromeFXBlue
        self.grain = grain
        self.grainSize = grainSize
        self.sharpness = sharpness
        self.noiseReduction = noiseReduction
        self.clarity = clarity
        self.exposureCompensation = exposureCompensation
        self.monoWarmCool = monoWarmCool
        self.monoMagentaGreen = monoMagentaGreen
        self.isBuiltIn = isBuiltIn
    }

    /// Film grain for the renderer: `amount` 0…1 and `scale` in output pixels.
    public var grainAmount: Double { grain.amount }
    public var grainScale: Double { grainSize == .small ? 1.0 : 1.9 }

    /// Everything that changes the colour LUT. Grain, sharpness, clarity and noise reduction are spatial
    /// and applied separately, so changing them does not need a LUT rebuild.
    public var lutSignature: String {
        "\(simulation.rawValue)|\(dynamicRange.rawValue)|\(highlight)|\(shadow)|\(color)|\(wbShiftRed)|\(wbShiftBlue)|"
            + "\(colorChromeEffect.rawValue)|\(colorChromeFXBlue.rawValue)|\(monoWarmCool)|\(monoMagentaGreen)"
    }

    /// One-line summary in the notation recipe sites use.
    public var summary: String {
        var parts: [String] = [simulation.displayName, dynamicRange.label]
        parts.append("H\(FilmRecipe.signed(highlight)) S\(FilmRecipe.signed(shadow))")
        parts.append("Color \(FilmRecipe.signed(Double(color)))")
        parts.append("WB \(whiteBalance.label) R\(FilmRecipe.signed(Double(wbShiftRed))) B\(FilmRecipe.signed(Double(wbShiftBlue)))")
        if grain != .off { parts.append("Grain \(grain.label)/\(grainSize.label)") }
        if colorChromeEffect != .off { parts.append("CCE \(colorChromeEffect.label)") }
        if colorChromeFXBlue != .off { parts.append("CCFX-B \(colorChromeFXBlue.label)") }
        return parts.joined(separator: " · ")
    }

    static func signed(_ v: Double) -> String {
        let isWhole = v == v.rounded()
        let body = isWhole ? String(Int(abs(v))) : String(format: "%.1f", abs(v))
        if v > 0 { return "+" + body }
        if v < 0 { return "−" + body }
        return "0"
    }
}
