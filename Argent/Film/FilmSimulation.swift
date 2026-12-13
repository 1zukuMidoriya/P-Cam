import Foundation

/// Base film looks. These are this app's own emulations — tuned by eye to sit close to the
/// well-known Fujifilm simulations so that community recipes translate — not Fujifilm's
/// proprietary colour science.
public enum FilmSimulation: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard
    case vivid
    case soft
    case classicChrome
    case realAce
    case proNegHi
    case proNegStd
    case classicNeg
    case nostalgicNeg
    case cine
    case bleachBypass
    case acros
    case acrosYellow
    case acrosRed
    case acrosGreen
    case mono
    case monoYellow
    case monoRed
    case monoGreen
    case sepia

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .vivid: return "Vivid"
        case .soft: return "Soft"
        case .classicChrome: return "Chrome"
        case .realAce: return "Real"
        case .proNegHi: return "Neg Hi"
        case .proNegStd: return "Neg Std"
        case .classicNeg: return "Classic Neg"
        case .nostalgicNeg: return "Nostalgic Neg"
        case .cine: return "Cine"
        case .bleachBypass: return "Bleach Bypass"
        case .acros: return "Fine Mono"
        case .acrosYellow: return "Fine Mono + Ye"
        case .acrosRed: return "Fine Mono + R"
        case .acrosGreen: return "Fine Mono + G"
        case .mono: return "Mono"
        case .monoYellow: return "Mono + Ye"
        case .monoRed: return "Mono + R"
        case .monoGreen: return "Mono + G"
        case .sepia: return "Sepia"
        }
    }

    /// The Fujifilm simulation this look approximates, so recipes written for those cameras can be dialled in.
    public var approximates: String {
        switch self {
        case .standard: return "PROVIA / Standard"
        case .vivid: return "Velvia / Vivid"
        case .soft: return "ASTIA / Soft"
        case .classicChrome: return "Classic Chrome"
        case .realAce: return "REALA ACE"
        case .proNegHi: return "PRO Neg. Hi"
        case .proNegStd: return "PRO Neg. Std"
        case .classicNeg: return "Classic Neg."
        case .nostalgicNeg: return "Nostalgic Neg."
        case .cine: return "ETERNA / Cinema"
        case .bleachBypass: return "ETERNA Bleach Bypass"
        case .acros: return "ACROS"
        case .acrosYellow: return "ACROS + Ye"
        case .acrosRed: return "ACROS + R"
        case .acrosGreen: return "ACROS + G"
        case .mono: return "Monochrome"
        case .monoYellow: return "Monochrome + Ye"
        case .monoRed: return "Monochrome + R"
        case .monoGreen: return "Monochrome + G"
        case .sepia: return "Sepia"
        }
    }

    public var isMonochrome: Bool {
        switch self {
        case .acros, .acrosYellow, .acrosRed, .acrosGreen, .mono, .monoYellow, .monoRed, .monoGreen, .sepia:
            return true
        default:
            return false
        }
    }

    var parameters: FilmLookParameters {
        switch self {
        case .standard:
            return FilmLookParameters(contrast: 0.10, saturation: 1.06)
        case .vivid:
            return FilmLookParameters(
                contrast: 0.26, saturation: 1.34, chromaDensity: 0.05,
                hueBands: [
                    HueBand(center: 255, width: 70, hueShift: -4, chroma: 1.10, lightness: -0.03),
                    HueBand(center: 140, width: 70, hueShift: 3, chroma: 1.10, lightness: -0.01),
                    HueBand(center: 30, width: 50, hueShift: -2, chroma: 1.06, lightness: 0)
                ])
        case .soft:
            return FilmLookParameters(
                contrast: 0.02, shoulder: 0.10, saturation: 1.10,
                hueBands: [
                    HueBand(center: 55, width: 50, hueShift: 0, chroma: 0.94, lightness: 0.012),
                    HueBand(center: 250, width: 70, hueShift: 0, chroma: 1.08, lightness: 0)
                ])
        case .classicChrome:
            return FilmLookParameters(
                contrast: 0.20, shoulder: 0.04, saturation: 0.80, chromaDensity: 0.06,
                hueBands: [
                    HueBand(center: 245, width: 80, hueShift: -12, chroma: 0.82, lightness: -0.045),
                    HueBand(center: 140, width: 70, hueShift: -8, chroma: 0.80, lightness: -0.015),
                    HueBand(center: 30, width: 50, hueShift: 7, chroma: 0.92, lightness: -0.01),
                    HueBand(center: 100, width: 50, hueShift: -4, chroma: 0.90, lightness: 0)
                ],
                shadowTint: Tint(a: -0.004, b: -0.004))
        case .realAce:
            return FilmLookParameters(
                contrast: 0.14, saturation: 0.98,
                hueBands: [
                    HueBand(center: 55, width: 50, hueShift: 0, chroma: 0.96, lightness: 0.006)
                ])
        case .proNegHi:
            return FilmLookParameters(
                contrast: 0.16, saturation: 0.90,
                hueBands: [
                    HueBand(center: 55, width: 50, hueShift: 0, chroma: 0.94, lightness: 0.01)
                ])
        case .proNegStd:
            return FilmLookParameters(
                contrast: -0.04, shoulder: 0.12, saturation: 0.86,
                hueBands: [
                    HueBand(center: 55, width: 50, hueShift: 0, chroma: 0.94, lightness: 0.012)
                ])
        case .classicNeg:
            return FilmLookParameters(
                contrast: 0.30, saturation: 0.84, chromaDensity: 0.08,
                hueBands: [
                    HueBand(center: 140, width: 80, hueShift: 16, chroma: 0.78, lightness: -0.03),
                    HueBand(center: 30, width: 50, hueShift: -5, chroma: 1.10, lightness: -0.03),
                    HueBand(center: 250, width: 70, hueShift: -8, chroma: 0.88, lightness: -0.02),
                    HueBand(center: 100, width: 50, hueShift: -8, chroma: 0.88, lightness: 0)
                ],
                shadowTint: Tint(a: -0.010, b: -0.006), highlightTint: Tint(a: 0.004, b: 0.010))
        case .nostalgicNeg:
            return FilmLookParameters(
                contrast: 0.06, shoulder: 0.14, saturation: 1.02,
                hueBands: [
                    HueBand(center: 60, width: 70, hueShift: -4, chroma: 1.14, lightness: 0.005),
                    HueBand(center: 250, width: 70, hueShift: -10, chroma: 0.88, lightness: -0.01),
                    HueBand(center: 140, width: 70, hueShift: -10, chroma: 0.92, lightness: 0)
                ],
                shadowTint: Tint(a: 0.004, b: 0.004), highlightTint: Tint(a: 0.006, b: 0.016))
        case .cine:
            return FilmLookParameters(
                contrast: -0.12, fade: 0.012, shoulder: 0.22, saturation: 0.72,
                hueBands: [
                    HueBand(center: 140, width: 70, hueShift: 6, chroma: 0.92, lightness: 0),
                    HueBand(center: 250, width: 70, hueShift: -6, chroma: 0.94, lightness: 0)
                ],
                shadowTint: Tint(a: -0.004, b: -0.002))
        case .bleachBypass:
            return FilmLookParameters(
                contrast: 0.42, saturation: 0.46, chromaDensity: 0.04,
                shadowTint: Tint(a: -0.003, b: -0.003))
        case .acros:
            return FilmLookParameters(contrast: 0.20, saturation: 0, mono: Vec3(0.30, 0.59, 0.11))
        case .acrosYellow:
            return FilmLookParameters(contrast: 0.22, saturation: 0, mono: Vec3(0.38, 0.58, 0.04))
        case .acrosRed:
            return FilmLookParameters(contrast: 0.26, saturation: 0, mono: Vec3(0.62, 0.36, 0.02))
        case .acrosGreen:
            return FilmLookParameters(contrast: 0.20, saturation: 0, mono: Vec3(0.18, 0.74, 0.08))
        case .mono:
            return FilmLookParameters(contrast: 0.10, saturation: 0, mono: Vec3(0.2126, 0.7152, 0.0722))
        case .monoYellow:
            return FilmLookParameters(contrast: 0.12, saturation: 0, mono: Vec3(0.34, 0.62, 0.04))
        case .monoRed:
            return FilmLookParameters(contrast: 0.16, saturation: 0, mono: Vec3(0.60, 0.38, 0.02))
        case .monoGreen:
            return FilmLookParameters(contrast: 0.10, saturation: 0, mono: Vec3(0.16, 0.76, 0.08))
        case .sepia:
            return FilmLookParameters(contrast: 0.06, fade: 0.01, saturation: 0,
                                      mono: Vec3(0.2126, 0.7152, 0.0722), sepia: 1)
        }
    }
}

