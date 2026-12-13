import Foundation

/// The DNG tags the Sensor RAW engine needs to develop Bayer frames, read from the file that
/// `AVCapturePhoto.fileDataRepresentation()` returns. Parsed here rather than through ImageIO because
/// ImageIO does not expose the lens-shading opcodes. Foundation only, so Tools/run-dng-tests.sh covers it.
public struct DNGMetadata: Equatable, Sendable {
    /// One `GainMap` opcode (DNG 1.3, opcode id 9).
    public struct GainMap: Equatable, Sendable {
        public var top: Int, left: Int, bottom: Int, right: Int
        public var plane: Int, planes: Int
        public var rowPitch: Int, colPitch: Int
        public var pointsV: Int, pointsH: Int
        public var spacingV: Double, spacingH: Double
        public var originV: Double, originH: Double
        public var mapPlanes: Int
        /// pointsV × pointsH × mapPlanes gains, row-major.
        public var gains: [Float]
    }

    /// One `FixVignetteRadial` opcode (DNG 1.3, opcode id 3): gain = 1 + k0·r² + k1·r⁴ + k2·r⁶ + k3·r⁸ + k4·r¹⁰,
    /// r being the distance from the optical centre divided by the distance to the farthest corner.
    /// This, not a GainMap, is how iPhone Bayer DNGs describe lens shading.
    public struct RadialVignette: Equatable, Sendable {
        /// k0 … k4.
        public var k: [Double]
        /// Optical centre in normalised image coordinates, 0…1.
        public var centerX: Double
        public var centerY: Double
    }

    /// Raw image width / height (the IFD holding the CFA data).
    public var width: Int
    public var height: Int
    /// CFAPattern bytes for the 2×2 block, row-major: 0 = red, 1 = green, 2 = blue. Empty if absent.
    public var cfaPattern: [UInt8]
    /// Black level per position of the 2×2 block (row-major). A single value is repeated.
    public var blackLevel: [Double]
    public var whiteLevel: Double
    public var asShotNeutral: Vec3?
    /// XYZ → camera, illuminant 1.
    public var colorMatrix1: Mat3?
    public var colorMatrix2: Mat3?
    public var forwardMatrix1: Mat3?
    public var forwardMatrix2: Mat3?
    public var calibrationIlluminant1: Int?
    public var calibrationIlluminant2: Int?
    /// Stops, 0 if absent.
    public var baselineExposure: Double
    /// From OpcodeList2 (opcode id 9), in file order.
    public var gainMaps: [GainMap]
    /// From OpcodeList3 (opcode id 3). Nil if absent.
    public var vignette: RadialVignette?

    public enum ParseError: Error, Equatable { case notTIFF, truncated, noRawImage }
}

// MARK: - Parsing

private enum Tag {
    static let imageWidth: UInt16 = 256
    static let imageLength: UInt16 = 257
    static let bitsPerSample: UInt16 = 258
    static let photometricInterpretation: UInt16 = 262
    static let subIFDs: UInt16 = 330
    static let cfaRepeatPatternDim: UInt16 = 33421
    static let cfaPattern: UInt16 = 33422
    static let blackLevelRepeatDim: UInt16 = 50713
    static let blackLevel: UInt16 = 50714
    static let whiteLevel: UInt16 = 50717
    static let colorMatrix1: UInt16 = 50721
    static let colorMatrix2: UInt16 = 50722
    static let asShotNeutral: UInt16 = 50728
    static let baselineExposure: UInt16 = 50730
    static let calibrationIlluminant1: UInt16 = 50778
    static let calibrationIlluminant2: UInt16 = 50779
    static let forwardMatrix1: UInt16 = 50964
    static let forwardMatrix2: UInt16 = 50965
    static let opcodeList2: UInt16 = 51009
    static let opcodeList3: UInt16 = 51022
}

/// Double → Int without trapping on NaN, infinity or out-of-range values.
private func exactInt(_ value: Double) -> Int? {
    guard value.isFinite, abs(value) < 9.0e15 else { return nil }
    return Int(value)
}

private struct IFDEntry {
    var type: UInt16
    var count: Int
    /// Absolute offset of the first value.
    var offset: Int
}

