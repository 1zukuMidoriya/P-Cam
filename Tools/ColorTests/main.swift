import Foundation

// Stand-alone checks for the pure-Swift colour and film modules.
// Run with Tools/run-color-tests.sh (works on macOS and Linux).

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

// 1. Published 18 % grey code values for each log curve.
let greyTargets: [(TransferFunction, Double, Double)] = [
    (.appleLog, 0.4883, 0.0006),
    (.arriLogC3, 0.3910, 0.0005),
    (.arriLogC4, 0.2784, 0.0005),
    (.sLog3, 0.4106, 0.0005),
    (.vLog, 0.4233, 0.0005),
    (.fLog, 0.4593, 0.0005),
    (.fLog2, 0.3910, 0.0005),
    (.acesCct, 0.4136, 0.0005),
    (.davinciIntermediate, 0.3360, 0.0005),
    (.redLog3G10, 0.3333, 0.0005)
]
for (tf, target, tol) in greyTargets {
    let v = tf.encode(0.18)
    expect(close(v, target, tol), "\(tf.rawValue) 18% grey = \(v), expected \(target)")
}

// 2. Published black (zero scene light) code values.
expect(close(TransferFunction.arriLogC4.encode(0), 95.0 / 1023.0, 1e-6), "LogC4 black")
expect(close(TransferFunction.sLog3.encode(0), 95.0 / 1023.0, 1e-6), "S-Log3 black")
expect(close(TransferFunction.vLog.encode(0), 0.125, 1e-9), "V-Log black")
expect(close(TransferFunction.arriLogC3.encode(0), 0.092809, 1e-6), "LogC3 black")
expect(close(TransferFunction.fLog2.encode(0), 0.092864, 1e-6), "F-Log2 black")
expect(close(TransferFunction.redLog3G10.encode(0), 0.091551, 2e-4), "Log3G10 black")
expect(close(TransferFunction.acesCct.encode(0), 0.0729055341958355, 1e-9), "ACEScct black")

// 3. Continuity at the breakpoint and exact round trips.
for tf in TransferFunction.allCases {
    guard let curve = tf.logCurve else { continue }
    let below = curve.encode(curve.cut - 1e-9)
    let above = curve.encode(curve.cut + 1e-9)
    expect(close(below, above, 2e-4), "\(tf.rawValue) continuity at cut: \(below) vs \(above)")
    var x = -0.005
    while x < 12.0 {
        let y = curve.encode(x)
        let back = curve.decode(y)
        // Apple Log clips below R0; everything else must round-trip.
        if !(curve.toe == .appleQuadratic && x < curve.r0) {
            expect(close(back, x, 1e-6 + abs(x) * 1e-6), "\(tf.rawValue) round trip at \(x): \(back)")
        }
        x += 0.0137
    }
}
for tf in [TransferFunction.srgb, .rec709, .gamma24, .hlg] {
    var x = 0.0
    while x <= 1.0 {
        expect(close(tf.decode(tf.encode(x)), x, 1e-9), "\(tf.rawValue) round trip at \(x)")
        x += 0.01
    }
}
expect(close(TransferFunction.hlg.encode(0.18), 0.38, 1e-6), "HLG grey sits at 38 %")
expect(close(TransferFunction.hlgEncode(1.0), 1.0, 1e-6), "HLG peak")

// 4. Apple Log reference points from Apple's white paper constants.
expect(close(LogCurve.appleLog.encode(-0.05641088), 0, 1e-12), "Apple Log R0 -> 0")
expect(close(LogCurve.appleLog.decode(1.0), pow(2.0, (1.0 - 0.69336945) / 0.08550479) - 0.00964052, 1e-9), "Apple Log peak")

// 5. Gamut matrices against published values.
let m709 = Gamut.rec709.toXYZ
let ref709: [Double] = [0.4124, 0.3576, 0.1805, 0.2126, 0.7152, 0.0722, 0.0193, 0.1192, 0.9505]
for i in 0..<9 { expect(close(m709.m[i], ref709[i], 6e-4), "Rec.709->XYZ[\(i)] = \(m709.m[i])") }

