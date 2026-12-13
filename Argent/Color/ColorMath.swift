import Foundation

// Pure-Swift colour maths. No Apple-only imports in this folder so the whole
// colour module can be unit-tested on any platform (see Tools/run-color-tests.sh).

public struct Vec3: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    public init(repeating v: Double) {
        self.init(v, v, v)
    }

    public static let zero = Vec3(0, 0, 0)
    public static let one = Vec3(1, 1, 1)

    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x * b.x, a.y * b.y, a.z * b.z) }
    public static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public static func * (s: Double, a: Vec3) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public static func / (a: Vec3, s: Double) -> Vec3 { Vec3(a.x / s, a.y / s, a.z / s) }

    public func map(_ f: (Double) -> Double) -> Vec3 { Vec3(f(x), f(y), f(z)) }
    public func dot(_ o: Vec3) -> Double { x * o.x + y * o.y + z * o.z }
    public var maxComponent: Double { Swift.max(x, Swift.max(y, z)) }
    public var minComponent: Double { Swift.min(x, Swift.min(y, z)) }

    public func clamped(_ lo: Double = 0, _ hi: Double = 1) -> Vec3 {
        map { Swift.min(Swift.max($0, lo), hi) }
    }

    public static func mix(_ a: Vec3, _ b: Vec3, _ t: Double) -> Vec3 {
        a + (b - a) * t
    }
}

/// 3×3 matrix, row-major.
public struct Mat3: Equatable, Sendable {
    public var m: [Double]

    public init(_ m: [Double]) {
        precondition(m.count == 9, "Mat3 needs 9 values")
        self.m = m
    }

    public init(rows r0: Vec3, _ r1: Vec3, _ r2: Vec3) {
        self.m = [r0.x, r0.y, r0.z, r1.x, r1.y, r1.z, r2.x, r2.y, r2.z]
    }

    public init(columns c0: Vec3, _ c1: Vec3, _ c2: Vec3) {
        self.m = [c0.x, c1.x, c2.x, c0.y, c1.y, c2.y, c0.z, c1.z, c2.z]
    }

    public static let identity = Mat3([1, 0, 0, 0, 1, 0, 0, 0, 1])

    public static func diagonal(_ v: Vec3) -> Mat3 {
        Mat3([v.x, 0, 0, 0, v.y, 0, 0, 0, v.z])
    }

    public subscript(row: Int, col: Int) -> Double {
        get { m[row * 3 + col] }
        set { m[row * 3 + col] = newValue }
    }

    public static func * (a: Mat3, v: Vec3) -> Vec3 {
        Vec3(a.m[0] * v.x + a.m[1] * v.y + a.m[2] * v.z,
             a.m[3] * v.x + a.m[4] * v.y + a.m[5] * v.z,
             a.m[6] * v.x + a.m[7] * v.y + a.m[8] * v.z)
    }

    public static func * (a: Mat3, b: Mat3) -> Mat3 {
        var out = [Double](repeating: 0, count: 9)
        for r in 0..<3 {
            for c in 0..<3 {
                var s = 0.0
                for k in 0..<3 { s += a.m[r * 3 + k] * b.m[k * 3 + c] }
                out[r * 3 + c] = s
            }
        }
        return Mat3(out)
    }

    public static func * (a: Mat3, s: Double) -> Mat3 {
        Mat3(a.m.map { $0 * s })
    }

    public var determinant: Double {
        m[0] * (m[4] * m[8] - m[5] * m[7])
            - m[1] * (m[3] * m[8] - m[5] * m[6])
            + m[2] * (m[3] * m[7] - m[4] * m[6])
    }

    public var transposed: Mat3 {
        Mat3([m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]])
    }

    /// Inverse. Returns identity for a singular matrix (never expected for colour matrices).
    public var inverse: Mat3 {
        let d = determinant
        guard abs(d) > 1e-14 else { return .identity }
        let i = 1.0 / d
        return Mat3([
            (m[4] * m[8] - m[5] * m[7]) * i,
            (m[2] * m[7] - m[1] * m[8]) * i,
            (m[1] * m[5] - m[2] * m[4]) * i,
            (m[5] * m[6] - m[3] * m[8]) * i,
            (m[0] * m[8] - m[2] * m[6]) * i,
            (m[2] * m[3] - m[0] * m[5]) * i,
            (m[3] * m[7] - m[4] * m[6]) * i,
            (m[1] * m[6] - m[0] * m[7]) * i,
            (m[0] * m[4] - m[1] * m[3]) * i
        ])
    }

    /// Row-major floats (for shader uniforms that are filled row by row).
    public var floats: [Float] { m.map { Float($0) } }
}

@inline(__always)
public func clamp01(_ v: Double) -> Double { Swift.min(Swift.max(v, 0), 1) }

@inline(__always)
public func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

/// Hermite smoothstep.
@inline(__always)
public func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    guard e1 != e0 else { return x < e0 ? 0 : 1 }
    let t = clamp01((x - e0) / (e1 - e0))
    return t * t * (3 - 2 * t)
}