private struct IFD {
    var entries: [UInt16: IFDEntry]
    var next: Int
}

/// Bounds-checked reader over a classic TIFF container.
private struct TIFFReader {
    let data: Data
    let base: Int
    let count: Int
    let littleEndian: Bool

    init(_ data: Data) throws {
        self.data = data
        self.base = data.startIndex
        self.count = data.count
        guard count >= 2 else { throw DNGMetadata.ParseError.notTIFF }
        let b0 = data[base]
        let b1 = data[base + 1]
        if b0 == 0x49 && b1 == 0x49 {
            littleEndian = true
        } else if b0 == 0x4D && b1 == 0x4D {
            littleEndian = false
        } else {
            throw DNGMetadata.ParseError.notTIFF
        }
        guard count >= 4 else { throw DNGMetadata.ParseError.truncated }
        // 42 is classic TIFF. BigTIFF (43) is not something the camera writes.
        guard try u16(2) == 42 else { throw DNGMetadata.ParseError.notTIFF }
        guard count >= 8 else { throw DNGMetadata.ParseError.truncated }
    }

    func require(_ offset: Int, _ length: Int) throws {
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else {
            throw DNGMetadata.ParseError.truncated
        }
    }

    func u8(_ o: Int) throws -> UInt8 {
        try require(o, 1)
        return data[base + o]
    }

    func u16(_ o: Int) throws -> UInt16 {
        try require(o, 2)
        let a = UInt16(data[base + o])
        let b = UInt16(data[base + o + 1])
        return littleEndian ? (b << 8 | a) : (a << 8 | b)
    }

    func u32(_ o: Int) throws -> UInt32 {
        try require(o, 4)
        var v: UInt32 = 0
        for i in 0..<4 {
            let byte = UInt32(data[base + o + i])
            v |= littleEndian ? byte << UInt32(8 * i) : byte << UInt32(8 * (3 - i))
        }
        return v
    }

    func u64(_ o: Int) throws -> UInt64 {
        let a = UInt64(try u32(o))
        let b = UInt64(try u32(o + 4))
        return littleEndian ? (b << 32 | a) : (a << 32 | b)
    }

    func int32(_ o: Int) throws -> Int {
        Int(exactly: try u32(o)) ?? Int.max
    }

    static func typeSize(_ type: UInt16) -> Int {
        switch type {
        case 1, 2, 6, 7: return 1          // BYTE, ASCII, SBYTE, UNDEFINED
        case 3, 8: return 2                // SHORT, SSHORT
        case 4, 9, 11, 13: return 4        // LONG, SLONG, FLOAT, IFD
        case 5, 10, 12: return 8           // RATIONAL, SRATIONAL, DOUBLE
        default: return 0
        }
    }

    func ifd(at offset: Int) throws -> IFD {
        // An IFD can never overlap the 8-byte header.
        guard offset >= 8, offset <= count else { throw DNGMetadata.ParseError.truncated }
        let n = Int(try u16(offset))
        try require(offset + 2, n * 12 + 4)
        var entries: [UInt16: IFDEntry] = [:]
        for i in 0..<n {
            let p = offset + 2 + i * 12
            let tag = try u16(p)
            let type = try u16(p + 2)
            let valueCount = try int32(p + 4)
            let size = TIFFReader.typeSize(type)
            guard size > 0 else { continue }
            // Values of four bytes or fewer live in the entry itself.
            let valueOffset = valueCount <= 4 / size ? p + 8 : try int32(p + 8)
            if entries[tag] == nil {
                entries[tag] = IFDEntry(type: type, count: valueCount, offset: valueOffset)
            }
        }
        return IFD(entries: entries, next: try int32(offset + 2 + n * 12))
    }