let m2020to709 = Gamut.conversion(from: .rec2020, to: .rec709)
let ref2020: [Double] = [1.6605, -0.5876, -0.0728, -0.1246, 1.1329, -0.0083, -0.0182, -0.1006, 1.1187]
for i in 0..<9 { expect(close(m2020to709.m[i], ref2020[i], 6e-4), "Rec.2020->709[\(i)] = \(m2020to709.m[i])") }

let ap0 = Gamut.acesAP0.toXYZ
let refAP0: [Double] = [0.9525523959, 0.0, 0.0000936786, 0.3439664498, 0.7281660966, -0.0721325464, 0.0, 0.0, 1.0088251844]
for i in 0..<9 { expect(close(ap0.m[i], refAP0[i], 2e-4), "AP0->XYZ[\(i)] = \(ap0.m[i])") }

let ap1to0 = Gamut.conversion(from: .acesAP1, to: .acesAP0)
let refAP1: [Double] = [0.6954522414, 0.1406786965, 0.1638690622, 0.0447945634, 0.8596711185, 0.0955343182, -0.0055258826, 0.0040252103, 1.0015006723]
for i in 0..<9 { expect(close(ap1to0.m[i], refAP1[i], 2e-4), "AP1->AP0[\(i)] = \(ap1to0.m[i])") }

// White must map to white for every gamut pair.
let allGamuts: [Gamut] = [.rec709, .displayP3, .rec2020, .appleWideGamut, .arriWideGamut3, .arriWideGamut4,
                          .sGamut3, .sGamut3Cine, .vGamut, .fGamut, .fGamutC, .acesAP0, .acesAP1,
                          .davinciWideGamut, .redWideGamutRGB]
for a in allGamuts {
    for b in allGamuts {
        let w = Gamut.conversion(from: a, to: b) * Vec3.one
        expect(close(w.x, 1, 1e-9) && close(w.y, 1, 1e-9) && close(w.z, 1, 1e-9), "white \(a.name) -> \(b.name) = \(w)")
        let rt = Gamut.conversion(from: b, to: a) * (Gamut.conversion(from: a, to: b) * Vec3(0.3, 0.5, 0.2))
        expect(close(rt.x, 0.3, 1e-9) && close(rt.y, 0.5, 1e-9) && close(rt.z, 0.2, 1e-9), "round trip \(a.name) <-> \(b.name)")
    }
}

// 6. Encoding conversions: grey stays grey, round trips are exact.
for src in ColorEncoding.allCases where src.isLog {
    for dst in ColorEncoding.allCases where dst.isLog {
        let grey = Vec3(repeating: src.transfer.encode(0.18))
        let out = ColorEncoding.convert(grey, from: src, to: dst)
        let target = dst.transfer.encode(0.18)
        expect(close(out.x, target, 1e-9) && close(out.y, target, 1e-9) && close(out.z, target, 1e-9),
               "grey \(src.rawValue) -> \(dst.rawValue)")
        let colour = src.encode(Vec3(0.25, 0.12, 0.40))
        let back = ColorEncoding.convert(ColorEncoding.convert(colour, from: src, to: dst), from: dst, to: src)
        expect(close(back.x, colour.x, 1e-7) && close(back.y, colour.y, 1e-7) && close(back.z, colour.z, 1e-7),
               "colour round trip \(src.rawValue) <-> \(dst.rawValue)")
    }
}

// 7. LUT sampling and .cube round trip.
let identity = LUT3D.identity(size: 9)
let probe = Vec3(0.123, 0.777, 0.456)
let sampled = identity.sample(probe)
expect(close(sampled.x, probe.x, 1e-6) && close(sampled.y, probe.y, 1e-6) && close(sampled.z, probe.z, 1e-6), "identity LUT")
let tinted = LUT3D(size: 17) { Vec3($0.x * 0.5, $0.y * $0.y, 1 - $0.z) }
let text = tinted.cubeFile(title: "Test \"quoted\"")
do {
    let parsed = try LUT3D.parse(cube: text)
    expect(parsed.size == 17, "cube size")
    var maxErr: Float = 0
    for i in 0..<parsed.data.count { maxErr = max(maxErr, abs(parsed.data[i] - tinted.data[i])) }
    expect(maxErr < 1e-5, "cube round trip error \(maxErr)")
    // Red must vary fastest.
    expect(close(Double(parsed.data[3]), 0.5 / 16.0, 1e-5), "cube ordering (red fastest)")
} catch {
    expect(false, "cube parse threw \(error)")
}
do {
    _ = try LUT3D.parse(cube: "LUT_1D_SIZE 16\n0 0 0\n")
    expect(false, "1D LUT should be rejected")
} catch {
    expect(true, "1D rejected")
}
do {
    let scaled = try LUT3D.parse(cube: "# c\nTITLE \"d\"\nLUT_3D_SIZE 2\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n")
    let s = scaled.sample(Vec3(1, 1, 1))
    expect(close(s.x, 0.5, 1e-6), "domain resample \(s)")
} catch {
    expect(false, "domain cube parse threw \(error)")
}

