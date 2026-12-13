import Foundation

/// A 3D colour lookup table over the unit cube.
/// Storage order matches the .cube file format and Metal/Core Image 3D textures:
/// red varies fastest, then green, then blue.
public struct LUT3D: Equatable, Sendable {
    public let size: Int
    /// `size³ × 3` floats (r, g, b per node).
    public var data: [Float]

    public init(size: Int, data: [Float]) {
        precondition(size >= 2, "LUT size must be at least 2")
        precondition(data.count == size * size * size * 3, "LUT data has the wrong length")
        self.size = size
        self.data = data
    }

    /// Builds a LUT by evaluating `transform` at every node.
    public init(size: Int, _ transform: (Vec3) -> Vec3) {
        precondition(size >= 2, "LUT size must be at least 2")
        var out = [Float](repeating: 0, count: size * size * size * 3)
        let scale = 1.0 / Double(size - 1)
        var i = 0
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let v = transform(Vec3(Double(r) * scale, Double(g) * scale, Double(b) * scale))
                    out[i] = Float(v.x)
                    out[i + 1] = Float(v.y)
                    out[i + 2] = Float(v.z)
                    i += 3
                }
            }
        }
        self.size = size
        self.data = out
    }

    public static func identity(size: Int = 17) -> LUT3D {
        LUT3D(size: size) { $0 }
    }

    @inline(__always)
    private func node(_ r: Int, _ g: Int, _ b: Int) -> Vec3 {
        let i = ((b * size + g) * size + r) * 3
        return Vec3(Double(data[i]), Double(data[i + 1]), Double(data[i + 2]))
    }

    /// Tetrahedral interpolation. Input is clamped to 0…1.
    public func sample(_ rgb: Vec3) -> Vec3 {
        let n = Double(size - 1)
        let x = clamp01(rgb.x) * n
        let y = clamp01(rgb.y) * n
        let z = clamp01(rgb.z) * n
        let x0 = Swift.min(Int(x), size - 2)
        let y0 = Swift.min(Int(y), size - 2)
        let z0 = Swift.min(Int(z), size - 2)
        let fx = x - Double(x0)
        let fy = y - Double(y0)
        let fz = z - Double(z0)

        let c000 = node(x0, y0, z0)
        let c111 = node(x0 + 1, y0 + 1, z0 + 1)

        if fx > fy {
            if fy > fz {
                let c100 = node(x0 + 1, y0, z0)
                let c110 = node(x0 + 1, y0 + 1, z0)
                return c000 * (1 - fx) + c100 * (fx - fy) + c110 * (fy - fz) + c111 * fz
            } else if fx > fz {
                let c100 = node(x0 + 1, y0, z0)
                let c101 = node(x0 + 1, y0, z0 + 1)
                return c000 * (1 - fx) + c100 * (fx - fz) + c101 * (fz - fy) + c111 * fy
            } else {
                let c001 = node(x0, y0, z0 + 1)
                let c101 = node(x0 + 1, y0, z0 + 1)
                return c000 * (1 - fz) + c001 * (fz - fx) + c101 * (fx - fy) + c111 * fy
            }
        } else {
            if fz > fy {
                let c001 = node(x0, y0, z0 + 1)
                let c011 = node(x0, y0 + 1, z0 + 1)
                return c000 * (1 - fz) + c001 * (fz - fy) + c011 * (fy - fx) + c111 * fx
            } else if fz > fx {
                let c010 = node(x0, y0 + 1, z0)
                let c011 = node(x0, y0 + 1, z0 + 1)
                return c000 * (1 - fy) + c010 * (fy - fz) + c011 * (fz - fx) + c111 * fx
            } else {
                let c010 = node(x0, y0 + 1, z0)
                let c110 = node(x0 + 1, y0 + 1, z0)
                return c000 * (1 - fy) + c010 * (fy - fx) + c110 * (fx - fz) + c111 * fz
            }
        }
    }

    /// Returns a LUT that applies `self` first and then `next`.
    public func followed(by next: LUT3D, size outSize: Int? = nil) -> LUT3D {
        let n = outSize ?? Swift.max(size, next.size)
        return LUT3D(size: n) { next.sample(self.sample($0)) }
    }

    /// `size³ × 4` floats with alpha = 1, for RGBA 3D textures and Core Image colour cubes.
    public func rgbaFloats() -> [Float] {
        let count = size * size * size
        var out = [Float](repeating: 1, count: count * 4)
        for i in 0..<count {
            out[i * 4] = data[i * 3]
            out[i * 4 + 1] = data[i * 3 + 1]
            out[i * 4 + 2] = data[i * 3 + 2]
        }
        return out
    }

    // MARK: .cube files

    public enum CubeError: Error, Equatable, CustomStringConvertible {
        case missingSize
        case unsupported1D
        case wrongEntryCount(expected: Int, found: Int)
        case malformedLine(Int)
        case sizeOutOfRange(Int)

        public var description: String {
            switch self {
            case .missingSize: return "The file has no LUT_3D_SIZE line."
            case .unsupported1D: return "1D LUTs are not supported. Export a 3D .cube LUT instead."
            case .wrongEntryCount(let expected, let found):
                return "Expected \(expected) LUT entries but found \(found)."
            case .malformedLine(let line): return "Line \(line) could not be read."
            case .sizeOutOfRange(let size): return "LUT size \(size) is not supported (2–129)."
            }
        }
    }

    /// Serialises to the Adobe/Resolve .cube text format.
    public func cubeFile(title: String) -> String {
        var s = "TITLE \"\(title.replacingOccurrences(of: "\"", with: "'"))\"\n"
        s += "LUT_3D_SIZE \(size)\n"
        s += "DOMAIN_MIN 0.0 0.0 0.0\nDOMAIN_MAX 1.0 1.0 1.0\n"
        s.reserveCapacity(s.count + size * size * size * 30)
        var i = 0
        while i < data.count {
            s += String(format: "%.6f %.6f %.6f\n", Double(data[i]), Double(data[i + 1]), Double(data[i + 2]))
            i += 3
        }
        return s
    }

    /// Parses a 3D .cube file. Non-default input domains are resampled to 0…1.
    public static func parse(cube text: String) throws -> LUT3D {
        var size: Int?
        var domainMin = Vec3.zero
        var domainMax = Vec3.one
        var values: [Float] = []
        var lineNumber = 0

        func numbers(_ parts: [Substring], from index: Int, count: Int) -> [Double]? {
            guard parts.count >= index + count else { return nil }
            var out: [Double] = []
            for k in index..<(index + count) {
                guard let v = Double(parts[k]) else { return nil }
                out.append(v)
            }
            return out
        }

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            lineNumber += 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }
            let keyword = first.uppercased()

            switch keyword {
            case "TITLE":
                continue
            case "LUT_1D_SIZE":
                throw CubeError.unsupported1D
            case "LUT_3D_SIZE":
                guard parts.count >= 2, let n = Int(parts[1]) else { throw CubeError.malformedLine(lineNumber) }
                guard n >= 2 && n <= 129 else { throw CubeError.sizeOutOfRange(n) }
                size = n
                values.reserveCapacity(n * n * n * 3)
            case "DOMAIN_MIN":
                guard let v = numbers(parts, from: 1, count: 3) else { throw CubeError.malformedLine(lineNumber) }
                domainMin = Vec3(v[0], v[1], v[2])
            case "DOMAIN_MAX":
                guard let v = numbers(parts, from: 1, count: 3) else { throw CubeError.malformedLine(lineNumber) }
                domainMax = Vec3(v[0], v[1], v[2])
            case "LUT_3D_INPUT_RANGE":
                guard let v = numbers(parts, from: 1, count: 2) else { throw CubeError.malformedLine(lineNumber) }
                domainMin = Vec3(repeating: v[0])
                domainMax = Vec3(repeating: v[1])
            case "LUT_1D_INPUT_RANGE":
                throw CubeError.unsupported1D
            default:
                guard let v = numbers(parts, from: 0, count: 3) else {
                    // Unknown keyword lines are ignored; malformed numeric lines are errors.
                    if Double(first) != nil { throw CubeError.malformedLine(lineNumber) }
                    continue
                }
                values.append(Float(v[0]))
                values.append(Float(v[1]))
                values.append(Float(v[2]))
            }
        }

        guard let n = size else { throw CubeError.missingSize }
        let expected = n * n * n
        guard values.count == expected * 3 else {
            throw CubeError.wrongEntryCount(expected: expected, found: values.count / 3)
        }
        let lut = LUT3D(size: n, data: values)
        if domainMin == .zero && domainMax == .one {
            return lut
        }
        // Resample so that the stored table always covers the 0…1 domain.
        let span = domainMax - domainMin
        return LUT3D(size: n) { p in
            let q = Vec3(span.x != 0 ? (p.x - domainMin.x) / span.x : 0,
                         span.y != 0 ? (p.y - domainMin.y) / span.y : 0,
                         span.z != 0 ? (p.z - domainMin.z) / span.z : 0)
            return lut.sample(q)
        }
    }
}
