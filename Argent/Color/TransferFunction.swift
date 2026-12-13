import Foundation

/// A camera log curve written in one generic piecewise form so that the CPU
/// (LUT generation, tests) and the GPU (Shaders.metal `logEncode`) evaluate
/// exactly the same maths:
///
///     x >= cut :  y = a * log2(b * x + c) + d
///     x <  cut :  y = e * x + f                       (toe == .linear)
///                 y = q * (x - r0)^2,  0 below r0      (toe == .appleQuadratic)
///
/// `x` is scene-linear reflectance (18 % grey = 0.18), `y` is the normalised code value.
public struct LogCurve: Equatable, Sendable {
    public enum Toe: Int32, Sendable {
        case linear = 0
        case appleQuadratic = 1
    }

    public var cut: Double
    public var a: Double
    public var b: Double
    public var c: Double
    public var d: Double
    public var e: Double
    public var f: Double
    public var toe: Toe
    public var r0: Double
    public var q: Double

    public init(cut: Double, a: Double, b: Double, c: Double, d: Double,
                e: Double = 0, f: Double = 0, toe: Toe = .linear, r0: Double = 0, q: Double = 0) {
        self.cut = cut
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.e = e
        self.f = f
        self.toe = toe
        self.r0 = r0
        self.q = q
    }

    public func encode(_ x: Double) -> Double {
        if x >= cut {
            return a * log2(b * x + c) + d
        }
        switch toe {
        case .linear:
            return e * x + f
        case .appleQuadratic:
            if x < r0 { return 0 }
            let t = x - r0
            return q * t * t
        }
    }

    public func decode(_ y: Double) -> Double {
        let yCut = a * log2(b * cut + c) + d
        if y >= yCut {
            return (pow(2, (y - d) / a) - c) / b
        }
        switch toe {
        case .linear:
            return (y - f) / e
        case .appleQuadratic:
            if y <= 0 { return r0 }
            return (y / q).squareRoot() + r0
        }
    }
}

private let log10of2 = 0.30102999566398119521

public extension LogCurve {
    /// Apple Log / Apple Log 2 (both share this transfer function; Apple Log Profile White Paper).
    static let appleLog = LogCurve(cut: 0.01,
                                   a: 0.08550479, b: 1, c: 0.00964052, d: 0.69336945,
                                   toe: .appleQuadratic, r0: -0.05641088, q: 47.28711236)

    /// ARRI LogC3, EI 800 (normalised sensor signal form).
    static let arriLogC3 = LogCurve(cut: 0.010591,
                                    a: 0.247190 * log10of2, b: 5.555556, c: 0.052272, d: 0.385537,
                                    e: 5.367655, f: 0.092809)

    /// ARRI LogC4 (ARRI LogC4 Logarithmic Color Space Specification).
    static let arriLogC4: LogCurve = {
        let a = (pow(2.0, 18.0) - 16.0) / 117.45
        let b = (1023.0 - 95.0) / 1023.0
        let c = 95.0 / 1023.0
        let s = (7.0 * log(2.0) * pow(2.0, 7.0 - 14.0 * c / b)) / (a * b)
        let t = (pow(2.0, 14.0 * (-c / b) + 6.0) - 64.0) / a
        return LogCurve(cut: t,
                        a: b / 14.0, b: a, c: 64.0, d: c - 6.0 * b / 14.0,
                        e: 1.0 / s, f: -t / s)
    }()

    /// Sony S-Log3.
    static let sLog3 = LogCurve(cut: 0.01125,
                                a: (261.5 / 1023.0) * log10of2, b: 1.0 / 0.19, c: 0.01 / 0.19, d: 420.0 / 1023.0,
                                e: (171.2102946929 - 95.0) / 0.01125 / 1023.0, f: 95.0 / 1023.0)

    /// Panasonic V-Log.
    static let vLog = LogCurve(cut: 0.01,
                               a: 0.241514 * log10of2, b: 1, c: 0.00873, d: 0.598206,
                               e: 5.6, f: 0.125)

    /// Fujifilm F-Log.
    static let fLog = LogCurve(cut: 0.00089,
                               a: 0.344676 * log10of2, b: 0.555556, c: 0.009468, d: 0.790453,
                               e: 8.735631, f: 0.092864)

    /// Fujifilm F-Log2.
    static let fLog2 = LogCurve(cut: 0.000889,
                                a: 0.245281 * log10of2, b: 5.555556, c: 0.064829, d: 0.384316,
                                e: 8.799461, f: 0.092864)

    /// ACEScct (S-2016-001).
    static let acesCct = LogCurve(cut: 0.0078125,
                                  a: 1.0 / 17.52, b: 1, c: 0, d: 9.72 / 17.52,
                                  e: 10.5402377416545, f: 0.0729055341958355)

