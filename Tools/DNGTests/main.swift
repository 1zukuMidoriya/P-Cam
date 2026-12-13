import Foundation

// Stand-alone checks for DNGMetadata, the parser behind the Sensor RAW engine.
// Run with Tools/run-dng-tests.sh. Pass DNG paths as arguments to also parse real files,
// print what they hold and sanity-check them:  Tools/run-dng-tests.sh ~/IMG_0001.DNG

var failures = 0
var checks = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() {
        failures += 1
        print("FAIL: \(message)")
    }
}

func close(_ a: Double, _ b: Double, _ tol: Double) -> Bool { abs(a - b) <= tol }

func close(_ a: Vec3, _ b: Vec3, _ tol: Double) -> Bool {
    close(a.x, b.x, tol) && close(a.y, b.y, tol) && close(a.z, b.z, tol)
}

func close(_ a: Mat3, _ b: Mat3, _ tol: Double) -> Bool {
    zip(a.m, b.m).allSatisfy { close($0, $1, tol) }
}

func parseError(_ data: Data) -> DNGMetadata.ParseError? {
    do {
        _ = try DNGMetadata.parse(data)
        return nil
    } catch let error as DNGMetadata.ParseError {
        return error
    } catch {
        return nil
    }
}

func parsed(_ data: Data) -> DNGMetadata? { try? DNGMetadata.parse(data) }

// MARK: - Synthetic DNG builder

struct Field {
    var tag: UInt16
    var type: UInt16
    var count: UInt32
    /// Value bytes, already in the file's byte order.
    var payload: [UInt8]
}

struct Directory {
    var fields: [Field]
    /// Indices of the directories this one lists as SubIFDs.
    var children: [Int] = []
    /// Index of the directory chained after this one.
    var next: Int?
}

struct Encoder {
    let big: Bool

    func u16(_ v: UInt16) -> [UInt8] {
        big ? [UInt8(v >> 8), UInt8(v & 0xFF)] : [UInt8(v & 0xFF), UInt8(v >> 8)]
    }