    /// Up to `limit` values of an entry as doubles. A rational with a zero denominator reads as NaN.
    func values(_ e: IFDEntry, limit: Int) throws -> [Double] {
        let n = Swift.max(0, Swift.min(e.count, limit))
        let size = TIFFReader.typeSize(e.type)
        try require(e.offset, n * size)
        var out: [Double] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let p = e.offset + i * size
            switch e.type {
            case 1, 2, 7:
                out.append(Double(try u8(p)))
            case 6:
                out.append(Double(Int8(bitPattern: try u8(p))))
            case 3:
                out.append(Double(try u16(p)))
            case 8:
                out.append(Double(Int16(bitPattern: try u16(p))))
            case 4, 13:
                out.append(Double(try u32(p)))
            case 9:
                out.append(Double(Int32(bitPattern: try u32(p))))
            case 5:
                let num = Double(try u32(p))
                let den = Double(try u32(p + 4))
                out.append(den == 0 ? .nan : num / den)
            case 10:
                let num = Double(Int32(bitPattern: try u32(p)))
                let den = Double(Int32(bitPattern: try u32(p + 4)))
                out.append(den == 0 ? .nan : num / den)
            case 11:
                out.append(Double(Float(bitPattern: try u32(p))))
            case 12:
                out.append(Double(bitPattern: try u64(p)))
            default:
                break
            }
        }
        return out
    }

    /// The whole payload of a byte-typed entry.
    func bytes(_ e: IFDEntry) throws -> [UInt8] {
        guard TIFFReader.typeSize(e.type) == 1 else { return [] }
        try require(e.offset, e.count)
        return [UInt8](data[(base + e.offset)..<(base + e.offset + e.count)])
    }
}

/// Opcode lists are big-endian whatever the byte order of the file around them.
private struct OpcodeReader {
    let bytes: [UInt8]
    var position = 0
    var end: Int

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
        self.end = bytes.count
    }

    var remaining: Int { end - position }

    mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw DNGMetadata.ParseError.truncated }
        let v = UInt32(bytes[position]) << 24 | UInt32(bytes[position + 1]) << 16
            | UInt32(bytes[position + 2]) << 8 | UInt32(bytes[position + 3])
        position += 4
        return v
    }

    mutating func int() throws -> Int {
        Int(exactly: try u32()) ?? Int.max
    }

    mutating func f32() throws -> Float {
        Float(bitPattern: try u32())
    }

    mutating func f64() throws -> Double {
        let hi = UInt64(try u32())
        let lo = UInt64(try u32())
        return Double(bitPattern: hi << 32 | lo)
    }
}

extension DNGMetadata {
    private static let maxIFDs = 64
    private static let fixVignetteRadialOpcode: UInt32 = 3
    private static let gainMapOpcode: UInt32 = 9

