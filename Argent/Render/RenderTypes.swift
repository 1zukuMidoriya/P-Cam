import Foundation
import CoreVideo
import CoreGraphics

// Value types shared between the capture engine and the Metal renderer.

enum YCbCrMatrix: Int32, Equatable {
    case rec601 = 0
    case rec709 = 1
    case rec2020 = 2

    /// Luma coefficients (Kr, Kb).
    var coefficients: (kr: Double, kb: Double) {
        switch self {
        case .rec601: return (0.299, 0.114)
        case .rec709: return (0.2126, 0.0722)
        case .rec2020: return (0.2627, 0.0593)
        }
    }

    /// Reads the matrix a pixel buffer is tagged with. Untagged buffers are treated as Rec.709.
    static func of(_ pixelBuffer: CVPixelBuffer) -> YCbCrMatrix {
        guard let value = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) else {
            return .rec709
        }
        let name = value as? String ?? ""
        if name == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) { return .rec2020 }
        if name == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) { return .rec601 }
        return .rec709
    }

    var attachmentValue: CFString {
        switch self {
        case .rec601: return kCVImageBufferYCbCrMatrix_ITU_R_601_4
        case .rec709: return kCVImageBufferYCbCrMatrix_ITU_R_709_2
        case .rec2020: return kCVImageBufferYCbCrMatrix_ITU_R_2020
        }
    }
}

/// How the camera signal is turned back into scene-linear light before a log transcode.
enum SourceDecode: Int32, Equatable {
    case none = 0
    case appleLog = 1
    case hlg = 2
    case rec709 = 3

    init(for encoding: ColorEncoding) {
        switch encoding {
        case .appleLog, .appleLog2: self = .appleLog
        case .hlg2020: self = .hlg
        case .rec709: self = .rec709
        default: self = .none
        }
    }
}

/// An exact, LUT-free log transcode: decode → gamut matrix → encode.
struct LogTranscode: Equatable {
    var decode: SourceDecode
    /// Scene-linear source gamut → target gamut.
    var matrix: Mat3
    /// Target log curve.
    var curve: LogCurve
}

/// Everything the renderer needs to turn camera frames into the recorded signal and the monitor picture.
/// Built whenever a setting changes, never per frame.
struct RenderConfiguration: Equatable {
    /// Camera signal → recorded signal. Nil when the camera already delivers the recorded signal.
    var transcode: LogTranscode?
    /// Creative look burned into the recording (recorded signal → display Rec.709). Nil for clean recording.
    var bakeLUT: LUT3D?
    /// Recorded signal → monitor picture. Nil shows the signal untouched.
    var monitorLUT: LUT3D?
    /// Film grain, 0…1, and its size in pixels.
    var grainAmount: Float = 0
    var grainScale: Float = 1
    /// Burn grain into the recording as well as the monitor.
    var bakeGrain = false
    /// Matrix used for the YCbCr the renderer writes.
    var outputMatrix: YCbCrMatrix = .rec709

    /// True when frames must go through the GPU before they are recorded.
    var requiresProcessing: Bool { transcode != nil || bakeLUT != nil || (bakeGrain && grainAmount > 0) }

    static let passthrough = RenderConfiguration()
}

/// Colour-filter layout of a Bayer frame, named by its top-left 2×2 block.
enum BayerPattern: Int32, Equatable {
    case rggb = 0
    case grbg = 1
    case gbrg = 2
    case bggr = 3

    /// Position of the red sample inside the 2×2 block.
    var redOffset: (x: Int32, y: Int32) {
        switch self {
        case .rggb: return (0, 0)
        case .grbg: return (1, 0)
        case .gbrg: return (0, 1)
        case .bggr: return (1, 1)
        }
    }

    init?(pixelFormat: OSType) {
        switch pixelFormat {
        case kCVPixelFormatType_14Bayer_RGGB: self = .rggb
        case kCVPixelFormatType_14Bayer_GRBG: self = .grbg
        case kCVPixelFormatType_14Bayer_GBRG: self = .gbrg
        case kCVPixelFormatType_14Bayer_BGGR: self = .bggr
        default: return nil
        }
    }
}

/// Lens-shading gains from a DNG `GainMap` opcode set, one plane per Bayer position
/// (index = y * 2 + x of the 2×2 block). Gains are sampled bilinearly across the frame.
struct LensShadingMap: Equatable {
    var columns: Int
    var rows: Int
    /// `rows × columns × 4` gains, row-major, four Bayer planes interleaved.
    var gains: [Float]
}

/// How to develop one Bayer frame into the recorded signal.
struct RawDevelopParameters: Equatable {
    var pattern: BayerPattern
    /// Sensor black and white levels in raw sample units.
    var blackLevel: Float
    var whiteLevel: Float
    /// White-balance multipliers applied before demosaicing (R, G, B), green = 1.
    var whiteBalanceGains: Vec3
    /// White-balanced camera RGB → scene-linear target gamut.
    var cameraToTarget: Mat3
    /// Linear gain that places 18 % grey at 0.18.
    var exposureGain: Float
    /// Target log curve, or nil to output display-referred Rec.709 gamma.
    var curve: LogCurve?
    var shading: LensShadingMap?
    /// Produce a half-resolution frame by binning each 2×2 Bayer block.
    var halfResolution: Bool
    /// Region of the developed frame to record, in normalised 0…1 coordinates.
    var crop: CGRect
    /// Level where the sensor clips, as a fraction of white − black (1 = the white level). Every channel is
    /// clipped there so blown highlights stay neutral.
    var saturation: Float = 1
}

/// What the scopes are computed from.
struct ScopeConfiguration: Equatable {
    var histogram = true
    var waveform = false
}