    func u32(_ v: UInt32) -> [UInt8] {
        let b = [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        return big ? b : b.reversed()
    }

    func byte(_ tag: UInt16, _ v: [UInt8]) -> Field { Field(tag: tag, type: 1, count: UInt32(v.count), payload: v) }
    func undefined(_ tag: UInt16, _ v: [UInt8]) -> Field { Field(tag: tag, type: 7, count: UInt32(v.count), payload: v) }
    func short(_ tag: UInt16, _ v: [UInt16]) -> Field {
        Field(tag: tag, type: 3, count: UInt32(v.count), payload: v.flatMap(u16))
    }
    func long(_ tag: UInt16, _ v: [UInt32]) -> Field {
        Field(tag: tag, type: 4, count: UInt32(v.count), payload: v.flatMap(u32))
    }
    func rational(_ tag: UInt16, _ v: [(UInt32, UInt32)]) -> Field {
        Field(tag: tag, type: 5, count: UInt32(v.count), payload: v.flatMap { u32($0.0) + u32($0.1) })
    }
    func srational(_ tag: UInt16, _ v: [(Int32, Int32)]) -> Field {
        Field(tag: tag, type: 10, count: UInt32(v.count),
              payload: v.flatMap { u32(UInt32(bitPattern: $0.0)) + u32(UInt32(bitPattern: $0.1)) })
    }
    /// Values rounded to 1e-8, the precision `quantised` reproduces.
    func srational(_ tag: UInt16, _ v: [Double]) -> Field {
        srational(tag, v.map { (Int32(($0 * 1e8).rounded()), Int32(100_000_000)) })
    }

    /// Lays the directories out one after another from offset 8, then the out-of-line values in
    /// directory order and tag order, so the last value of the last directory ends the file.
    func file(_ directories: [Directory]) -> Data {
        var dirs = directories
        var offsets: [Int] = []
        var cursor = 8
        for d in dirs {
            offsets.append(cursor)
            cursor += 2 + 12 * (d.fields.count + (d.children.isEmpty ? 0 : 1)) + 4
        }
        for i in dirs.indices where !dirs[i].children.isEmpty {
            dirs[i].fields.append(long(330, dirs[i].children.map { UInt32(offsets[$0]) }))
        }

        var head: [UInt8] = (big ? [0x4D, 0x4D] : [0x49, 0x49]) + u16(42) + u32(8)
        var values: [UInt8] = []
        let valuesStart = cursor
        for d in dirs {
            let fields = d.fields.sorted { $0.tag < $1.tag }
            head += u16(UInt16(fields.count))
            for f in fields {
                head += u16(f.tag) + u16(f.type) + u32(f.count)
                if f.payload.count <= 4 {
                    head += f.payload + [UInt8](repeating: 0, count: 4 - f.payload.count)
                } else {
                    if values.count % 2 == 1 { values.append(0) }
                    head += u32(UInt32(valuesStart + values.count))
                    values += f.payload
                }
            }
            head += u32(UInt32(d.next.map { offsets[$0] } ?? 0))
        }
        precondition(head.count == valuesStart)
        return Data(head + values)
    }
}

// Opcode lists are big-endian in every file.
func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
func be64(_ v: UInt64) -> [UInt8] { be32(UInt32(v >> 32)) + be32(UInt32(v & 0xFFFF_FFFF)) }
func beDouble(_ v: Double) -> [UInt8] { be64(v.bitPattern) }

func opcode(id: UInt32, parameters: [UInt8]) -> [UInt8] {
    be32(id) + be32(0x0103_0000) + be32(0) + be32(UInt32(parameters.count)) + parameters
}

func gainMapOpcode(_ m: DNGMetadata.GainMap) -> [UInt8] {
    var p: [UInt8] = []
    for v in [m.top, m.left, m.bottom, m.right, m.plane, m.planes, m.rowPitch, m.colPitch, m.pointsV, m.pointsH] {
        p += be32(UInt32(v))
    }
    for v in [m.spacingV, m.spacingH, m.originV, m.originH] { p += beDouble(v) }
    p += be32(UInt32(m.mapPlanes))
    for g in m.gains { p += be32(g.bitPattern) }
    return opcode(id: 9, parameters: p)
}

func vignetteOpcode(_ v: DNGMetadata.RadialVignette) -> [UInt8] {
    opcode(id: 3, parameters: (v.k + [v.centerX, v.centerY]).flatMap(beDouble))
}

func opcodeList(_ opcodes: [[UInt8]]) -> [UInt8] {
    be32(UInt32(opcodes.count)) + opcodes.flatMap { $0 }
}

func quantised(_ v: [Double]) -> Mat3 { Mat3(v.map { ($0 * 1e8).rounded() / 1e8 }) }

// MARK: - Fixtures

let frameWidth = 4032
let frameHeight = 3024

// XYZ → camera under Standard A and D65, in the range iPhone files use.
let matrixA = [1.0872, -0.4568, -0.1468, -0.4629, 1.4161, 0.2815, -0.0258, 0.0995, 0.7301]
let matrixD65 = [0.7368, -0.2173, -0.0873, -0.4603, 1.2249, 0.1974, -0.0821, 0.1363, 0.4730]
let forwardA = [0.6484, 0.2734, 0.0424, 0.2617, 0.9102, -0.1719, 0.0352, -0.3398, 1.1297]
let forwardD65 = [0.5859, 0.2305, 0.1478, 0.2422, 0.8945, -0.1367, 0.0234, -0.2266, 1.0283]

/// Four Bayer-plane maps, 2 × 3 points each, every gain different.
func fixtureGainMaps() -> [DNGMetadata.GainMap] {
    var maps: [DNGMetadata.GainMap] = []
    for (k, origin) in [(0, 0), (0, 1), (1, 0), (1, 1)].enumerated() {
        let b = Float(k)
        maps.append(DNGMetadata.GainMap(top: origin.0, left: origin.1, bottom: frameHeight, right: frameWidth,
                                        plane: 0, planes: 1, rowPitch: 2, colPitch: 2,
                                        pointsV: 2, pointsH: 3, spacingV: 1.0, spacingH: 0.5,
                                        originV: 0, originH: 0, mapPlanes: 1,
                                        gains: [1.5 + b, 1.0 + b, 1.625 + b, 1.75 + b, 1.125 + b, 1.875 + b]))
    }
    return maps
}

let fixtureVignette = DNGMetadata.RadialVignette(k: [0.5, 0.25, 0.125, 0.0625, 0.03125], centerX: 0.5, centerY: 0.5)

/// Layout of the iPhone files that embed a preview: IFD0 is the preview and holds the colour tags,
/// the raw image is a SubIFD. A second, smaller SubIFD checks that the CFA one is picked.
func splitFile(big: Bool) -> Data {
    let e = Encoder(big: big)
    let maps = fixtureGainMaps()
    // A foreign opcode sits between the maps; the list must end on a GainMap for the truncation sweep.
    let list2 = opcodeList([gainMapOpcode(maps[0]), gainMapOpcode(maps[1]),
                            opcode(id: 4, parameters: [UInt8](repeating: 7, count: 20)),
                            gainMapOpcode(maps[2]), gainMapOpcode(maps[3])])
    let list3 = opcodeList([opcode(id: 1, parameters: [UInt8](repeating: 3, count: 12)), vignetteOpcode(fixtureVignette)])

    let ifd0 = Directory(fields: [
        e.long(254, [1]), e.long(256, [852]), e.long(257, [640]), e.short(258, [8, 8, 8]), e.short(262, [6]),
        e.srational(50721, matrixA), e.srational(50722, matrixD65),
        e.rational(50728, [(5234, 10000), (1, 1), (6217, 10000)]),
        e.srational(50730, [(-25, 100)]),
        e.short(50778, [17]), e.short(50779, [21]),
        e.srational(50964, forwardA), e.srational(50965, forwardD65)
    ], children: [1, 2])
    let preview = Directory(fields: [
        e.long(254, [1]), e.long(256, [8064]), e.long(257, [6048]), e.short(258, [8, 8, 8]), e.short(262, [2])
    ])
    let raw = Directory(fields: [
        e.long(254, [0]), e.long(256, [UInt32(frameWidth)]), e.long(257, [UInt32(frameHeight)]),
        e.short(258, [16]), e.short(262, [32803]),
        e.short(33421, [2, 2]), e.byte(33422, [0, 1, 1, 2]),
        e.short(50713, [2, 2]), e.rational(50714, [(2112, 4), (2113, 4), (2114, 4), (2115, 4)]),
        e.short(50717, [4095]),
        e.undefined(51022, list3),
        e.undefined(51009, list2)
    ])
    return e.file([ifd0, preview, raw])
}

/// Layout of the iPhone files without a preview: the raw image is IFD0 and holds everything.
func flatFile(big: Bool) -> Data {
    let e = Encoder(big: big)
    return e.file([Directory(fields: [
        e.long(254, [0]), e.short(256, [4000]), e.short(257, [3000]), e.short(258, [14]), e.short(262, [32803]),
        e.short(33421, [2, 2]), e.byte(33422, [2, 1, 1, 0]),
        e.short(50714, [528]), e.long(50717, [16383]),
        e.srational(50722, matrixD65), e.short(50779, [21])
    ])])
}

/// The raw image is the second IFD of the chain, has no PhotometricInterpretation and holds the colour tags.
func chainedFile(big: Bool) -> Data {
    let e = Encoder(big: big)
    let first = Directory(fields: [
        e.long(254, [1]), e.long(256, [320]), e.long(257, [240]), e.short(258, [8, 8, 8]), e.short(262, [2])
    ], next: 1)
    let raw = Directory(fields: [
        e.long(256, [6000]), e.long(257, [4000]), e.short(258, [12]),
        e.short(33421, [2, 2]), e.byte(33422, [1, 2, 0, 1]),
        e.short(50713, [1, 2]), e.short(50714, [64, 68]),
        e.srational(50721, matrixA), e.short(50778, [17]),
        e.rational(50728, [(3, 4), (1, 1), (1, 2)])
    ])
    return e.file([first, raw])
}

/// One directory with the given fields on top of a minimal CFA image.
func minimalFile(big: Bool = false, _ extra: (Encoder) -> [Field]) -> Data {
    let e = Encoder(big: big)
    var fields = [e.long(256, [64]), e.long(257, [48]), e.short(262, [32803]),
                  e.short(33421, [2, 2]), e.byte(33422, [0, 1, 1, 2])]
    let added = extra(e)
    fields.removeAll { f in added.contains { $0.tag == f.tag } }
    return e.file([Directory(fields: fields + added)])
}

/// Metadata built directly, for the colour and shading maths.
func blank() -> DNGMetadata {
    DNGMetadata(width: frameWidth, height: frameHeight, cfaPattern: [0, 1, 1, 2],
                blackLevel: [0, 0, 0, 0], whiteLevel: 4095,
                asShotNeutral: nil, colorMatrix1: nil, colorMatrix2: nil,
                forwardMatrix1: nil, forwardMatrix2: nil,
                calibrationIlluminant1: nil, calibrationIlluminant2: nil,
                baselineExposure: 0, gainMaps: [], vignette: nil)
}

// MARK: - Parsing: every field, both byte orders, three layouts

for big in [false, true] {
    let order = big ? "MM" : "II"

    if let m = parsed(splitFile(big: big)) {
        expect(m.width == frameWidth && m.height == frameHeight, "\(order) split: raw size is the CFA SubIFD's")
        expect(m.cfaPattern == [0, 1, 1, 2], "\(order) split: CFAPattern")
        expect(m.blackLevel == [528, 528.25, 528.5, 528.75], "\(order) split: 2×2 rational BlackLevel, got \(m.blackLevel)")
        expect(m.whiteLevel == 4095, "\(order) split: WhiteLevel")
        expect(m.asShotNeutral == Vec3(0.5234, 1, 0.6217), "\(order) split: AsShotNeutral")
        expect(m.colorMatrix1 == quantised(matrixA), "\(order) split: ColorMatrix1")
        expect(m.colorMatrix2 == quantised(matrixD65), "\(order) split: ColorMatrix2")
        expect(m.forwardMatrix1 == quantised(forwardA), "\(order) split: ForwardMatrix1")
        expect(m.forwardMatrix2 == quantised(forwardD65), "\(order) split: ForwardMatrix2")
        expect(m.calibrationIlluminant1 == 17 && m.calibrationIlluminant2 == 21, "\(order) split: illuminants")
        expect(m.baselineExposure == -0.25, "\(order) split: BaselineExposure")
        expect(m.gainMaps == fixtureGainMaps(), "\(order) split: four GainMaps round-trip, foreign opcode skipped")
        expect(m.vignette == fixtureVignette, "\(order) split: FixVignetteRadial round-trips")
    } else {
        expect(false, "\(order) split file parses")
    }

    if let m = parsed(flatFile(big: big)) {
        expect(m.width == 4000 && m.height == 3000, "\(order) flat: size from SHORT tags")
        expect(m.cfaPattern == [2, 1, 1, 0], "\(order) flat: CFAPattern")
        expect(m.blackLevel == [528, 528, 528, 528], "\(order) flat: single BlackLevel repeated")
        expect(m.whiteLevel == 16383, "\(order) flat: LONG WhiteLevel")
        expect(m.asShotNeutral == nil, "\(order) flat: no AsShotNeutral")
        expect(m.colorMatrix1 == nil && m.colorMatrix2 == quantised(matrixD65), "\(order) flat: only ColorMatrix2")
        expect(m.forwardMatrix1 == nil && m.forwardMatrix2 == nil, "\(order) flat: no forward matrices")
        expect(m.calibrationIlluminant1 == nil && m.calibrationIlluminant2 == 21, "\(order) flat: illuminants")
        expect(m.baselineExposure == 0, "\(order) flat: BaselineExposure defaults to 0")
        expect(m.gainMaps.isEmpty && m.vignette == nil, "\(order) flat: no opcodes")
        expect(m.lensShadingGrid(columns: 33, rows: 25) == nil, "\(order) flat: no shading grid")
        expect(m.whiteBalanceGains() == .one, "\(order) flat: unknown white balance is unity")
    } else {
        expect(false, "\(order) flat file parses")
    }

    if let m = parsed(chainedFile(big: big)) {
        expect(m.width == 6000 && m.height == 4000, "\(order) chained: raw is the IFD with a CFAPattern")
        expect(m.cfaPattern == [1, 2, 0, 1], "\(order) chained: CFAPattern")
        expect(m.blackLevel == [64, 68, 64, 68], "\(order) chained: 1×2 BlackLevel repeats down the rows")
        expect(m.whiteLevel == 4095, "\(order) chained: WhiteLevel falls back to BitsPerSample")
        expect(m.asShotNeutral == Vec3(0.75, 1, 0.5), "\(order) chained: colour tags found outside IFD0")
        expect(m.colorMatrix1 == quantised(matrixA) && m.colorMatrix2 == nil, "\(order) chained: ColorMatrix1")
        expect(m.calibrationIlluminant1 == 17, "\(order) chained: illuminant")
    } else {
        expect(false, "\(order) chained file parses")
    }
}

// A Data slice does not start at index 0.
do {
    let file = splitFile(big: true)
    let padded = Data([0xAA, 0xBB, 0xCC]) + file
    let slice = padded[3...]
    expect(slice.startIndex == 3, "slice keeps its offset")
    expect(parsed(slice) == parsed(file), "a Data slice parses like the whole")
}

// MARK: - Parsing: tag variants

do {
    let twoByOne = parsed(minimalFile { e in [e.short(50713, [2, 1]), e.short(50714, [10, 20])] })
    expect(twoByOne?.blackLevel == [10, 10, 20, 20], "2×1 BlackLevel repeats along the columns")

    let none = parsed(minimalFile { _ in [] })
    expect(none?.blackLevel == [0, 0, 0, 0], "BlackLevel defaults to 0")
    expect(none?.whiteLevel == 65535, "WhiteLevel defaults to 16-bit without BitsPerSample")
    expect(none?.asShotNeutral == nil && none?.colorMatrix1 == nil, "absent colour tags are nil")
    expect(none?.calibrationIlluminant1 == nil && none?.baselineExposure == 0, "absent scalars")

    let short = parsed(minimalFile { e in [e.short(50713, [2, 2]), e.short(50714, [7])] })
    expect(short?.blackLevel == [7, 7, 7, 7], "a BlackLevel shorter than its repeat pattern repeats the first value")

    let xTrans = parsed(minimalFile { e in
        [e.short(33421, [6, 6]), e.byte(33422, [UInt8](repeating: 1, count: 36))]
    })
    expect(xTrans != nil && xTrans?.cfaPattern == [], "a 6×6 mosaic is raw but has no 2×2 pattern")

    let zeroNeutral = parsed(minimalFile { e in [e.rational(50728, [(0, 1), (1, 1), (1, 1)])] })
    expect(zeroNeutral?.asShotNeutral == nil, "an AsShotNeutral with a zero channel is discarded")
    let badNeutral = parsed(minimalFile { e in [e.rational(50728, [(1, 0), (1, 1), (1, 1)])] })
    expect(badNeutral?.asShotNeutral == nil, "a zero denominator does not become a white balance")

    let badMatrix = parsed(minimalFile { e in
        [e.srational(50721, [(1, 1), (0, 1), (0, 1), (0, 1), (1, 0), (0, 1), (0, 1), (0, 1), (1, 1)])]
    })
    expect(badMatrix != nil && badMatrix?.colorMatrix1 == nil, "a matrix with a zero denominator is discarded")
    let fourColour = parsed(minimalFile { e in [e.srational(50721, [Double](repeating: 0.5, count: 12))] })
    expect(fourColour?.colorMatrix1 == nil, "a 4×3 ColorMatrix is not read as 3×3")

    let badExposure = parsed(minimalFile { e in [e.srational(50730, [(1, 0)])] })
    expect(badExposure?.baselineExposure == 0, "a zero-denominator BaselineExposure reads as 0")

    let emptyList = parsed(minimalFile { e in [e.undefined(51009, opcodeList([]))] })
    expect(emptyList?.gainMaps.isEmpty == true, "an opcode list with no opcodes")

    // Opcode lists stay big-endian inside a little-endian file (minimalFile is little-endian).
    let leMaps = parsed(minimalFile { e in [e.undefined(51009, opcodeList(fixtureGainMaps().map(gainMapOpcode)))] })
    expect(leMaps?.gainMaps == fixtureGainMaps(), "big-endian opcodes inside a little-endian file")

    // Only the first radial vignette counts, and a GainMap in OpcodeList3 is left alone.
    let other = DNGMetadata.RadialVignette(k: [9, 9, 9, 9, 9], centerX: 0.1, centerY: 0.9)
    let twoVignettes = parsed(minimalFile { e in
        [e.undefined(51022, opcodeList([vignetteOpcode(fixtureVignette), gainMapOpcode(fixtureGainMaps()[0]),
                                        vignetteOpcode(other)]))]
    })
    expect(twoVignettes?.vignette == fixtureVignette && twoVignettes?.gainMaps.isEmpty == true,
           "OpcodeList3 yields the first FixVignetteRadial only")
}

// MARK: - Parsing: files that are not usable

do {
    expect(parseError(Data()) == .notTIFF, "empty data")
    expect(parseError(Data([0x49])) == .notTIFF, "one byte")
    expect(parseError(Data([0x49, 0x49])) == .truncated, "byte-order mark only")
    expect(parseError(Data([0x49, 0x49, 0x2A, 0x00])) == .truncated, "header cut before the IFD offset")
    expect(parseError(Data([0x49, 0x49, 0x2B, 0x00, 8, 0, 0, 0])) == .notTIFF, "BigTIFF")
    expect(parseError(Data([0x49, 0x4D, 0x2A, 0x00, 8, 0, 0, 0])) == .notTIFF, "mixed byte-order mark")
    expect(parseError(Data([0xFF, 0xD8, 0xFF, 0xE1, 0, 0, 0, 0, 0, 0])) == .notTIFF, "JPEG")
    expect(parseError(Data("ftypheic and more bytes".utf8)) == .notTIFF, "HEIF-like bytes")
    expect(parseError(Data([0x4D, 0x4D, 0x00, 0x2A, 0, 0, 0, 8])) == .truncated, "header with no IFD behind it")
    expect(parseError(Data([0x49, 0x49, 0x2A, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])) == .truncated, "IFD offset 0")
    expect(parseError(Data([0x49, 0x49, 0x2A, 0x00, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0])) == .truncated, "IFD inside the header")
    expect(parseError(Data([0x49, 0x49, 0x2A, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0])) == .truncated, "IFD offset past the end")

    for big in [false, true] {
        let e = Encoder(big: big)
        let rgb = e.file([Directory(fields: [e.long(256, [640]), e.long(257, [480]), e.short(262, [2])])])
        expect(parseError(rgb) == .noRawImage, "a plain RGB TIFF has no raw image")
        // ProRAW: demosaiced LinearRaw, three samples per pixel.
        let linear = e.file([Directory(fields: [e.long(256, [4032]), e.long(257, [3024]), e.short(262, [34892]),
                                                e.short(277, [3]), e.srational(50721, matrixA)])])
        expect(parseError(linear) == .noRawImage, "a LinearRaw (ProRAW) DNG has no Bayer image")
    }

    // Directory loops end instead of spinning.
    let e = Encoder(big: false)
    let cfa = [e.long(256, [64]), e.long(257, [48]), e.short(262, [32803]), e.byte(33422, [0, 1, 1, 2])]
    let selfLoop = e.file([Directory(fields: cfa, next: 0)])
    expect(parsed(selfLoop)?.width == 64, "an IFD chained to itself")
    let subLoop = e.file([Directory(fields: cfa, children: [0, 0])])
    expect(parsed(subLoop)?.width == 64, "an IFD listed as its own SubIFD")
    let pingPong = e.file([Directory(fields: cfa, next: 1), Directory(fields: [e.long(256, [8])], next: 0)])
    expect(parsed(pingPong)?.width == 64, "two IFDs chained to each other")

    // Value counts and offsets that point outside the file.
    var hugeCount = minimalFile { e in [e.rational(50728, [(1, 2), (1, 1), (1, 2)])] }
    if let m = parsed(hugeCount) {
        expect(m.asShotNeutral == Vec3(0.5, 1, 0.5), "baseline for the offset checks")
    }
    // The AsShotNeutral entry is the last one: its value offset is the 4 bytes before the next-IFD pointer.
    let pointer = hugeCount.count - 24 - 8
    hugeCount.replaceSubrange(pointer..<(pointer + 4), with: [0xF0, 0xFF, 0xFF, 0x7F])
    expect(parseError(hugeCount) == .truncated, "a value offset past the end")

    // Opcode lists that promise more than they hold.
    let map = fixtureGainMaps()[0]
    let full = gainMapOpcode(map)
    func withList2(_ bytes: [UInt8]) -> Data { minimalFile { e in [e.undefined(51009, bytes)] } }
    expect(parsed(withList2(opcodeList([full])))?.gainMaps == [map], "baseline for the opcode checks")
    expect(parseError(withList2(be32(2) + full)) == .truncated, "opcode count larger than the list")
    expect(parseError(withList2([0, 0])) == .truncated, "opcode list shorter than its count field")
    expect(parseError(withList2(Array(opcodeList([full]).dropLast(5)))) == .truncated, "opcode cut short")
    var lying = full
    lying.replaceSubrange(12..<16, with: be32(0x7FFF_FFFF))
    expect(parseError(withList2(opcodeList([lying]))) == .truncated, "opcode size past the end of the list")
    var manyPoints = map
    manyPoints.pointsV = 60_000
    manyPoints.pointsH = 60_000
    var claimed = gainMapOpcode(manyPoints)
    claimed.replaceSubrange(12..<16, with: be32(UInt32(claimed.count - 16)))
    expect(parseError(withList2(opcodeList([claimed]))) == .truncated, "GainMap claiming more points than bytes")
    var overflow = map
    overflow.pointsV = 0xFFFF_FFFF
    overflow.pointsH = 0xFFFF_FFFF
    overflow.mapPlanes = 0xFFFF_FFFF
    expect(parseError(withList2(opcodeList([gainMapOpcode(overflow)]))) == .truncated, "GainMap point count overflow")
    expect(parseError(withList2(opcodeList([opcode(id: 9, parameters: [1, 2, 3])]))) == .truncated, "GainMap without a header")
    let shortVignette = minimalFile { e in [e.undefined(51022, opcodeList([opcode(id: 3, parameters: [UInt8](repeating: 0, count: 48))]))] }
    expect(parseError(shortVignette) == .truncated, "FixVignetteRadial with six of its seven parameters")
}

// Every proper prefix of a file ends in a thrown error, never a crash.
for big in [false, true] {
    let file = splitFile(big: big)
    var wrong = 0
    for length in 0..<file.count {
        let error = parseError(file.prefix(length))
        let wanted: DNGMetadata.ParseError = length < 2 ? .notTIFF : .truncated
        if error != wanted { wrong += 1 }
    }
    expect(wrong == 0, "\(big ? "MM" : "II"): \(wrong) of \(file.count) prefixes did not throw the expected error")
    checks += file.count - 1
}

// Random corruption: parsing and everything derived from it must stay finite and must not trap.
do {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
    var survived = 0
    var stillParsed = 0
    let targets: [Gamut] = [.rec709, .arriWideGamut4, .acesAP0]
    for big in [false, true] {
        let original = [UInt8](splitFile(big: big))
        for round in 0..<20_000 {
            var bytes = original
            let edits = 1 + Int(next() % 6)
            for _ in 0..<edits {
                let position = Int(next() % UInt64(bytes.count))
                // Extreme values reach the size, count and offset fields more often than uniform noise would.
                let choices: [UInt8] = [0x00, 0xFF, 0x7F, 0x80, UInt8(truncatingIfNeeded: next())]
                bytes[position] = choices[Int(next() % UInt64(choices.count))]
            }
            if round % 5 == 0 { bytes.removeLast(Int(next() % UInt64(bytes.count / 2))) }
            var ok = true
            if let m = parsed(Data(bytes)) {
                stillParsed += 1
                ok = ok && m.blackLevel.count == 4 && m.whiteLevel.isFinite
                let g = m.whiteBalanceGains()
                ok = ok && g.x.isFinite && g.y.isFinite && g.z.isFinite
                for target in targets {
                    for kelvin in [nil, 3200.0, 6504.0] {
                        ok = ok && m.cameraToTargetMatrix(target: target, sceneKelvin: kelvin).m.allSatisfy { $0.isFinite }
                    }
                }
                if let grid = m.lensShadingGrid(columns: 9, rows: 7) {
                    ok = ok && grid.gains.count == 9 * 7 * 4 && grid.gains.allSatisfy { $0.isFinite && $0 >= 0 }
                }
                _ = m.shadingGridSize(maxColumns: 33, maxRows: 25)
                _ = m.estimatedSceneKelvin()
            }
            if ok { survived += 1 }
        }
    }
    expect(survived == 40_000, "corrupted files: \(40_000 - survived) produced non-finite results")
    expect(stillParsed > 1_000, "the corruption test exercised the derived values (\(stillParsed) files still parsed)")
    checks += 40_000 - 1
}

// MARK: - White balance and colour matrix

do {
    var m = blank()
    expect(m.whiteBalanceGains() == .one, "no AsShotNeutral → unity gains")
    m.asShotNeutral = Vec3(0.5, 1, 0.625)
    expect(m.whiteBalanceGains() == Vec3(2, 1, 1.6), "gains are 1 / neutral")
    m.asShotNeutral = Vec3(0.4, 0.8, 0.5)
    expect(close(m.whiteBalanceGains(), Vec3(2, 1, 1.6), 1e-15), "gains are normalised to green")
    m.asShotNeutral = Vec3(.nan, 1, 1)
    expect(m.whiteBalanceGains() == .one, "a NaN neutral gives unity gains")

    expect(DNGMetadata.kelvin(forIlluminant: 17) == 2856, "Standard A")
    expect(DNGMetadata.kelvin(forIlluminant: 21) == 6504, "D65")
    expect(DNGMetadata.kelvin(forIlluminant: 23) == 5003, "D50")
    expect(DNGMetadata.kelvin(forIlluminant: 20) == 5503, "D55")
    expect(DNGMetadata.kelvin(forIlluminant: 22) == 7504, "D75")
    expect(DNGMetadata.kelvin(forIlluminant: 0) == nil && DNGMetadata.kelvin(forIlluminant: 255) == nil, "unknown illuminants")

    func cct(_ c: Chromaticity) -> Double { DNGMetadata.correlatedColorTemperature(x: c.x, y: c.y) ?? 0 }
    expect(close(cct(.d65), 6504, 15), "CCT of D65, got \(cct(.d65))")
    expect(close(cct(.d50), 5003, 15), "CCT of D50, got \(cct(.d50))")
    expect(close(cct(Chromaticity(0.44757, 0.40745)), 2856, 15), "CCT of Standard A")
}

/// Weight of the Standard A calibration at `kelvin`, linear in 1/T between 2856 K and 6504 K.
func weightOfA(_ kelvin: Double) -> Double {
    let a: Double = 1.0 / 2856.0
    let d: Double = 1.0 / 6504.0
    let t: Double = 1.0 / kelvin
    return (t - d) / (a - d)
}

func mix(_ a: [Double], _ b: [Double], _ weight: Double) -> Mat3 {
    var out: [Double] = []
    for i in 0..<9 { out.append(a[i] * weight + b[i] * (1 - weight)) }
    return Mat3(out)
}

let allGamuts: [Gamut] = [.rec709, .displayP3, .rec2020, .appleWideGamut, .arriWideGamut3, .arriWideGamut4,
                          .sGamut3, .sGamut3Cine, .vGamut, .fGamut, .fGamutC, .acesAP0, .acesAP1,
                          .davinciWideGamut, .redWideGamutRGB]
let standardA = Chromaticity(0.44757, 0.40745)

// A camera that is exactly linear Rec.709, with and without unequal channel sensitivity.
do {
    var m = blank()
    m.colorMatrix1 = Gamut.rec709.fromXYZ
    m.colorMatrix2 = Gamut.rec709.fromXYZ
    m.calibrationIlluminant1 = 17
    m.calibrationIlluminant2 = 21
    m.asShotNeutral = .one
    expect(close(m.cameraToTargetMatrix(target: .rec709, sceneKelvin: 6504), .identity, 1e-12), "Rec.709 camera → Rec.709 is identity")
    expect(close(m.cameraToTargetMatrix(target: .rec2020, sceneKelvin: nil),
                 Gamut.conversion(from: .rec709, to: .rec2020), 1e-12), "Rec.709 camera → Rec.2020 is the gamut conversion")
    expect(close(m.cameraToTargetMatrix(target: .acesAP0, sceneKelvin: nil),
                 Gamut.conversion(from: .rec709, to: .acesAP0), 1e-12), "Rec.709 camera → AP0 adapts D65 to the ACES white")

    let sensitivity = Vec3(0.5, 1, 0.7)
    m.colorMatrix1 = Mat3.diagonal(sensitivity) * Gamut.rec709.fromXYZ
    m.colorMatrix2 = m.colorMatrix1
    m.asShotNeutral = sensitivity
    expect(close(m.whiteBalanceGains(), Vec3(2, 1, 1 / 0.7), 1e-15), "gains undo the channel sensitivity")
    expect(close(m.cameraToTargetMatrix(target: .rec709, sceneKelvin: nil), .identity, 1e-12),
           "white balance plus matrix restores Rec.709")
}

// A camera with a fixed response S under Standard A light: the whole chain against first principles.
// camera = S · XYZ; white-balanced camera = gains ∘ camera; expected = fromXYZ · Bradford(A → target white) · XYZ.
do {
    let s = Mat3(matrixD65)
    let white = standardA.xyz
    let cameraWhite = s * white
    var m = blank()
    m.colorMatrix1 = s
    m.colorMatrix2 = s
    m.calibrationIlluminant1 = 17
    m.calibrationIlluminant2 = 21
    m.asShotNeutral = cameraWhite / cameraWhite.maxComponent
    let gains = m.whiteBalanceGains()
    let patches = [white, Vec3(0.20, 0.12, 0.05), Vec3(0.15, 0.23, 0.08), Vec3(0.10, 0.09, 0.30),
                   Vec3(0.45, 0.40, 0.12), Vec3(0.05, 0.05, 0.05)]
    for target in [Gamut.rec709, .rec2020, .arriWideGamut4, .acesAP0, .sGamut3Cine] {
        let reference = target.fromXYZ * Gamut.bradford(from: standardA, to: target.w)
        for kelvin in [nil, 2856.0, 5000.0] {
            let matrix = m.cameraToTargetMatrix(target: target, sceneKelvin: kelvin)
            for xyz in patches {
                let developed = matrix * (gains * (s * xyz))
                // White-balanced white is cameraWhite.y in every channel, so that is the common scale.
                let wanted = (reference * xyz) * cameraWhite.y
                expect(close(developed, wanted, 1e-12), "\(target.name): patch \(xyz) developed \(developed), wanted \(wanted)")
            }
        }
    }
}

// Interpolation between the two calibrations.
do {
    var m = blank()
    m.colorMatrix1 = Mat3(matrixA)
    m.colorMatrix2 = Mat3(matrixD65)
    m.calibrationIlluminant1 = 17
    m.calibrationIlluminant2 = 21
    m.asShotNeutral = Vec3(0.52, 1, 0.61)
    var onlyA = m
    onlyA.colorMatrix2 = nil
    var onlyD65 = m
    onlyD65.colorMatrix1 = nil

    for target in [Gamut.rec709, .arriWideGamut4] {
        let a = onlyA.cameraToTargetMatrix(target: target, sceneKelvin: nil)
        let d = onlyD65.cameraToTargetMatrix(target: target, sceneKelvin: nil)
        expect(!close(a, d, 1e-3), "the two calibrations differ")
        expect(m.cameraToTargetMatrix(target: target, sceneKelvin: 2856) == a, "2856 K uses ColorMatrix1")
        expect(m.cameraToTargetMatrix(target: target, sceneKelvin: 6504) == d, "6504 K uses ColorMatrix2")
        expect(m.cameraToTargetMatrix(target: target, sceneKelvin: 1800) == a, "below the range clamps to ColorMatrix1")
        expect(m.cameraToTargetMatrix(target: target, sceneKelvin: 12000) == d, "above the range clamps to ColorMatrix2")

        // Weight of ColorMatrix1 at 4000 K: (1/4000 − 1/6504) / (1/2856 − 1/6504) = 0.4901.
        let g = weightOfA(4000)
        expect(close(g, 0.4901, 0.0001), "hand-computed weight, got \(g)")
        var mixed = onlyA
        mixed.colorMatrix1 = mix(matrixA, matrixD65, g)
        expect(close(m.cameraToTargetMatrix(target: target, sceneKelvin: 4000),
                     mixed.cameraToTargetMatrix(target: target, sceneKelvin: nil), 1e-12), "4000 K mixes linearly in 1/T")

        var swapped = m
        swapped.calibrationIlluminant1 = 21
        swapped.calibrationIlluminant2 = 17
        expect(swapped.cameraToTargetMatrix(target: target, sceneKelvin: 2856) == d, "illuminant order is honoured")

        var unknown = m
        unknown.calibrationIlluminant1 = 255
        expect(unknown.cameraToTargetMatrix(target: target, sceneKelvin: 2856) == d, "unknown illuminant → ColorMatrix2")

        var noNeutral = m
        noNeutral.asShotNeutral = nil
        var noNeutralD65 = onlyD65
        noNeutralD65.asShotNeutral = nil
        expect(noNeutral.cameraToTargetMatrix(target: target, sceneKelvin: nil)
               == noNeutralD65.cameraToTargetMatrix(target: target, sceneKelvin: nil), "no temperature at all → the D65 calibration")
    }

    // Temperature estimated from AsShotNeutral: build the neutral from a known white and get that white back.
    let white = Chromaticity(0.3805, 0.3768)        // on the Planckian locus near 4000 K
    let kelvin = DNGMetadata.correlatedColorTemperature(x: white.x, y: white.y) ?? 0
    expect(close(kelvin, 4000, 40), "McCamy temperature of the 4000 K white, got \(kelvin)")
    let cm = mix(matrixA, matrixD65, weightOfA(kelvin))
    let neutral = cm * white.xyz
    m.asShotNeutral = neutral / neutral.maxComponent
    let estimate = m.estimatedSceneKelvin() ?? 0
    expect(close(estimate, kelvin, 2), "estimated \(estimate) K for a \(kelvin) K scene")
    expect(close(m.cameraToTargetMatrix(target: .rec709, sceneKelvin: nil),
                 m.cameraToTargetMatrix(target: .rec709, sceneKelvin: kelvin), 1e-4), "nil kelvin matches the true temperature")
    // The same white at both ends of the range still converges.
    for probe in [standardA, Chromaticity.d65, Chromaticity(0.2807, 0.2884)] {
        let t = DNGMetadata.correlatedColorTemperature(x: probe.x, y: probe.y) ?? 0
        let n = mix(matrixA, matrixD65, clamp01(weightOfA(t))) * probe.xyz
        m.asShotNeutral = n / n.maxComponent
        expect(close(m.estimatedSceneKelvin() ?? 0, t, 5), "estimate converges for a \(Int(t)) K white")
    }
}

// Neutral in, neutral out — every gamut, every temperature, three white balances.
do {
    var m = blank()
    m.colorMatrix1 = Mat3(matrixA)
    m.colorMatrix2 = Mat3(matrixD65)
    m.calibrationIlluminant1 = 17
    m.calibrationIlluminant2 = 21
    for neutral in [Vec3(0.52, 1, 0.61), Vec3(0.83, 1, 0.34), Vec3(0.36, 1, 0.92), nil] {
        m.asShotNeutral = neutral
        for target in allGamuts {
            for kelvin in [nil, 2000.0, 2856, 4000, 5003, 6504, 9000] {
                let matrix = m.cameraToTargetMatrix(target: target, sceneKelvin: kelvin)
                expect(close(matrix * Vec3.one, .one, 1e-13), "\(target.name) \(String(describing: kelvin)): white stays white")
                expect(close(matrix * Vec3(repeating: 0.18), Vec3(repeating: 0.18), 1e-13), "\(target.name): grey stays grey")
            }
        }
    }
}

// Degenerate colour data falls back instead of producing NaN.
do {
    var m = blank()
    for target in [Gamut.rec709, .rec2020, .arriWideGamut4] {
        let fallback = Gamut.conversion(from: .rec709, to: target)
        expect(m.cameraToTargetMatrix(target: target, sceneKelvin: nil) == fallback, "no colour matrix → Rec.709 assumption")
        m.colorMatrix1 = Mat3([Double](repeating: 0, count: 9))
        expect(m.cameraToTargetMatrix(target: target, sceneKelvin: 5000) == fallback, "singular colour matrix")
        m.colorMatrix1 = Mat3(matrixD65)
        m.asShotNeutral = Vec3(.nan, 1, 1)
        expect(m.cameraToTargetMatrix(target: target, sceneKelvin: 5000) == fallback, "NaN neutral")
        m.asShotNeutral = nil
        m.colorMatrix1 = nil
    }
}

// MARK: - Lens shading

func grid(_ m: DNGMetadata, _ columns: Int, _ rows: Int) -> (Int, Int, Int) -> Double {
    let g = m.lensShadingGrid(columns: columns, rows: rows)
    return { r, c, plane in
        guard let g, g.columns == columns, g.rows == rows, g.gains.count == rows * columns * 4 else { return .nan }
        return Double(g.gains[(r * columns + c) * 4 + plane])
    }
}

do {
    var m = blank()
    expect(m.lensShadingGrid(columns: 33, rows: 25) == nil, "no opcodes → no grid")
    expect(m.shadingGridSize(maxColumns: 33, maxRows: 25) == nil, "no opcodes → no grid size")
    m.gainMaps = fixtureGainMaps()
    expect(m.lensShadingGrid(columns: 0, rows: 25) == nil && m.lensShadingGrid(columns: 33, rows: -1) == nil, "empty grids are refused")
    let size = m.shadingGridSize(maxColumns: 33, maxRows: 25)
    expect(size?.columns == 3 && size?.rows == 2, "a small map keeps its own size")
    let capped = m.shadingGridSize(maxColumns: 2, maxRows: 1)
    expect(capped?.columns == 2 && capped?.rows == 1, "grid size is capped")

    // 3 × 2 grid: nodes fall on the map points. Plane index = top · 2 + left = map number k,
    // whose gains are [1.5, 1.0, 1.625 / 1.75, 1.125, 1.875] + k.
    let at = grid(m, 3, 2)
    for k in 0..<4 {
        let b = Double(k)
        expect(close(at(0, 0, k), 1.5 + b, 1e-6), "plane \(k) top-left, got \(at(0, 0, k))")
        expect(close(at(0, 2, k), 1.625 + b, 1e-6), "plane \(k) top-right")
        expect(close(at(1, 0, k), 1.75 + b, 1e-6), "plane \(k) bottom-left")
        expect(close(at(1, 2, k), 1.875 + b, 1e-6), "plane \(k) bottom-right")
    }
    // Centre column, x = 2016. Maps starting at column 0 sit exactly on their middle point;
    // maps starting at column 1 are at (2016 − 1) / (4032 − 1) / 0.5 = 0.999752 of the way to it.
    let f = 2015.0 / 4031.0 / 0.5
    expect(close(at(0, 1, 0), 1.0, 1e-6), "plane 0 top-centre")
    expect(close(at(0, 1, 2), 3.0, 1e-6), "plane 2 top-centre")
    expect(close(at(0, 1, 1), 2.5 + (2.0 - 2.5) * f, 1e-6), "plane 1 top-centre is offset by its left edge")
    expect(close(at(1, 1, 3), 4.75 + (4.125 - 4.75) * f, 1e-6), "plane 3 bottom-centre")
    expect(abs(at(0, 1, 1) - 2.0) > 5e-5, "the one-column offset is visible")

    // 5 × 3 grid: nodes between map points interpolate bilinearly.
    let mid = grid(m, 5, 3)
    expect(close(mid(1, 1, 0), (1.5 + 1.0 + 1.75 + 1.125) / 4, 1e-6), "plane 0, quarter width, half height")
    expect(close(mid(1, 2, 0), (1.0 + 1.125) / 2, 1e-6), "plane 0 centre")
    expect(close(mid(1, 3, 0), (1.0 + 1.625 + 1.125 + 1.875) / 4, 1e-6), "plane 0, three-quarter width")
    expect(close(mid(0, 1, 0), (1.5 + 1.0) / 2, 1e-6), "plane 0 top row")
    expect(close(mid(2, 3, 0), (1.125 + 1.875) / 2, 1e-6), "plane 0 bottom row")
    let fv = (1512.0 - 1) / 3023.0
    let fh = (1008.0 - 1) / 4031.0 / 0.5
    let upper = 4.5 + (4.0 - 4.5) * fh
    let lower = 4.75 + (4.125 - 4.75) * fh
    expect(close(mid(1, 1, 3), upper + (lower - upper) * fv, 1e-6), "plane 3 interpolates from its own origin")

    // A single-row map with its own origin and spacing, pitch 1 so it reaches all four positions.
    var strip = blank()
    strip.gainMaps = [DNGMetadata.GainMap(top: 0, left: 0, bottom: frameHeight, right: frameWidth, plane: 0, planes: 1,
                                          rowPitch: 1, colPitch: 1, pointsV: 1, pointsH: 3,
                                          spacingV: 0, spacingH: 0.4, originV: 0, originH: 0.1,
                                          mapPlanes: 1, gains: [2, 4, 8])]
    let s = grid(strip, 11, 1)
    let wanted: [Double] = [2, 2, 2.5, 3, 3.5, 4, 5, 6, 7, 8, 8]
    for c in 0..<11 {
        for plane in 0..<4 {
            expect(close(s(0, c, plane), wanted[c], 1e-5), "strip column \(c) plane \(plane): \(s(0, c, plane)) vs \(wanted[c])")
        }
    }

    // Maps that reach the same position multiply; positions nothing reaches stay at 1.
    strip.gainMaps.append(DNGMetadata.GainMap(top: 0, left: 0, bottom: frameHeight, right: frameWidth, plane: 0, planes: 1,
                                              rowPitch: 2, colPitch: 2, pointsV: 1, pointsH: 1,
                                              spacingV: 0, spacingH: 0, originV: 0, originH: 0,
                                              mapPlanes: 1, gains: [1.5]))
    let stacked = grid(strip, 11, 1)
    expect(close(stacked(0, 5, 0), 6, 1e-5) && close(stacked(0, 5, 1), 4, 1e-5) && close(stacked(0, 5, 3), 4, 1e-5),
           "overlapping maps multiply on the position they share")
    var redOnly = blank()
    redOnly.gainMaps = [strip.gainMaps[1]]
    let lone = grid(redOnly, 2, 2)
    expect(lone(0, 0, 0) == 1.5 && lone(1, 1, 1) == 1 && lone(1, 1, 2) == 1 && lone(0, 1, 3) == 1, "uncovered positions keep gain 1")

    // Row pitch 2 with column pitch 1 covers one Bayer row.
    var rowMap = strip.gainMaps[1]
    rowMap.top = 1
    rowMap.colPitch = 1
    redOnly.gainMaps = [rowMap]
    let row = grid(redOnly, 2, 2)
    expect(row(0, 0, 0) == 1 && row(0, 0, 1) == 1 && row(0, 0, 2) == 1.5 && row(0, 0, 3) == 1.5, "odd row, both columns")

    // Only map plane 0 of a multi-plane map applies to the mosaic.
    var multi = blank()
    multi.gainMaps = [DNGMetadata.GainMap(top: 0, left: 0, bottom: frameHeight, right: frameWidth, plane: 0, planes: 1,
                                          rowPitch: 1, colPitch: 1, pointsV: 1, pointsH: 2,
                                          spacingV: 0, spacingH: 1, originV: 0, originH: 0,
                                          mapPlanes: 3, gains: [2, 20, 200, 3, 30, 300])]
    let mp = grid(multi, 3, 1)
    expect(close(mp(0, 0, 0), 2, 1e-6) && close(mp(0, 1, 2), 2.5, 1e-6) && close(mp(0, 2, 3), 3, 1e-6), "map plane 0 of an interleaved map")

    // Maps that cannot apply are ignored.
    var unusable = blank()
    var wrongPlane = fixtureGainMaps()[0]
    wrongPlane.plane = 1
    var wrongCount = fixtureGainMaps()[0]
    wrongCount.gains.removeLast()
    var emptyArea = fixtureGainMaps()[0]
    emptyArea.bottom = 0
    var zeroPitch = fixtureGainMaps()[0]
    zeroPitch.rowPitch = 0
    unusable.gainMaps = [wrongPlane, wrongCount, emptyArea, zeroPitch]
    expect(unusable.lensShadingGrid(columns: 5, rows: 5) == nil, "maps for other planes or with broken geometry are not usable")

    // A map over part of the frame leaves the rest alone.
    var partial = blank()
    partial.gainMaps = [DNGMetadata.GainMap(top: 1000, left: 1000, bottom: 2000, right: 3000, plane: 0, planes: 1,
                                            rowPitch: 1, colPitch: 1, pointsV: 1, pointsH: 1,
                                            spacingV: 0, spacingH: 0, originV: 0, originH: 0, mapPlanes: 1, gains: [3])]
    let part = grid(partial, 5, 5)
    expect(part(0, 0, 0) == 1 && part(4, 4, 3) == 1 && part(2, 2, 0) == 3 && part(2, 0, 0) == 1, "gain outside a map's area is 1")

    // Non-finite gains and parameters never reach the output.
    var poisoned = blank()
    var nanMap = fixtureGainMaps()[0]
    nanMap.gains[1] = .nan
    nanMap.gains[2] = .infinity
    nanMap.spacingH = .nan
    nanMap.originV = .infinity
    poisoned.gainMaps = [nanMap]
    poisoned.vignette = DNGMetadata.RadialVignette(k: [1, .nan, 0, 0, 0], centerX: 0.5, centerY: 0.5)
    let safe = poisoned.lensShadingGrid(columns: 9, rows: 7)
    expect(safe != nil && safe!.gains.allSatisfy { $0.isFinite && $0 >= 0 }, "NaN and infinity are filtered")
}

// Radial vignette (FixVignetteRadial), the model iPhone files use.
do {
    var m = blank()
    m.vignette = DNGMetadata.RadialVignette(k: [1, 0, 0, 0, 0], centerX: 0.5, centerY: 0.5)
    let size = m.shadingGridSize(maxColumns: 33, maxRows: 25)
    expect(size?.columns == 33 && size?.rows == 25, "a vignette takes the full grid")

    // 4032 × 3024 is 4:3, so the half-diagonal is 5 units when the half-height is 3 and the half-width 4.
    let simple = grid(m, 3, 3)
    for plane in 0..<4 {
        expect(close(simple(1, 1, plane), 1, 1e-6), "centre gain is 1")
        expect(close(simple(0, 0, plane), 2, 1e-6) && close(simple(2, 2, plane), 2, 1e-6), "corner gain is 1 + k0")
        expect(close(simple(0, 1, plane), 1 + 9.0 / 25, 1e-6), "top edge: r² = 9/25")
        expect(close(simple(1, 2, plane), 1 + 16.0 / 25, 1e-6), "right edge: r² = 16/25")
    }

    m.vignette = fixtureVignette
    let poly = grid(m, 3, 3)
    expect(close(poly(0, 2, 0), 1.96875, 1e-6), "corner: 1 + 0.5 + 0.25 + 0.125 + 0.0625 + 0.03125")
    // r² = 0.36: 1 + 0.18 + 0.0324 + 0.005832 + 0.00104976 + 0.000188957 = 1.219470717
    expect(close(poly(0, 1, 0), 1.219470717, 1e-6), "top edge polynomial, got \(poly(0, 1, 0))")

    // Off-centre: the radius is normalised by the farthest corner. Centre at x = 0.25:
    // farthest corner is 0.75 W away, so r² at the top-left corner is
    // (0.0625 W² + 0.25 H²) / (0.5625 W² + 0.25 H²) = 3302208 / 11430720.
    m.vignette = DNGMetadata.RadialVignette(k: [1, 0, 0, 0, 0], centerX: 0.25, centerY: 0.5)
    let off = grid(m, 5, 3)
    expect(close(off(0, 4, 0), 2, 1e-6) && close(off(2, 4, 0), 2, 1e-6), "the far corners are at r = 1")
    expect(close(off(0, 0, 0), 1 + 3302208.0 / 11430720.0, 1e-6), "the near corner is inside r = 1")
    expect(close(off(1, 1, 0), 1, 1e-6), "the optical centre has gain 1")

    // Vignette and GainMaps combine.
    m.vignette = DNGMetadata.RadialVignette(k: [1, 0, 0, 0, 0], centerX: 0.5, centerY: 0.5)
    m.gainMaps = fixtureGainMaps()
    let both = grid(m, 3, 2)
    expect(close(both(0, 0, 0), 1.5 * 2, 1e-6) && close(both(1, 2, 3), 4.875 * 2, 1e-5), "vignette multiplies the GainMaps")
}

// MARK: - Buffer levels (BayerLevels)

/// A synthetic 16-bit Bayer frame: `value(x, y)` per pixel, rows padded to `pad` extra bytes.
func bayerFrame(width: Int, height: Int, pad: Int = 6, _ value: (Int, Int) -> Int) -> (bytes: [UInt8], bytesPerRow: Int) {
    let bytesPerRow = width * 2 + pad
    var bytes = [UInt8](repeating: 0xEE, count: bytesPerRow * height)
    for y in 0..<height {
        for x in 0..<width {
            let v = UInt16(clamping: value(x, y))
            bytes[y * bytesPerRow + x * 2] = UInt8(v & 0xFF)
            bytes[y * bytesPerRow + x * 2 + 1] = UInt8(v >> 8)
        }
    }
    return (bytes, bytesPerRow)
}

func frameStatistics(width: Int, height: Int, _ value: (Int, Int) -> Int) -> BayerLevels.Statistics? {
    let frame = bayerFrame(width: width, height: height, value)
    return frame.bytes.withUnsafeBytes { raw in
        BayerLevels.statistics(samples: raw.baseAddress!, width: width, height: height, bytesPerRow: frame.bytesPerRow)
    }
}

/// A scene: a dark-to-bright gradient across the frame with mild per-pixel variation, in 12-bit units above
/// black 528 (white 4095), optionally multiplied by `scale` as a 14-bit buffer stores it.
func scene(scale: Int, clipAt: Int? = nil, brightness: Double = 1) -> (Int, Int) -> Int {
    return { x, y in
        let ramp = Double(x) / 255.0 * brightness
        var v = 528 + Int(ramp * 3200) + ((x * 7 + y * 13) % 5)
        if let clipAt { v = min(v, clipAt) }
        return min(v, 4095) * scale
    }
}

do {
    // The sparse grid reads all four positions of the 2×2 block and skips the row padding.
    let s = frameStatistics(width: 64, height: 48) { x, y in 1000 + (y & 1) * 2 + (x & 1) + x }
    expect(s != nil, "statistics of a frame")
    if let s {
        expect(s.count == 8 * 6, "statistics: one sample per 8 × 8 cell (\(s.count))")
        expect(s.maximum.allSatisfy { $0 > 1000 } && Set(s.maximum).count == 4, "statistics: four positions sampled")
        expect(s.low >= 992 && s.low <= 1024, "statistics: darkest samples (\(s.low))")
    }
    expect(frameStatistics(width: 1, height: 48) { _, _ in 0 } == nil, "statistics: too narrow")

    // iPhone: DNG levels 528 / 4095, 14-bit buffer holding the same frame × 4.
    let fourteen = frameStatistics(width: 256, height: 192, scene(scale: 4))!
    let l14 = BayerLevels.resolve(declaredBlack: 528, declaredWhite: 4095, bufferBits: 14, statistics: fourteen)
    expect(l14.scale == 4 && l14.black == 2112 && l14.white == 16383, "14-bit buffer: levels × 4 (\(l14))")

    // The same DNG levels with a buffer that already holds 12-bit values: keep them.
    let twelve = frameStatistics(width: 256, height: 192, scene(scale: 1))!
    let l12 = BayerLevels.resolve(declaredBlack: 528, declaredWhite: 4095, bufferBits: 14, statistics: twelve)
    expect(l12.scale == 1 && l12.black == 528 && l12.white == 4095, "12-bit buffer: DNG levels kept (\(l12))")

    // A dark 14-bit frame (lens covered): nothing above 4095, darkest samples near 2112 → still × 4.
    let dark = frameStatistics(width: 256, height: 192) { x, y in 2112 + (x * 3 + y) % 40 - 20 }!
    let lDark = BayerLevels.resolve(declaredBlack: 528, declaredWhite: 4095, bufferBits: 14, statistics: dark)
    expect(lDark.scale == 4, "dark 14-bit frame: × 4 from the pixel format (\(lDark))")

    // A dark 12-bit frame: darkest samples near 528 → DNG scale.
    let dark12 = frameStatistics(width: 256, height: 192) { x, y in 528 + (x * 3 + y) % 40 - 20 }!
    expect(BayerLevels.resolve(declaredBlack: 528, declaredWhite: 4095, bufferBits: 14, statistics: dark12).scale == 1,
           "dark 12-bit frame: DNG scale")

    // No statistics: trust the pixel format. Unknown format and nothing above white: DNG scale.
    expect(BayerLevels.resolve(declaredBlack: 528, declaredWhite: 4095, bufferBits: 14, statistics: nil).scale == 4,
           "no statistics: pixel-format bits decide")
    expect(BayerLevels.resolve(declaredBlack: 528, declaredWhite: 4095, bufferBits: nil, statistics: twelve).scale == 1,
           "unknown format, 12-bit data: DNG scale")
    // Unknown format but samples far above white: smallest power of two that fits them.
    expect(BayerLevels.resolve(declaredBlack: 528, declaredWhite: 4095, bufferBits: nil, statistics: fourteen).scale == 4,
           "unknown format, 14-bit data: × 4 from the samples")
    // A DNG that already declares 14-bit levels: nothing to convert.
    let native = BayerLevels.resolve(declaredBlack: 2112, declaredWhite: 16383, bufferBits: 14, statistics: fourteen)
    expect(native.scale == 1 && native.black == 2112 && native.white == 16383, "14-bit DNG: levels as declared")

    // The pedestal the old code left: DNG levels used on the 14-bit buffer put black at 44 % of the range.
    let pedestal = (2112.0 - 528) / (4095 - 528)
    expect(close(pedestal, 0.444, 0.001), "old pedestal (\(pedestal))")
    let fixedBlack = (2112.0 - l14.black) / (l14.white - l14.black)
    expect(abs(fixedBlack) < 1e-9, "black lands at 0 with buffer levels")

    // Clipping ceiling: a sensor that clips at 3567 (12-bit) shows a plateau there.
    let clipped = frameStatistics(width: 256, height: 192, scene(scale: 4, clipAt: 3567, brightness: 1.6))!
    let ceiling = l14.saturation(for: clipped)
    expect(ceiling != nil, "clipped highlights: ceiling found")
    if let ceiling {
        let expected = (3567.0 * 4 - 8 - 2112) / (16383 - 2112)
        expect(close(ceiling, expected, 1e-9) && ceiling > 0.84 && ceiling < 0.86, "ceiling at the plateau (\(ceiling))")
    }
    // No clipping below white: no ceiling. A frame clipped at the white level itself: no change needed.
    expect(l14.saturation(for: fourteen) == nil, "no plateau: no ceiling")
    let atWhite = frameStatistics(width: 256, height: 192, scene(scale: 4, brightness: 1.6))!
    expect(l14.saturation(for: atWhite) == nil, "plateau at the white level: no ceiling")
    // A flat dark area (a plateau in the lower half) is not clipping.
    let flatDark = frameStatistics(width: 256, height: 192) { _, _ in 4000 }!
    expect(l14.saturation(for: flatDark) == nil, "flat dark area: no ceiling")
    // A handful of hot pixels is not a plateau.
    let hot = frameStatistics(width: 256, height: 192) { x, y in
        (x == 8 && y == 8) || (x == 64 && y == 64) ? 15000 : scene(scale: 4)(x, y) / 2 + 1056
    }!
    expect(l14.saturation(for: hot) == nil, "hot pixels: no ceiling")
}

// MARK: - Real files

func describe(_ m: Mat3?) -> String {
    guard let m else { return "absent" }
    return "[" + m.m.map { String(format: "%.4f", $0) }.joined(separator: ", ") + "]"
}

for path in CommandLine.arguments.dropFirst() {
    print("---- \(path)")
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
        expect(false, "cannot read \(path)")
        continue
    }
    let m: DNGMetadata
    do {
        m = try DNGMetadata.parse(data)
    } catch {
        // A ProRAW file lands here: it is a valid DNG with no Bayer image.
        print("  no Bayer raw image: \(error)")
        continue
    }
    print("  size \(m.width) × \(m.height), CFAPattern \(m.cfaPattern)")
    print("  BlackLevel \(m.blackLevel), WhiteLevel \(m.whiteLevel), BaselineExposure \(String(format: "%.4f", m.baselineExposure))")
    if let n = m.asShotNeutral {
        print(String(format: "  AsShotNeutral %.4f %.4f %.4f → gains %.4f %.4f %.4f", n.x, n.y, n.z,
                     m.whiteBalanceGains().x, m.whiteBalanceGains().y, m.whiteBalanceGains().z))
    } else {
        print("  AsShotNeutral absent")
    }
    print("  CalibrationIlluminant1 \(m.calibrationIlluminant1.map(String.init) ?? "absent"), 2 \(m.calibrationIlluminant2.map(String.init) ?? "absent")")
    print("  ColorMatrix1 \(describe(m.colorMatrix1))")
    print("  ColorMatrix2 \(describe(m.colorMatrix2))")
    print("  ForwardMatrix1 \(describe(m.forwardMatrix1)), ForwardMatrix2 \(describe(m.forwardMatrix2))")
    print("  estimated scene temperature \(m.estimatedSceneKelvin().map { String(format: "%.0f K", $0) } ?? "unknown")")
    print("  camera → Rec.709 \(describe(m.cameraToTargetMatrix(target: .rec709, sceneKelvin: nil)))")
    print("  GainMaps in OpcodeList2: \(m.gainMaps.count)")
    for g in m.gainMaps {
        print("    area \(g.top),\(g.left) – \(g.bottom),\(g.right) plane \(g.plane)/\(g.planes) pitch \(g.rowPitch)×\(g.colPitch)"
              + " points \(g.pointsV)×\(g.pointsH) spacing \(g.spacingV),\(g.spacingH) origin \(g.originV),\(g.originH)"
              + " mapPlanes \(g.mapPlanes) gains \(g.gains.min() ?? 0)…\(g.gains.max() ?? 0)")
    }
    if let v = m.vignette {
        print("  FixVignetteRadial in OpcodeList3: k \(v.k.map { String(format: "%.5f", $0) }) centre \(String(format: "%.4f, %.4f", v.centerX, v.centerY))")
    } else {
        print("  FixVignetteRadial absent")
    }