    public static func parse(_ data: Data) throws -> DNGMetadata {
        let reader = try TIFFReader(data)

        // IFD0, its chain and every SubIFD. IFD0 stays first; `seen` stops offset loops.
        var ifds: [IFD] = []
        var offsets = [try reader.int32(4)]
        var seen = Set<Int>()
        var index = 0
        while index < offsets.count, ifds.count < maxIFDs {
            let offset = offsets[index]
            index += 1
            guard seen.insert(offset).inserted else { continue }
            let ifd = try reader.ifd(at: offset)
            ifds.append(ifd)
            if let sub = ifd.entries[Tag.subIFDs] {
                for value in try reader.values(sub, limit: 16) {
                    if let o = exactInt(value), o > 0 { offsets.append(o) }
                }
            }
            if ifd.next > 0 { offsets.append(ifd.next) }
        }

        func firstValue(_ ifd: IFD, _ tag: UInt16) throws -> Double? {
            guard let e = ifd.entries[tag] else { return nil }
            return try reader.values(e, limit: 1).first
        }

        func area(_ ifd: IFD) throws -> Double {
            let w = try firstValue(ifd, Tag.imageWidth) ?? 0
            let h = try firstValue(ifd, Tag.imageLength) ?? 0
            return w.isFinite && h.isFinite ? w * h : 0
        }

        // The raw image is the largest CFA IFD; previews are RGB/YCbCr and ProRAW is LinearRaw (34892).
        // Writers that leave PhotometricInterpretation out are recognised by their CFAPattern.
        var rawIndex: Int?
        var bestArea = -1.0
        for requirePhotometric in [true, false] where rawIndex == nil {
            for (i, ifd) in ifds.enumerated() {
                let photometric = try firstValue(ifd, Tag.photometricInterpretation)
                let isRaw = requirePhotometric
                    ? photometric == 32803
                    : photometric == nil && ifd.entries[Tag.cfaPattern] != nil
                guard isRaw else { continue }
                let a = try area(ifd)
                if a > bestArea {
                    bestArea = a
                    rawIndex = i
                }
            }
        }
        guard let rawIndex else { throw ParseError.noRawImage }
        let raw = ifds[rawIndex]

        // Raw-image tags come from the raw IFD, colour tags from IFD0; each falls back to the other.
        func rawEntry(_ tag: UInt16) -> IFDEntry? { raw.entries[tag] ?? ifds[0].entries[tag] }
        func colorEntry(_ tag: UInt16) -> IFDEntry? {
            if let e = ifds[0].entries[tag] ?? raw.entries[tag] { return e }
            for ifd in ifds {
                if let e = ifd.entries[tag] { return e }
            }
            return nil
        }

        func matrix(_ tag: UInt16) throws -> Mat3? {
            guard let e = colorEntry(tag), e.count == 9 else { return nil }
            let v = try reader.values(e, limit: 9)
            guard v.count == 9, v.allSatisfy({ $0.isFinite }) else { return nil }
            return Mat3(v)
        }

        func illuminant(_ tag: UInt16) throws -> Int? {
            guard let e = colorEntry(tag) else { return nil }
            return try reader.values(e, limit: 1).first.flatMap(exactInt)
        }

        let width = try firstValue(raw, Tag.imageWidth).flatMap(exactInt) ?? 0
        let height = try firstValue(raw, Tag.imageLength).flatMap(exactInt) ?? 0

        var cfa: [UInt8] = []
        if let e = raw.entries[Tag.cfaPattern], e.count == 4 {
            var isTwoByTwo = true
            if let d = raw.entries[Tag.cfaRepeatPatternDim] {
                isTwoByTwo = try reader.values(d, limit: 2) == [2, 2]
            }
            let v = try reader.values(e, limit: 4)
            if isTwoByTwo, v.count == 4, v.allSatisfy({ $0 >= 0 && $0 <= 255 }) {
                cfa = v.map { UInt8($0) }
            }
        }

        var black = [Double](repeating: 0, count: 4)
        if let e = rawEntry(Tag.blackLevel) {
            var rows = 1
            var cols = 1
            if let d = rawEntry(Tag.blackLevelRepeatDim) {
                let dims = try reader.values(d, limit: 2).compactMap(exactInt)
                if dims.count == 2, (1...64).contains(dims[0]), (1...64).contains(dims[1]) {
                    rows = dims[0]
                    cols = dims[1]
                }
            }
            let v = try reader.values(e, limit: rows * cols).map { $0.isFinite ? $0 : 0 }
            if v.count == rows * cols {
                for y in 0..<2 {
                    for x in 0..<2 {
                        black[y * 2 + x] = v[(y % rows) * cols + (x % cols)]
                    }
                }
            } else if let first = v.first {
                black = [Double](repeating: first, count: 4)
            }
        }

        var white = 65535.0
        if let bits = try firstValue(raw, Tag.bitsPerSample).flatMap(exactInt), (1...32).contains(bits) {
            white = pow(2.0, Double(bits)) - 1
        }
        if let e = rawEntry(Tag.whiteLevel), let v = try reader.values(e, limit: 1).first, v.isFinite, v > 0 {
            white = v
        }

        var neutral: Vec3?
        if let e = colorEntry(Tag.asShotNeutral), e.count == 3 {
            let v = try reader.values(e, limit: 3)
            if v.count == 3, v.allSatisfy({ $0.isFinite && $0 > 0 }) {
                neutral = Vec3(v[0], v[1], v[2])
            }
        }

        var exposure = 0.0
        if let e = colorEntry(Tag.baselineExposure), let v = try reader.values(e, limit: 1).first, v.isFinite {
            exposure = v
        }

        // OpcodeList2 works on the mosaic, OpcodeList3 on the demosaiced image. Both shading models are
        // smooth gains over the frame, so the debayer applies either before demosaicing.
        var maps: [GainMap] = []
        if let e = rawEntry(Tag.opcodeList2) {
            try forEachOpcode(in: try reader.bytes(e)) { id, parameters in
                if id == gainMapOpcode { maps.append(try gainMap(&parameters)) }
            }
        }
        var vignette: RadialVignette?
        if let e = rawEntry(Tag.opcodeList3) {
            try forEachOpcode(in: try reader.bytes(e)) { id, parameters in
                if id == fixVignetteRadialOpcode, vignette == nil { vignette = try radialVignette(&parameters) }
            }
        }

        return DNGMetadata(width: width,
                           height: height,
                           cfaPattern: cfa,
                           blackLevel: black,
                           whiteLevel: white,
                           asShotNeutral: neutral,
                           colorMatrix1: try matrix(Tag.colorMatrix1),
                           colorMatrix2: try matrix(Tag.colorMatrix2),
                           forwardMatrix1: try matrix(Tag.forwardMatrix1),
                           forwardMatrix2: try matrix(Tag.forwardMatrix2),
                           calibrationIlluminant1: try illuminant(Tag.calibrationIlluminant1),
                           calibrationIlluminant2: try illuminant(Tag.calibrationIlluminant2),
                           baselineExposure: exposure,
                           gainMaps: maps,
                           vignette: vignette)
    }

