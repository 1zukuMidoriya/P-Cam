import Foundation

/// A complete recording colour encoding: transfer function + primaries.
/// This is what the user picks as the "picture profile" of a clip.
public enum ColorEncoding: String, Codable, CaseIterable, Identifiable, Sendable {
    case rec709
    case hlg2020
    case appleLog
    case appleLog2
    case arriLogC4
    case arriLogC3
    case sLog3SGamut3Cine
    case sLog3SGamut3
    case vLogVGamut
    case fLog2FGamut
    case fLog2FGamutC
    case fLogFGamut
    case acesCct
    case davinciIntermediate
    case redLog3G10

    public var id: String { rawValue }

    public var transfer: TransferFunction {
        switch self {
        case .rec709: return .rec709
        case .hlg2020: return .hlg
        case .appleLog, .appleLog2: return .appleLog
        case .arriLogC4: return .arriLogC4
        case .arriLogC3: return .arriLogC3
        case .sLog3SGamut3Cine, .sLog3SGamut3: return .sLog3
        case .vLogVGamut: return .vLog
        case .fLog2FGamut, .fLog2FGamutC: return .fLog2
        case .fLogFGamut: return .fLog
        case .acesCct: return .acesCct
        case .davinciIntermediate: return .davinciIntermediate
        case .redLog3G10: return .redLog3G10
        }
    }

    public var gamut: Gamut {
        switch self {
        case .rec709: return .rec709
        case .hlg2020: return .rec2020
        case .appleLog: return .rec2020
        case .appleLog2: return .appleWideGamut
        case .arriLogC4: return .arriWideGamut4
        case .arriLogC3: return .arriWideGamut3
        case .sLog3SGamut3Cine: return .sGamut3Cine
        case .sLog3SGamut3: return .sGamut3
        case .vLogVGamut: return .vGamut
        case .fLog2FGamut, .fLogFGamut: return .fGamut
        case .fLog2FGamutC: return .fGamutC
        case .acesCct: return .acesAP1
        case .davinciIntermediate: return .davinciWideGamut
        case .redLog3G10: return .redWideGamutRGB
        }
    }

    public var isLog: Bool { transfer.isLog }

    public var displayName: String {
        switch self {
        case .rec709: return "Rec.709"
        case .hlg2020: return "HLG · Rec.2020"
        case .appleLog: return "Apple Log"
        case .appleLog2: return "Apple Log 2"
        case .arriLogC4: return "ARRI LogC4 · AWG4"
        case .arriLogC3: return "ARRI LogC3 · AWG3"
        case .sLog3SGamut3Cine: return "S-Log3 · S-Gamut3.Cine"
        case .sLog3SGamut3: return "S-Log3 · S-Gamut3"
        case .vLogVGamut: return "V-Log · V-Gamut"
        case .fLog2FGamut: return "F-Log2 · F-Gamut"
        case .fLog2FGamutC: return "F-Log2 · F-Gamut C"
        case .fLogFGamut: return "F-Log · F-Gamut"
        case .acesCct: return "ACEScct · AP1"
        case .davinciIntermediate: return "DaVinci Intermediate · DWG"
        case .redLog3G10: return "Log3G10 · REDWideGamutRGB"
        }
    }

    /// Short label for the heads-up display.
    public var shortName: String {
        switch self {
        case .rec709: return "709"
        case .hlg2020: return "HLG"
        case .appleLog: return "A-LOG"
        case .appleLog2: return "A-LOG2"
        case .arriLogC4: return "LOGC4"
        case .arriLogC3: return "LOGC3"
        case .sLog3SGamut3Cine: return "SLOG3.C"
        case .sLog3SGamut3: return "SLOG3"
        case .vLogVGamut: return "V-LOG"
        case .fLog2FGamut: return "F-LOG2"
        case .fLog2FGamutC: return "F-LOG2C"
        case .fLogFGamut: return "F-LOG"
        case .acesCct: return "ACEScct"
        case .davinciIntermediate: return "DWG/I"
        case .redLog3G10: return "LOG3G10"
        }
    }

    /// Code value RGB in this encoding → scene-linear RGB in this encoding's gamut.
    public func decode(_ rgb: Vec3) -> Vec3 {
        let t = transfer
        return rgb.map { t.decode($0) }
    }

    /// Scene-linear RGB in this encoding's gamut → code value RGB.
    public func encode(_ rgb: Vec3) -> Vec3 {
        let t = transfer
        return rgb.map { t.encode($0) }
    }

    /// Full conversion of a code-value triple from one encoding to another.
    public static func convert(_ rgb: Vec3, from src: ColorEncoding, to dst: ColorEncoding) -> Vec3 {
        if src == dst { return rgb }
        let m = Gamut.conversion(from: src.gamut, to: dst.gamut)
        return dst.encode(m * src.decode(rgb))
    }
}

/// How faithful a log recording is to real scene light. Shown to the user as a badge so
/// the app never passes off a synthetic profile as the real thing.
public enum LogAuthenticity: String, Codable, Sendable {
    /// Encoded by Apple's image signal processor (Apple Log, Apple Log 2, HLG, Rec.709).
    case native
    /// Exact mathematical re-encode of Apple's scene-referred log (e.g. Apple Log → LogC4).
    case transcoded
    /// Built from Bayer sensor data debayered by this app.
    case sensorRAW
    /// Estimated from a display-referred source (HLG / Rec.709). Not scene-accurate.
    case synthetic

    public var label: String {
        switch self {
        case .native: return "NATIVE"
        case .transcoded: return "EXACT"
        case .sensorRAW: return "SENSOR"
        case .synthetic: return "SYNTH"
        }
    }

    public var explanation: String {
        switch self {
        case .native:
            return "Encoded directly by the iPhone image pipeline."
        case .transcoded:
            return "Exact re-encode of Apple Log scene data into this curve and gamut."
        case .sensorRAW:
            return "Encoded from Bayer sensor data debayered by this app, bypassing Apple's processing."
        case .synthetic:
            return "Estimated from a tone-mapped source. Use Apple Log or Sensor RAW for scene-accurate log."
        }
    }
}