    expect([[0, 1, 1, 2], [1, 0, 2, 1], [1, 2, 0, 1], [2, 1, 1, 0]].contains(m.cfaPattern), "\(path): a Bayer layout")
    expect(m.width >= 1000 && m.height >= 1000, "\(path): plausible size")
    expect(m.whiteLevel >= 1023 && m.whiteLevel <= 65535, "\(path): plausible white level")
    expect(m.blackLevel.allSatisfy { $0 >= 0 && $0 < m.whiteLevel / 4 }, "\(path): plausible black level")
    if let n = m.asShotNeutral {
        expect(n.minComponent > 0 && n.maxComponent <= 1.0001, "\(path): AsShotNeutral within (0, 1]")
    } else {
        expect(false, "\(path): AsShotNeutral present")
    }
    for matrix in [m.colorMatrix1, m.colorMatrix2].compactMap({ $0 }) {
        expect(matrix.m.allSatisfy { abs($0) < 4 } && abs(matrix.determinant) > 0.01, "\(path): plausible colour matrix")
    }
    expect(m.colorMatrix1 != nil || m.colorMatrix2 != nil, "\(path): a colour matrix")
    if let t = m.estimatedSceneKelvin() {
        expect(t > 1800 && t < 12000, "\(path): plausible scene temperature")
    }
    for target in [Gamut.rec709, .appleWideGamut, .arriWideGamut4] {
        let matrix = m.cameraToTargetMatrix(target: target, sceneKelvin: nil)
        expect(close(matrix * Vec3.one, .one, 1e-12), "\(path): neutral stays neutral in \(target.name)")
        expect(matrix.m.allSatisfy { abs($0) < 6 }, "\(path): camera → \(target.name) is well conditioned")
    }
    if let size = m.shadingGridSize(maxColumns: 33, maxRows: 25),
       let g = m.lensShadingGrid(columns: size.columns, rows: size.rows) {
        func gain(_ r: Int, _ c: Int) -> Float { g.gains[(r * g.columns + c) * 4] }
        let centre = gain(g.rows / 2, g.columns / 2)
        let corners = [gain(0, 0), gain(0, g.columns - 1), gain(g.rows - 1, 0), gain(g.rows - 1, g.columns - 1)]
        print("  shading grid \(g.columns) × \(g.rows): centre \(centre), corners \(corners), range \(g.gains.min() ?? 0)…\(g.gains.max() ?? 0)")
        expect((g.gains.min() ?? 0) >= 0.95, "\(path): shading gains do not darken")
        expect(corners.allSatisfy { $0 > centre } && (g.gains.max() ?? 0) < 16, "\(path): shading is strongest in the corners")
    } else {
        print("  no lens-shading data")
    }
}

print("\(checks - failures)/\(checks) checks passed")
if failures > 0 { exit(1) }