    /// Walks an opcode list, handing each opcode's id and a reader confined to its parameter bytes to `body`.
    private static func forEachOpcode(in bytes: [UInt8],
                                      _ body: (UInt32, inout OpcodeReader) throws -> Void) throws {
        guard !bytes.isEmpty else { return }
        var reader = OpcodeReader(bytes)
        let opcodeCount = try reader.u32()
        for _ in 0..<opcodeCount {
            let id = try reader.u32()
            _ = try reader.u32()                    // DNG version
            _ = try reader.u32()                    // flags
            let size = try reader.int()
            guard size <= reader.remaining else { throw ParseError.truncated }
            let next = reader.position + size
            var parameters = reader
            parameters.end = next
            try body(id, &parameters)
            reader.position = next
        }
    }

    private static func radialVignette(_ p: inout OpcodeReader) throws -> RadialVignette {
        var k: [Double] = []
        for _ in 0..<5 { k.append(try p.f64()) }
        let centerX = try p.f64()
        let centerY = try p.f64()
        return RadialVignette(k: k, centerX: centerX, centerY: centerY)
    }

    private static func gainMap(_ p: inout OpcodeReader) throws -> GainMap {
        let top = try p.int(), left = try p.int(), bottom = try p.int(), right = try p.int()
        let plane = try p.int(), planes = try p.int()
        let rowPitch = try p.int(), colPitch = try p.int()
        let pointsV = try p.int(), pointsH = try p.int()
        let spacingV = try p.f64(), spacingH = try p.f64()
        let originV = try p.f64(), originH = try p.f64()
        let mapPlanes = try p.int()

        // The gain count is checked against the bytes that are really there before anything is allocated.
        let (rowsByCols, overflow1) = pointsV.multipliedReportingOverflow(by: pointsH)
        let (total, overflow2) = rowsByCols.multipliedReportingOverflow(by: mapPlanes)
        guard !overflow1, !overflow2, total >= 0, total <= p.remaining / 4 else { throw ParseError.truncated }
        var gains: [Float] = []
        gains.reserveCapacity(total)
        for _ in 0..<total { gains.append(try p.f32()) }

        return GainMap(top: top, left: left, bottom: bottom, right: right,
                       plane: plane, planes: planes,
                       rowPitch: rowPitch, colPitch: colPitch,
                       pointsV: pointsV, pointsH: pointsH,
                       spacingV: spacingV, spacingH: spacingH,
                       originV: originV, originH: originH,
                       mapPlanes: mapPlanes, gains: gains)
    }
}

// MARK: - Colour

extension DNGMetadata {
    /// Colour temperature of an EXIF LightSource code, as used by CalibrationIlluminant1/2.
    static func kelvin(forIlluminant code: Int) -> Double? {
        switch code {
        case 17: return 2856            // Standard light A
        case 3: return 2850             // Tungsten
        case 24: return 3200            // ISO studio tungsten
        case 23: return 5003            // D50
        case 20: return 5503            // D55
        case 1, 4, 9, 18: return 5500   // Daylight, flash, fine weather, standard light B
        case 21: return 6504            // D65
        case 10, 19: return 6500        // Cloudy, standard light C
        case 22: return 7504            // D75
        case 11: return 7500            // Shade
        case 12: return 6400            // Daylight fluorescent
        case 13: return 5050            // Day white fluorescent
        case 2, 14: return 4150         // Fluorescent, cool white fluorescent
        case 15: return 3525            // White fluorescent
        case 16: return 2925            // Warm white fluorescent
        default: return nil
        }
    }