/// A local adjustment centred on an OKLCh hue angle (degrees).
struct HueBand: Equatable, Sendable {
    var center: Double
    var width: Double
    var hueShift: Double
    var chroma: Double
    var lightness: Double
}

/// An Oklab a/b offset.
struct Tint: Equatable, Sendable {
    var a: Double
    var b: Double
    static let none = Tint(a: 0, b: 0)
}

struct FilmLookParameters: Equatable, Sendable {
    /// S-curve strength around mid grey. Positive = more contrast, negative = flatter.
    var contrast: Double
    /// Black lift, 0…0.1.
    var fade: Double
    /// Extra highlight roll-off, 0…0.4.
    var shoulder: Double
    /// Global chroma multiplier.
    var saturation: Double
    /// Darkens strongly saturated colours, like dye density in film.
    var chromaDensity: Double
    var hueBands: [HueBand]
    var shadowTint: Tint
    var highlightTint: Tint
    /// Channel-mixer weights for black-and-white looks.
    var mono: Vec3?
    /// 0…1 sepia toning for monochrome looks.
    var sepia: Double

    init(contrast: Double, fade: Double = 0, shoulder: Double = 0, saturation: Double,
         chromaDensity: Double = 0, hueBands: [HueBand] = [],
         shadowTint: Tint = .none, highlightTint: Tint = .none,
         mono: Vec3? = nil, sepia: Double = 0) {
        self.contrast = contrast
        self.fade = fade
        self.shoulder = shoulder
        self.saturation = saturation
        self.chromaDensity = chromaDensity
        self.hueBands = hueBands
        self.shadowTint = shadowTint
        self.highlightTint = highlightTint
        self.mono = mono
        self.sepia = sepia
    }
}
