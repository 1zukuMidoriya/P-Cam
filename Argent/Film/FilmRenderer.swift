import Foundation

/// Oklab conversions (Björn Ottosson, 2020). Input/output are linear sRGB / Rec.709 primaries.
enum Oklab {
    static func fromLinearSRGB(_ c: Vec3) -> Vec3 {
        let l = 0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z
        let m = 0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z
        let s = 0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z
        let l_ = cbrt(l)
        let m_ = cbrt(m)
        let s_ = cbrt(s)
        return Vec3(0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
                    1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
                    0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_)
    }

    static func toLinearSRGB(_ lab: Vec3) -> Vec3 {
        let l_ = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
        let m_ = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
        let s_ = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_
        return Vec3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }
}

/// Renders a `FilmRecipe` on display-referred, gamma-encoded sRGB/Rec.709 colour.
/// Deterministic and stateless, so it can be baked into a 3D LUT.
public struct FilmRenderer: Sendable {
    public let recipe: FilmRecipe
    private let look: FilmLookParameters
    private let wbGains: Vec3
    private let lowerExponent: Double
    private let upperExponent: Double
    private let saturation: Double

    /// Lightness pivot of the tone curve (Oklab L of display mid grey).
    private static let pivot = 0.5

    public init(recipe: FilmRecipe) {
        self.recipe = recipe
        let look = recipe.simulation.parameters
        self.look = look

        // White balance shift: each step is about 0.045 stop on its channel, luminance preserved.
        let r = pow(2.0, Double(recipe.wbShiftRed) * 0.045)
        let b = pow(2.0, Double(recipe.wbShiftBlue) * 0.045)
        let luma = Gamut.rec709.lumaWeights
        let norm = luma.x * r + luma.y + luma.z * b
        self.wbGains = Vec3(r / norm, 1.0 / norm, b / norm)

        // Tone: base contrast plus the recipe's highlight / shadow / dynamic-range settings.
        var upper = 1.0 + look.contrast + 0.10 * recipe.highlight - look.shoulder
        switch recipe.dynamicRange {
        case .dr100: break
        case .dr200: upper -= 0.12
        case .dr400: upper -= 0.22
        }
        let lower = 1.0 + look.contrast + 0.10 * recipe.shadow
        self.upperExponent = Swift.max(0.35, upper)
        self.lowerExponent = Swift.max(0.35, lower)
        self.saturation = look.saturation * (1.0 + 0.10 * Double(recipe.color))
    }

    private func toneCurve(_ l: Double) -> Double {
        let p = FilmRenderer.pivot
        let x = clamp01(l)
        let y: Double
        if x < p {
            y = p * pow(x / p, lowerExponent)
        } else {
            y = 1.0 - (1.0 - p) * pow((1.0 - x) / (1.0 - p), upperExponent)
        }
        return look.fade + (1.0 - look.fade) * y
    }

    private static func hueWeight(_ hue: Double, center: Double, width: Double) -> Double {
        var d = abs(hue - center).truncatingRemainder(dividingBy: 360)
        if d > 180 { d = 360 - d }
        let half = width * 0.5
        if d >= half { return 0 }
        return 0.5 * (1.0 + cos(Double.pi * d / half))
    }

    /// Reduces chroma until the colour fits the sRGB gamut, preserving hue and lightness.
    private static func fitToGamut(l: Double, a: Double, b: Double) -> Vec3 {
        let lc = clamp01(l)
        var rgb = Oklab.toLinearSRGB(Vec3(lc, a, b))
        let eps = 1e-4
        if rgb.minComponent >= -eps && rgb.maxComponent <= 1 + eps {
            return rgb.clamped()
        }
        var lo = 0.0
        var hi = 1.0
        for _ in 0..<12 {
            let mid = (lo + hi) * 0.5
            rgb = Oklab.toLinearSRGB(Vec3(lc, a * mid, b * mid))
            if rgb.minComponent >= -eps && rgb.maxComponent <= 1 + eps {
                lo = mid
            } else {
                hi = mid
            }
        }
        return Oklab.toLinearSRGB(Vec3(lc, a * lo, b * lo)).clamped()
    }

    /// Display-referred sRGB in → display-referred sRGB out, both gamma encoded, 0…1.
    public func apply(_ encoded: Vec3) -> Vec3 {
        var lin = encoded.clamped().map { TransferFunction.srgbDecode($0) }
        lin = lin * wbGains

        if let mix = look.mono {
            // Black and white: channel mixer → tone → optional toning.
            let y = Swift.max(0, lin.dot(mix))
            let l = toneCurve(cbrt(y))
            var a = 0.0
            var b = 0.0
            let mid = 4.0 * l * (1.0 - l)
            if look.sepia > 0 {
                a += 0.018 * look.sepia * mid
                b += 0.050 * look.sepia * mid
            }
            // Warm/cool moves along Oklab b (and a little a); magenta/green along a.
            b += Double(recipe.monoWarmCool) * 0.0040 * mid
            a += Double(recipe.monoWarmCool) * 0.0012 * mid
            a += Double(recipe.monoMagentaGreen) * -0.0035 * mid
            return FilmRenderer.fitToGamut(l: l, a: a, b: b).map { TransferFunction.srgbEncode($0) }
        }

        let lab = Oklab.fromLinearSRGB(Vec3(Swift.max(lin.x, 0), Swift.max(lin.y, 0), Swift.max(lin.z, 0)))
        var l = toneCurve(lab.x)
        var chroma = (lab.y * lab.y + lab.z * lab.z).squareRoot()
        var hue = atan2(lab.z, lab.y) * 180.0 / Double.pi
        if hue < 0 { hue += 360 }

        chroma *= saturation

        var hueShift = 0.0
        for band in look.hueBands {
            let w = FilmRenderer.hueWeight(hue, center: band.center, width: band.width)
            if w <= 0 { continue }
            hueShift += band.hueShift * w
            let strength = Swift.min(chroma / 0.12, 1.0)
            l += band.lightness * w * strength
            chroma *= 1.0 + (band.chroma - 1.0) * w
        }
        hue += hueShift

        // Dye-density style darkening of saturated colours, plus the recipe's Color Chrome settings.
        let dense = smoothstep(0.06, 0.24, chroma)
        var density = look.chromaDensity
        density += 0.045 * recipe.colorChromeEffect.amount
        l -= density * dense
        if recipe.colorChromeFXBlue != .off {
            let w = FilmRenderer.hueWeight(hue, center: 255, width: 110)
            l -= 0.06 * recipe.colorChromeFXBlue.amount * w * dense
        }

        let rad = hue * Double.pi / 180.0
        var a = chroma * cos(rad)
        var b = chroma * sin(rad)

        let shadowWeight = 1.0 - smoothstep(0.0, 0.55, l)
        let highlightWeight = smoothstep(0.55, 1.0, l)
        a += look.shadowTint.a * shadowWeight + look.highlightTint.a * highlightWeight
        b += look.shadowTint.b * shadowWeight + look.highlightTint.b * highlightWeight

        return FilmRenderer.fitToGamut(l: l, a: a, b: b).map { TransferFunction.srgbEncode($0) }
    }
}