    /// McCamy's approximation, good to a few kelvin between 2000 K and 12500 K.
    static func correlatedColorTemperature(x: Double, y: Double) -> Double? {
        let d = 0.1858 - y
        guard x.isFinite, y.isFinite, abs(d) > 1e-9 else { return nil }
        let n = (x - 0.3320) / d
        let t = 449 * n * n * n + 3525 * n * n + 6823.3 * n + 5520.33
        return t.isFinite ? Swift.min(Swift.max(t, 1500), 25000) : nil
    }

    /// White-balance multipliers for the raw samples (R, G, B) = 1 / AsShotNeutral, normalised so green = 1.
    /// (1, 1, 1) if unknown.
    public func whiteBalanceGains() -> Vec3 {
        guard let n = asShotNeutral, n.x > 0, n.y > 0, n.z > 0 else { return .one }
        return Vec3(n.y / n.x, 1, n.y / n.z)
    }

    private var calibrationKelvins: (Double, Double)? {
        guard let c1 = calibrationIlluminant1, let c2 = calibrationIlluminant2,
              let t1 = DNGMetadata.kelvin(forIlluminant: c1),
              let t2 = DNGMetadata.kelvin(forIlluminant: c2),
              abs(t1 - t2) > 1 else { return nil }
        return (t1, t2)
    }

    /// XYZ → camera for a scene illuminant of `kelvin`: the two calibrations mixed linearly in 1/T.
    /// With no usable temperature this is the calibration nearest D65.
    private func colorMatrix(forKelvin kelvin: Double?) -> Mat3? {
        guard let m1 = colorMatrix1 else { return colorMatrix2 }
        guard let m2 = colorMatrix2 else { return m1 }
        guard let (t1, t2) = calibrationKelvins else { return m2 }
        guard let t = kelvin, t.isFinite, t > 0 else {
            return abs(t1 - 6504) < abs(t2 - 6504) ? m1 : m2
        }
        let g = clamp01((1 / t - 1 / t2) / (1 / t1 - 1 / t2))
        return Mat3((0..<9).map { m1.m[$0] * g + m2.m[$0] * (1 - g) })
    }

    private static func chromaticity(_ xyz: Vec3) -> Chromaticity? {
        let sum = xyz.x + xyz.y + xyz.z
        guard sum.isFinite, sum > 1e-9, xyz.x > 0, xyz.y > 0 else { return nil }
        return Chromaticity(xyz.x / sum, xyz.y / sum)
    }

    private static func invertible(_ m: Mat3) -> Bool {
        m.m.allSatisfy { $0.isFinite } && abs(m.determinant) > 1e-12
    }

    /// Scene colour temperature implied by AsShotNeutral. The matrix depends on the temperature and the
    /// temperature on the matrix, so this iterates to the fixed point as the DNG specification describes.
    func estimatedSceneKelvin() -> Double? {
        guard let n = asShotNeutral else { return nil }
        var t = 5003.0
        var found = false
        for _ in 0..<32 {
            guard let cm = colorMatrix(forKelvin: t), DNGMetadata.invertible(cm),
                  let xy = DNGMetadata.chromaticity(cm.inverse * n),
                  let next = DNGMetadata.correlatedColorTemperature(x: xy.x, y: xy.y) else { return nil }
            found = true
            let done = abs(next - t) < 0.5
            t = next
            if done { break }
        }
        return found ? t : nil
    }