    /// Blackmagic DaVinci Intermediate.
    static let davinciIntermediate = LogCurve(cut: 0.00262409,
                                              a: 0.07329248, b: 1, c: 0.0075, d: 7.0 * 0.07329248,
                                              e: 10.44426855, f: 0)

    /// RED Log3G10.
    static let redLog3G10 = LogCurve(cut: -0.01,
                                     a: 0.224282 * log10of2, b: 155.975327, c: 0.01 * 155.975327 + 1.0, d: 0,
                                     e: 15.1927, f: 0.01 * 15.1927)
}

/// Opto-electronic transfer functions the app can read from the camera or write to a file.
public enum TransferFunction: String, Codable, CaseIterable, Sendable {
    case linear
    case srgb
    case rec709
    case gamma24
    case hlg
    case appleLog
    case arriLogC3
    case arriLogC4
    case sLog3
    case vLog
    case fLog
    case fLog2
    case acesCct
    case davinciIntermediate
    case redLog3G10

    /// Generic log parameters, or nil for the display-referred curves.
    public var logCurve: LogCurve? {
        switch self {
        case .appleLog: return .appleLog
        case .arriLogC3: return .arriLogC3
        case .arriLogC4: return .arriLogC4
        case .sLog3: return .sLog3
        case .vLog: return .vLog
        case .fLog: return .fLog
        case .fLog2: return .fLog2
        case .acesCct: return .acesCct
        case .davinciIntermediate: return .davinciIntermediate
        case .redLog3G10: return .redLog3G10
        case .linear, .srgb, .rec709, .gamma24, .hlg: return nil
        }
    }

    public var isLog: Bool { logCurve != nil }

    /// Scene-linear (18 % grey = 0.18) → code value.
    public func encode(_ x: Double) -> Double {
        if let curve = logCurve { return curve.encode(x) }
        switch self {
        case .linear: return x
        case .srgb: return TransferFunction.srgbEncode(x)
        case .rec709: return TransferFunction.rec709Encode(x)
        case .gamma24: return x <= 0 ? 0 : pow(x, 1.0 / 2.4)
        case .hlg: return TransferFunction.hlgEncode(x / TransferFunction.hlgSceneScale)
        default: return x
        }
    }

    /// Code value → scene-linear (18 % grey = 0.18).
    public func decode(_ y: Double) -> Double {
        if let curve = logCurve { return curve.decode(y) }
        switch self {
        case .linear: return y
        case .srgb: return TransferFunction.srgbDecode(y)
        case .rec709: return TransferFunction.rec709Decode(y)
        case .gamma24: return y <= 0 ? 0 : pow(y, 2.4)
        case .hlg: return TransferFunction.hlgDecode(y) * TransferFunction.hlgSceneScale
        default: return y
        }
    }

    // MARK: Display-referred curves

    public static func srgbEncode(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1.0 / 2.4) - 0.055
    }

    public static func srgbDecode(_ y: Double) -> Double {
        if y <= 0 { return 0 }
        return y <= 0.04045 ? y / 12.92 : pow((y + 0.055) / 1.055, 2.4)
    }

    public static func rec709Encode(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        return x < 0.018 ? 4.5 * x : 1.099 * pow(x, 0.45) - 0.099
    }

    public static func rec709Decode(_ y: Double) -> Double {
        if y <= 0 { return 0 }
        return y < 0.081 ? y / 4.5 : pow((y + 0.099) / 1.099, 1.0 / 0.45)
    }

    // MARK: HLG (ARIB STD-B67 / BT.2100)

    private static let hlgA = 0.17883277
    private static let hlgB = 0.28466892
    private static let hlgC = 0.55991073

    /// An 18 % grey card sits at 38 % HLG signal (BT.2408), i.e. E = 0.38² / 3.
    /// This factor rescales HLG's normalised scene light so that grey decodes to 0.18.
    public static let hlgSceneScale = 0.18 / (0.38 * 0.38 / 3.0)

    /// HLG OETF, input normalised scene light E in 0…1.
    public static func hlgEncode(_ e: Double) -> Double {
        if e <= 0 { return 0 }
        return e <= 1.0 / 12.0 ? (3.0 * e).squareRoot() : hlgA * log(12.0 * e - hlgB) + hlgC
    }

    /// HLG inverse OETF, output normalised scene light E in 0…1.
    public static func hlgDecode(_ y: Double) -> Double {
        if y <= 0 { return 0 }
        return y <= 0.5 ? y * y / 3.0 : (exp((y - hlgC) / hlgA) + hlgB) / 12.0
    }
}
