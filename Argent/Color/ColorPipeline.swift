import Foundation

/// A user-imported .cube LUT. It expects footage in `input` encoding and outputs display-referred Rec.709.
public struct UserLUT: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var input: ColorEncoding
    public let lut: LUT3D

    public init(id: UUID = UUID(), name: String, input: ColorEncoding, lut: LUT3D) {
        self.id = id
        self.name = name
        self.input = input
        self.lut = lut
    }

    public static func == (a: UserLUT, b: UserLUT) -> Bool {
        a.id == b.id && a.name == b.name && a.input == b.input
    }
}

/// The creative look applied on top of the recorded signal.
public enum Look: Equatable, Sendable {
    case none
    case recipe(FilmRecipe)
    case userLUT(UserLUT)

    public var name: String {
        switch self {
        case .none: return "None"
        case .recipe(let r): return r.name
        case .userLUT(let l): return l.name
        }
    }

    /// Changes whenever the colour LUT for this look has to be rebuilt.
    public var lutSignature: String {
        switch self {
        case .none: return "none"
        case .recipe(let r): return "recipe:" + r.lutSignature
        case .userLUT(let l): return "lut:" + l.id.uuidString + ":" + l.input.rawValue
        }
    }
}

/// Builds the 3D LUTs the renderer uses for monitoring and for baked-in looks.
public enum ColorPipeline {
    /// Signal code values (in `signal` encoding) → display-referred Rec.709, gamma encoded.
    /// Returns nil when no LUT is needed (Rec.709 signal with no look).
    public static func displayLUT(signal: ColorEncoding,
                                  look: Look,
                                  gamma: ViewTransform.DisplayGamma = .srgb,
                                  size: Int = 33) -> LUT3D? {
        switch look {
        case .none:
            if signal == .rec709 { return nil }
            return LUT3D(size: size) { ViewTransform.display(from: $0, encoding: signal, gamma: gamma) }

        case .recipe(let recipe):
            let renderer = FilmRenderer(recipe: recipe)
            return LUT3D(size: size) { rgb in
                let neutral = ViewTransform.display(from: rgb, encoding: signal, gamma: .srgb)
                let styled = renderer.apply(neutral)
                return regamma(styled, to: gamma)
            }

        case .userLUT(let user):
            return LUT3D(size: size) { rgb in
                let inLUTSpace = ColorEncoding.convert(rgb, from: signal, to: user.input).clamped()
                return user.lut.sample(inLUTSpace).clamped()
            }
        }
    }

    /// sRGB-encoded display colour → the requested display gamma.
    private static func regamma(_ srgb: Vec3, to gamma: ViewTransform.DisplayGamma) -> Vec3 {
        switch gamma {
        case .srgb:
            return srgb
        case .gamma24:
            return srgb.map { gamma.encode(TransferFunction.srgbDecode($0)) }
        }
    }

    /// Scene-linear matrix for the analytic (LUT-free) log transcode: `source` gamut → `target` gamut.
    public static func gamutMatrix(from source: ColorEncoding, to target: ColorEncoding) -> Mat3 {
        Gamut.conversion(from: source.gamut, to: target.gamut)
    }
}