    /// Matrix taking WHITE-BALANCED camera RGB to scene-linear RGB in `target` (DNG specification, ColorMatrix path):
    /// CM = ColorMatrix1/2 interpolated by inverse colour temperature, n = AsShotNeutral, scene white = CM⁻¹ · n,
    /// result = target.fromXYZ · Bradford(scene white → target white) · CM⁻¹ · diag(n), scaled so that a
    /// white-balanced (1, 1, 1) lands on exactly (1, 1, 1).
    ///
    /// `sceneKelvin` is the camera's current white-balance temperature. When nil it is estimated from
    /// AsShotNeutral, and failing that the calibration nearest D65 is used.
    public func cameraToTargetMatrix(target: Gamut, sceneKelvin: Double?) -> Mat3 {
        // Without a colour matrix the sensor is taken to be Rec.709-like, the least wrong assumption.
        let fallback = Gamut.conversion(from: .rec709, to: target)
        let kelvin = sceneKelvin ?? estimatedSceneKelvin()
        guard let cm = colorMatrix(forKelvin: kelvin), DNGMetadata.invertible(cm) else { return fallback }

        let n = asShotNeutral ?? .one
        let cameraToXYZ = cm.inverse
        var adaptation = Mat3.identity
        if let white = DNGMetadata.chromaticity(cameraToXYZ * n) {
            let bradford = Gamut.bradford(from: white, to: target.w)
            if bradford.m.allSatisfy({ $0.isFinite }) { adaptation = bradford }
        }
        var m = target.fromXYZ * adaptation * cameraToXYZ * Mat3.diagonal(n)

        // Every row sums to the luminance of the scene white; dividing it out makes neutral exactly neutral.
        for r in 0..<3 {
            let sum = m[r, 0] + m[r, 1] + m[r, 2]
            guard sum > 1e-9 else { return fallback }
            for c in 0..<3 { m[r, c] /= sum }
        }
        return m.m.allSatisfy({ $0.isFinite }) ? m : fallback
    }
}

// MARK: - Lens shading

private extension DNGMetadata.GainMap {
    /// A map the Bayer plane can use: it addresses image plane 0 and its dimensions agree with its data.
    var isUsable: Bool {
        guard plane == 0, planes >= 1, mapPlanes >= 1, pointsV >= 1, pointsH >= 1,
              rowPitch >= 1, colPitch >= 1, top >= 0, left >= 0, bottom > top, right > left else { return false }
        let (a, o1) = pointsV.multipliedReportingOverflow(by: pointsH)
        let (b, o2) = a.multipliedReportingOverflow(by: mapPlanes)
        return !o1 && !o2 && b == gains.count
    }

    /// Whether the map touches the Bayer position (py, px) of the 2×2 block.
    /// An even pitch keeps the parity of `top` / `left`; an odd pitch reaches both.
    func covers(py: Int, px: Int) -> Bool {
        (rowPitch % 2 == 1 || top % 2 == py) && (colPitch % 2 == 1 || left % 2 == px)
    }

    private func sample(_ v: Int, _ h: Int) -> Double {
        let g = Double(gains[(v * pointsH + h) * mapPlanes])
        return g.isFinite ? g : 1
    }

    private static func mapCoordinate(_ relative: Double, origin: Double, spacing: Double, points: Int) -> Double {
        guard points > 1, spacing > 0 else { return 0 }
        let f = (relative - origin) / spacing
        guard f.isFinite else { return 0 }
        return Swift.min(Swift.max(f, 0), Double(points - 1))
    }

    /// Gain at a continuous raw-image position (pixel centres at +0.5). Positions outside the area return 1.
    func gain(row y: Double, column x: Double) -> Double {
        // One pitch of slack so the image edge still reads the edge of a map that starts at row/column 1.
        let slackV = Double(rowPitch), slackH = Double(colPitch)
        guard y >= Double(top) - slackV, y <= Double(bottom) + slackV,
              x >= Double(left) - slackH, x <= Double(right) + slackH else { return 1 }
        let relV = clamp01((y - Double(top)) / Double(bottom - top))
        let relH = clamp01((x - Double(left)) / Double(right - left))
        let fv = DNGMetadata.GainMap.mapCoordinate(relV, origin: originV, spacing: spacingV, points: pointsV)
        let fh = DNGMetadata.GainMap.mapCoordinate(relH, origin: originH, spacing: spacingH, points: pointsH)
        let v0 = Int(fv), h0 = Int(fh)
        let v1 = Swift.min(v0 + 1, pointsV - 1), h1 = Swift.min(h0 + 1, pointsH - 1)
        let tv = fv - Double(v0), th = fh - Double(h0)
        let upper = lerp(sample(v0, h0), sample(v0, h1), th)
        let lower = lerp(sample(v1, h0), sample(v1, h1), th)
        return lerp(upper, lower, tv)
    }
}

