import Foundation

/// Neutral scene-referred → display-referred rendering used for monitoring log/RAW footage
/// and as the starting point of every film recipe.
public enum ViewTransform {
    public enum DisplayGamma: Sendable {
        /// sRGB piecewise curve (on-device preview, photos).
        case srgb
        /// Pure 2.4 power (Rec.709 video deliverables, BT.1886 displays).
        case gamma24

        public func encode(_ x: Double) -> Double {
            switch self {
            case .srgb: return TransferFunction.srgbEncode(x)
            case .gamma24: return x <= 0 ? 0 : pow(x, 1.0 / 2.4)
            }
        }
    }

    /// Contrast of the filmic curve.
    private static let exponent = 1.3
    /// Display-linear level that 18 % scene grey lands on.
    private static let displayGrey = 0.115
    private static let pivot: Double = {
        // Solve x^n / (x^n + s^n) = displayGrey at x = 0.18 for s.
        0.18 * pow((1.0 - displayGrey) / displayGrey, 1.0 / exponent)
    }()

    /// Filmic tone curve: scene-linear (0.18 grey) → display-linear 0…1 with a smooth shoulder.
    public static func toneMap(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        let xn = pow(x, exponent)
        return xn / (xn + pow(pivot, exponent))
    }

    /// Pulls out-of-gamut colours back inside by desaturating toward their luminance.
    public static func compressToGamut(_ rgb: Vec3, luma: Vec3) -> Vec3 {
        let mn = rgb.minComponent
        if mn >= 0 { return rgb }
        let y = rgb.dot(luma)
        if y <= 0 { return .zero }
        let t = y / (y - mn)
        return Vec3(y + (rgb.x - y) * t, y + (rgb.y - y) * t, y + (rgb.z - y) * t)
    }

    /// Code values in `encoding` → neutral display-referred Rec.709 RGB, gamma encoded.
    public static func display(from rgb: Vec3, encoding: ColorEncoding, gamma: DisplayGamma = .srgb) -> Vec3 {
        if encoding == .rec709 {
            // Already display-referred by the camera; show it as shot.
            return rgb.clamped()
        }
        let scene = encoding.decode(rgb)
        let toRec709 = Gamut.conversion(from: encoding.gamut, to: .rec709)
        let lin709 = compressToGamut(toRec709 * scene, luma: Gamut.rec709.lumaWeights)
        return lin709.map { gamma.encode(toneMap($0)) }.clamped()
    }
}