// 8. View transform: grey lands where intended, output is monotonic and in range.
for enc in ColorEncoding.allCases where enc.isLog {
    let g = ViewTransform.display(from: Vec3(repeating: enc.transfer.encode(0.18)), encoding: enc)
    expect(close(g.x, TransferFunction.srgbEncode(0.115), 2e-3) && close(g.x, g.y, 1e-6) && close(g.y, g.z, 1e-6),
           "view transform grey for \(enc.rawValue): \(g)")
    var last = -1.0
    var v = 0.0
    while v <= 1.0 {
        let d = ViewTransform.display(from: Vec3(repeating: v), encoding: enc).x
        expect(d >= last - 1e-9 && d >= 0 && d <= 1, "view transform monotonic for \(enc.rawValue) at \(v)")
        last = d
        v += 0.02
    }
}

// 9. Film renderer: stays in range, keeps neutrals neutral, tone is monotonic.
for recipe in RecipeLibrary.builtIn {
    let r = FilmRenderer(recipe: recipe)
    var last = -1.0
    var v = 0.0
    while v <= 1.0001 {
        let o = r.apply(Vec3(repeating: min(v, 1)))
        expect(o.minComponent >= 0 && o.maxComponent <= 1, "\(recipe.name) range at \(v): \(o)")
        let lum = 0.2126 * o.x + 0.7152 * o.y + 0.0722 * o.z
        expect(lum >= last - 1e-6, "\(recipe.name) tone monotonic at \(v)")
        last = lum
        v += 0.025
    }
    for c in [Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1), Vec3(1, 1, 0), Vec3(0.8, 0.55, 0.45), Vec3(0.2, 0.4, 0.8)] {
        let o = r.apply(c)
        expect(o.minComponent >= 0 && o.maxComponent <= 1 && !o.x.isNaN && !o.y.isNaN && !o.z.isNaN,
               "\(recipe.name) colour range for \(c): \(o)")
    }
}
let neutral = FilmRenderer(recipe: FilmRecipe(name: "t", simulation: .standard)).apply(Vec3(repeating: 0.5))
expect(close(neutral.x, neutral.y, 2e-3) && close(neutral.y, neutral.z, 2e-3), "standard keeps grey neutral: \(neutral)")
let monoOut = FilmRenderer(recipe: FilmRecipe(name: "t", simulation: .acros)).apply(Vec3(0.9, 0.2, 0.1))
expect(close(monoOut.x, monoOut.y, 2e-3) && close(monoOut.y, monoOut.z, 2e-3), "mono is neutral: \(monoOut)")
expect(Set(RecipeLibrary.builtIn.map { $0.id }).count == RecipeLibrary.builtIn.count, "built-in recipe ids unique")

// 10. Pipeline LUTs.
expect(ColorPipeline.displayLUT(signal: .rec709, look: .none) == nil, "no LUT for plain Rec.709")
if let lut = ColorPipeline.displayLUT(signal: .appleLog, look: .recipe(RecipeLibrary.builtIn[1]), size: 17) {
    let mn = lut.data.min() ?? -1
    let mx = lut.data.max() ?? 2
    expect(mn >= 0 && mx <= 1, "recipe LUT range \(mn)…\(mx)")
} else {
    expect(false, "recipe LUT missing")
}
let json = try JSONEncoder().encode(RecipeLibrary.builtIn)
let decoded = try JSONDecoder().decode([FilmRecipe].self, from: json)
expect(decoded == RecipeLibrary.builtIn, "recipe JSON round trip")

print("\(checks - failures)/\(checks) checks passed")
if failures > 0 { exit(1) }