private extension DNGMetadata.RadialVignette {
    var isUsable: Bool {
        k.count == 5 && k.allSatisfy { $0.isFinite } && centerX.isFinite && centerY.isFinite
    }

    /// Gain at a continuous image position inside a `width` × `height` frame.
    func gain(row y: Double, column x: Double, width: Double, height: Double) -> Double {
        let cx = centerX * width
        let cy = centerY * height
        let mx = Swift.max(abs(cx), abs(width - cx))
        let my = Swift.max(abs(cy), abs(height - cy))
        let m2 = mx * mx + my * my
        guard m2 > 0 else { return 1 }
        let r2 = ((x - cx) * (x - cx) + (y - cy) * (y - cy)) / m2
        return 1 + r2 * (k[0] + r2 * (k[1] + r2 * (k[2] + r2 * (k[3] + r2 * k[4]))))
    }
}

extension DNGMetadata {
    private var usableGainMaps: [GainMap] { gainMaps.filter { $0.isUsable } }
    private var usableVignette: RadialVignette? { vignette.flatMap { $0.isUsable ? $0 : nil } }

    /// Grid size for `lensShadingGrid`: the finest GainMap's own point counts, capped at the given maximum.
    /// A radial vignette has no native resolution and takes the maximum.
    func shadingGridSize(maxColumns: Int, maxRows: Int) -> (columns: Int, rows: Int)? {
        guard maxColumns > 0, maxRows > 0 else { return nil }
        if usableVignette != nil { return (maxColumns, maxRows) }
        let maps = usableGainMaps
        guard let columns = maps.map({ $0.pointsH }).max(), let rows = maps.map({ $0.pointsV }).max() else {
            return nil
        }
        return (Swift.min(columns, maxColumns), Swift.min(rows, maxRows))
    }

    /// Lens-shading gains resampled to a common grid with four planes (one per 2×2 Bayer position, index y*2+x),
    /// row-major, interleaved (`rows × columns × 4`). Nil when the file has neither usable GainMap opcodes
    /// nor a radial vignette.
    ///
    /// Grid node (r, c) sits at the normalised frame position (c / (columns − 1), r / (rows − 1)), edge to edge,
    /// so the shader samples it with `uv · (size − 1)`. Maps that touch the same Bayer position multiply,
    /// as consecutive opcodes do; a position no map touches keeps gain 1. The radial vignette multiplies
    /// all four positions alike. The gains apply to black-subtracted samples.
    public func lensShadingGrid(columns: Int, rows: Int) -> (columns: Int, rows: Int, gains: [Float])? {
        guard (1...4096).contains(columns), (1...4096).contains(rows) else { return nil }
        let maps = usableGainMaps
        let radial = usableVignette
        guard !maps.isEmpty || radial != nil else { return nil }
        let frameWidth = Double(width > 0 ? width : maps.map { $0.right }.max() ?? 1)
        let frameHeight = Double(height > 0 ? height : maps.map { $0.bottom }.max() ?? 1)

        var out = [Float](repeating: 1, count: rows * columns * 4)
        for r in 0..<rows {
            let y = (rows > 1 ? Double(r) / Double(rows - 1) : 0.5) * frameHeight
            for c in 0..<columns {
                let x = (columns > 1 ? Double(c) / Double(columns - 1) : 0.5) * frameWidth
                let radialGain = radial?.gain(row: y, column: x, width: frameWidth, height: frameHeight) ?? 1
                for position in 0..<4 {
                    var gain = radialGain
                    for map in maps where map.covers(py: position / 2, px: position % 2) {
                        gain *= map.gain(row: y, column: x)
                    }
                    // Corrupt maps must not reach the shader as NaN, infinity or a negative gain.
                    out[(r * columns + c) * 4 + position] = gain.isFinite ? Float(Swift.min(Swift.max(gain, 0), 65536)) : 1
                }
            }
        }
        return (columns, rows, out)
    }
}
