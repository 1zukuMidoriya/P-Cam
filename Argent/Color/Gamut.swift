import Foundation

public struct Chromaticity: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    /// XYZ with Y = 1.
    public var xyz: Vec3 { Vec3(x / y, 1, (1 - x - y) / y) }

    public static let d65 = Chromaticity(0.3127, 0.3290)
    /// ACES white point (approximately D60).
    public static let aces = Chromaticity(0.32168, 0.33767)
    public static let d50 = Chromaticity(0.3457, 0.3585)
}

/// RGB primaries + white point. All values are the published CIE 1931 xy chromaticities.
public struct Gamut: Equatable, Sendable {
    public var name: String
    public var r: Chromaticity
    public var g: Chromaticity
    public var b: Chromaticity
    public var w: Chromaticity

    public init(name: String, r: Chromaticity, g: Chromaticity, b: Chromaticity, w: Chromaticity) {
        self.name = name
        self.r = r
        self.g = g
        self.b = b
        self.w = w
    }

    /// Normalised primary matrix: linear RGB → CIE XYZ (white maps to Y = 1).
    public var toXYZ: Mat3 {
        let p = Mat3(columns: r.xyz, g.xyz, b.xyz)
        let s = p.inverse * w.xyz
        return p * Mat3.diagonal(s)
    }

    public var fromXYZ: Mat3 { toXYZ.inverse }

    /// Luminance weights (Y row of the RGB→XYZ matrix).
    public var lumaWeights: Vec3 {
        let m = toXYZ
        return Vec3(m[1, 0], m[1, 1], m[1, 2])
    }

    /// Linear RGB → linear RGB, with Bradford chromatic adaptation when the white points differ.
    public static func conversion(from src: Gamut, to dst: Gamut) -> Mat3 {
        if src == dst { return .identity }
        if src.w == dst.w {
            return dst.fromXYZ * src.toXYZ
        }
        return dst.fromXYZ * bradford(from: src.w, to: dst.w) * src.toXYZ
    }

    /// Bradford chromatic adaptation matrix in XYZ.
    public static func bradford(from src: Chromaticity, to dst: Chromaticity) -> Mat3 {
        let cat = Mat3([
            0.8951, 0.2664, -0.1614,
            -0.7502, 1.7135, 0.0367,
            0.0389, -0.0685, 1.0296
        ])
        let s = cat * src.xyz
        let d = cat * dst.xyz
        let scale = Mat3.diagonal(Vec3(d.x / s.x, d.y / s.y, d.z / s.z))
        return cat.inverse * scale * cat
    }
}

public extension Gamut {
    static let rec709 = Gamut(name: "Rec.709",
                              r: Chromaticity(0.640, 0.330), g: Chromaticity(0.300, 0.600),
                              b: Chromaticity(0.150, 0.060), w: .d65)

    static let displayP3 = Gamut(name: "Display P3",
                                 r: Chromaticity(0.680, 0.320), g: Chromaticity(0.265, 0.690),
                                 b: Chromaticity(0.150, 0.060), w: .d65)

    static let rec2020 = Gamut(name: "Rec.2020",
                               r: Chromaticity(0.708, 0.292), g: Chromaticity(0.170, 0.797),
                               b: Chromaticity(0.131, 0.046), w: .d65)

    /// Apple Wide Gamut — the primaries of Apple Log 2 (Apple Log 2 Profile White Paper).
    static let appleWideGamut = Gamut(name: "Apple Wide Gamut",
                                      r: Chromaticity(0.725, 0.301), g: Chromaticity(0.221, 0.814),
                                      b: Chromaticity(0.068, -0.076), w: .d65)

    /// ARRI Wide Gamut 3 (LogC3).
    static let arriWideGamut3 = Gamut(name: "ARRI Wide Gamut 3",
                                      r: Chromaticity(0.6840, 0.3130), g: Chromaticity(0.2210, 0.8480),
                                      b: Chromaticity(0.0861, -0.1020), w: .d65)

    /// ARRI Wide Gamut 4 (LogC4).
    static let arriWideGamut4 = Gamut(name: "ARRI Wide Gamut 4",
                                      r: Chromaticity(0.7347, 0.2653), g: Chromaticity(0.1424, 0.8576),
                                      b: Chromaticity(0.0991, -0.0308), w: .d65)

    static let sGamut3 = Gamut(name: "S-Gamut3",
                               r: Chromaticity(0.730, 0.280), g: Chromaticity(0.140, 0.855),
                               b: Chromaticity(0.100, -0.050), w: .d65)

    static let sGamut3Cine = Gamut(name: "S-Gamut3.Cine",
                                   r: Chromaticity(0.766, 0.275), g: Chromaticity(0.225, 0.800),
                                   b: Chromaticity(0.089, -0.087), w: .d65)

    static let vGamut = Gamut(name: "V-Gamut",
                              r: Chromaticity(0.730, 0.280), g: Chromaticity(0.165, 0.840),
                              b: Chromaticity(0.100, -0.030), w: .d65)

    /// F-Gamut shares the Rec.2020 primaries.
    static let fGamut = Gamut(name: "F-Gamut",
                              r: Chromaticity(0.708, 0.292), g: Chromaticity(0.170, 0.797),
                              b: Chromaticity(0.131, 0.046), w: .d65)

    static let fGamutC = Gamut(name: "F-Gamut C",
                               r: Chromaticity(0.7347, 0.2653), g: Chromaticity(0.0263, 0.9737),
                               b: Chromaticity(0.1173, -0.0224), w: .d65)

    static let acesAP0 = Gamut(name: "ACES AP0",
                               r: Chromaticity(0.7347, 0.2653), g: Chromaticity(0.0, 1.0),
                               b: Chromaticity(0.0001, -0.0770), w: .aces)

    static let acesAP1 = Gamut(name: "ACES AP1",
                               r: Chromaticity(0.713, 0.293), g: Chromaticity(0.165, 0.830),
                               b: Chromaticity(0.128, 0.044), w: .aces)

    static let davinciWideGamut = Gamut(name: "DaVinci Wide Gamut",
                                        r: Chromaticity(0.8000, 0.3130), g: Chromaticity(0.1682, 0.9877),
                                        b: Chromaticity(0.0790, -0.1155), w: .d65)

    static let redWideGamutRGB = Gamut(name: "REDWideGamutRGB",
                                       r: Chromaticity(0.780308, 0.304253), g: Chromaticity(0.121595, 1.493994),
                                       b: Chromaticity(0.095612, -0.084589), w: .d65)
}
