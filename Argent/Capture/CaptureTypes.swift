import Foundation
import AVFoundation
import CoreMedia
import CoreGraphics

// Shared value types used by the capture engine, the renderer, the recorders and the interface.

enum CaptureMode: String, Codable, CaseIterable, Identifiable {
    case photo
    case video

    var id: String { rawValue }
    var label: String { self == .photo ? "PHOTO" : "VIDEO" }
}

/// Where the video signal comes from.
enum VideoEngine: String, Codable, CaseIterable, Identifiable {
    /// Apple's image pipeline: autofocus, stabilisation, high frame rates, Apple Log / Log 2 / HLG.
    case native
    /// Bayer video through Apple's ProRes RAW path (iPhone 17 Pro and later, external storage).
    case proResRAW
    /// Bayer frames pulled from the sensor and debayered by this app. Works on any iPhone.
    case sensorRAW

    var id: String { rawValue }

    var label: String {
        switch self {
        case .native: return "Native"
        case .proResRAW: return "ProRes RAW"
        case .sensorRAW: return "Sensor RAW"
        }
    }

    var detail: String {
        switch self {
        case .native:
            return "Apple's image pipeline. Autofocus, stabilisation and high frame rates."
        case .proResRAW:
            return "Bayer sensor data in Apple ProRes RAW. Needs external storage."
        case .sensorRAW:
            return "Bayer frames debayered by Argent, bypassing Apple's processing. Focus locks while recording."
        }
    }
}

enum ChromaSubsampling: Equatable {
    case s420, s422, s444

    /// Horizontal and vertical luma samples per chroma sample.
    var factors: (x: Int, y: Int) {
        switch self {
        case .s420: return (2, 2)
        case .s422: return (2, 1)
        case .s444: return (1, 1)
        }
    }
}

enum VideoCodec: String, Codable, CaseIterable, Identifiable {
    case hevc
    case proRes422Proxy
    case proRes422LT
    case proRes422
    case proRes422HQ
    case proRes4444
    case proRes4444XQ
    case proResRAW
    case proResRAWHQ
    case cinemaDNG

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hevc: return "HEVC 10-bit"
        case .proRes422Proxy: return "ProRes 422 Proxy"
        case .proRes422LT: return "ProRes 422 LT"
        case .proRes422: return "ProRes 422"
        case .proRes422HQ: return "ProRes 422 HQ"
        case .proRes4444: return "ProRes 4444"
        case .proRes4444XQ: return "ProRes 4444 XQ"
        case .proResRAW: return "ProRes RAW"
        case .proResRAWHQ: return "ProRes RAW HQ"
        case .cinemaDNG: return "CinemaDNG"
        }
    }

    var shortLabel: String {
        switch self {
        case .hevc: return "HEVC"
        case .proRes422Proxy: return "PROXY"
        case .proRes422LT: return "422 LT"
        case .proRes422: return "422"
        case .proRes422HQ: return "422 HQ"
        case .proRes4444: return "4444"
        case .proRes4444XQ: return "4444 XQ"
        case .proResRAW: return "RAW"
        case .proResRAWHQ: return "RAW HQ"
        case .cinemaDNG: return "DNG"
        }
    }

    /// The AVFoundation codec, or nil for CinemaDNG (written as a DNG sequence).
    var avCodec: AVVideoCodecType? {
        switch self {
        case .hevc: return .hevc
        case .proRes422Proxy: return .proRes422Proxy
        case .proRes422LT: return .proRes422LT
        case .proRes422: return .proRes422
        case .proRes422HQ: return .proRes422HQ
        case .proRes4444: return .proRes4444
        case .proRes4444XQ: return .appleProRes4444XQ
        case .proResRAW: return .proResRAW
        case .proResRAWHQ: return .proResRAWHQ
        case .cinemaDNG: return nil
        }
    }

    var isProResRAW: Bool { self == .proResRAW || self == .proResRAWHQ }
    var isRAW: Bool { isProResRAW || self == .cinemaDNG }
    var isProRes: Bool {
        switch self {
        case .proRes422Proxy, .proRes422LT, .proRes422, .proRes422HQ, .proRes4444, .proRes4444XQ: return true
        default: return false
        }
    }

    var chroma: ChromaSubsampling {
        switch self {
        case .hevc: return .s420
        case .proRes4444, .proRes4444XQ: return .s444
        default: return .s422
        }
    }

    /// Approximate megabits per second at 3840×2160, 30 fps (Apple ProRes white paper targets,
    /// scaled linearly by pixel count and frame rate for other formats).
    var megabitsPerSecondAt4K30: Double {
        switch self {
        case .hevc: return 55
        case .proRes422Proxy: return 182
        case .proRes422LT: return 410
        case .proRes422: return 589
        case .proRes422HQ: return 884
        case .proRes4444: return 1326
        case .proRes4444XQ: return 1989
        case .proResRAW: return 700
        case .proResRAWHQ: return 1050
        case .cinemaDNG: return 2600
        }
    }
}

enum StabilizationMode: String, Codable, CaseIterable, Identifiable {
    case off, standard, cinematic, cinematicExtended, cinematicExtendedEnhanced

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .standard: return "Standard"
        case .cinematic: return "Cinematic"
        case .cinematicExtended: return "Extended"
        case .cinematicExtendedEnhanced: return "Enhanced"
        }
    }

    var avMode: AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .standard: return .standard
        case .cinematic: return .cinematic
        case .cinematicExtended: return .cinematicExtended
        case .cinematicExtendedEnhanced: return .cinematicExtendedEnhanced
        }
    }
}

/// A physical camera the user can pick.
struct LensDescriptor: Identifiable, Equatable {
    /// `AVCaptureDevice.uniqueID`.
    let id: String
    /// "0.5×", "1×", "4×", "Front".
    let label: String
    let isFront: Bool
    /// 35 mm-equivalent focal length in millimetres, when known.
    let focalLength35: Double?
    /// Fixed lens aperture (f-number).
    let aperture: Double
}

/// A recordable resolution for the selected lens and engine.
struct VideoFormatOption: Identifiable, Equatable {
    let id: String
    /// "4K", "1080p", "4.2K Open Gate".
    let label: String
    let width: Int
    let height: Int
    /// True when the format reads the full 4:3 sensor area.
    let isOpenGate: Bool
    /// Frame rates this format can run at, ascending.
    let frameRates: [Double]
    let supportsAppleLog: Bool
    let supportsAppleLog2: Bool
    let supportsHLG: Bool
    let supportsProResRAW: Bool

    var aspectLabel: String {
        let r = Double(width) / Double(max(height, 1))
        if abs(r - 16.0 / 9.0) < 0.02 { return "16:9" }
        if abs(r - 4.0 / 3.0) < 0.02 { return "4:3" }
        if abs(r - 17.0 / 9.0) < 0.03 { return "17:9" }
        if abs(r - 3.0 / 2.0) < 0.02 { return "3:2" }
        if abs(r - 1.0) < 0.02 { return "1:1" }
        return String(format: "%.2f:1", r)
    }

    var dimensionsLabel: String { "\(width)×\(height)" }
}

// MARK: Photo

enum PhotoRAWMode: String, Codable, CaseIterable, Identifiable {
    case off
    /// Unprocessed single-exposure Bayer data in a DNG.
    case bayer
    /// Apple ProRAW: multi-frame fused, demosaiced, linear DNG.
    case proRAW

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .bayer: return "RAW"
        case .proRAW: return "ProRAW"
        }
    }
}

enum PhotoProcessedFormat: String, Codable, CaseIterable, Identifiable {
    case none
    case heif
    case jpeg
    case jpegXL
    case tiff

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "None"
        case .heif: return "HEIF"
        case .jpeg: return "JPEG"
        case .jpegXL: return "JPEG XL"
        case .tiff: return "TIFF"
        }
    }

    var fileExtension: String {
        switch self {
        case .none: return ""
        case .heif: return "heic"
        case .jpeg: return "jpg"
        case .jpegXL: return "jxl"
        case .tiff: return "tif"
        }
    }

    /// Bit depths per channel this container can carry.
    var bitDepths: [Int] {
        switch self {
        case .none: return []
        case .heif: return [8, 10]
        case .jpeg: return [8]
        case .jpegXL: return [8, 16]
        case .tiff: return [8, 16]
        }
    }
}

/// How the processed (non-RAW) photo is produced.
enum PhotoProcessing: String, Codable, CaseIterable, Identifiable {
    /// Apple's computational pipeline (Deep Fusion, Smart HDR).
    case apple
    /// One Bayer exposure developed by Argent with no multi-frame fusion or AI.
    case natural

    var id: String { rawValue }
    var label: String { self == .apple ? "Apple" : "Natural" }

    var detail: String {
        switch self {
        case .apple: return "Apple's multi-frame processing, then your recipe."
        case .natural: return "A single RAW exposure developed by Argent. No fusion, no AI sharpening."
        }
    }
}

enum PhotoAspect: String, Codable, CaseIterable, Identifiable {
    case r4x3, r3x2, r16x9, r1x1, r65x24

    var id: String { rawValue }

    var label: String {
        switch self {
        case .r4x3: return "4:3"
        case .r3x2: return "3:2"
        case .r16x9: return "16:9"
        case .r1x1: return "1:1"
        case .r65x24: return "65:24"
        }
    }

    /// Width divided by height for a landscape frame.
    var ratio: Double {
        switch self {
        case .r4x3: return 4.0 / 3.0
        case .r3x2: return 3.0 / 2.0
        case .r16x9: return 16.0 / 9.0
        case .r1x1: return 1.0
        case .r65x24: return 65.0 / 24.0
        }
    }
}

enum FlashSetting: String, Codable, CaseIterable, Identifiable {
    case off, auto, on

    var id: String { rawValue }

    var avMode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
        }
    }

    var symbol: String {
        switch self {
        case .off: return "bolt.slash"
        case .auto: return "bolt.badge.automatic"
        case .on: return "bolt.fill"
        }
    }
}

/// Everything needed for one photo capture.
struct PhotoRequest {
    var raw: PhotoRAWMode
    var processed: PhotoProcessedFormat
    var bitDepth: Int
    var processing: PhotoProcessing
    var look: Look
    var aspect: PhotoAspect
    var maxDimensions: CMVideoDimensions
    var flash: FlashSetting
    /// 0…1 lossy quality for JPEG / HEIF / JPEG XL.
    var quality: Double
    /// Rotation to apply so the photo is upright, in degrees (0, 90, 180, 270).
    var rotationAngle: CGFloat
    var destination: StorageDestination
    var prefersJPEGXLCompressedRAW: Bool
}

// MARK: Exposure, focus, white balance

enum ExposureMode: String, Codable, CaseIterable, Identifiable {
    /// Fully automatic.
    case auto
    /// Fixed shutter, ISO follows the meter (the usual way to hold a 180° shutter).
    case shutterPriority
    /// Fixed shutter and ISO.
    case manual

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "AUTO"
        case .shutterPriority: return "S"
        case .manual: return "M"
        }
    }
}

enum FocusSetting: String, Codable, CaseIterable, Identifiable {
    case auto, manual
    var id: String { rawValue }
}

enum WhiteBalanceSetting: String, Codable, CaseIterable, Identifiable {
    case auto, locked, manual
    var id: String { rawValue }
}

struct WhiteBalancePreset: Identifiable, Equatable {
    let id: String
    let label: String
    let symbol: String
    let kelvin: Float

    static let all: [WhiteBalancePreset] = [
        WhiteBalancePreset(id: "tungsten", label: "Tungsten", symbol: "lightbulb", kelvin: 3200),
        WhiteBalancePreset(id: "fluorescent", label: "Fluorescent", symbol: "light.strip.2", kelvin: 4200),
        WhiteBalancePreset(id: "daylight", label: "Daylight", symbol: "sun.max", kelvin: 5600),
        WhiteBalancePreset(id: "cloudy", label: "Cloudy", symbol: "cloud", kelvin: 6500),
        WhiteBalancePreset(id: "shade", label: "Shade", symbol: "house", kelvin: 7500)
    ]
}

// MARK: Storage

enum StorageDestination: Equatable, Hashable {
    /// The Photos library.
    case photoLibrary
    /// The app's Documents folder (visible in the Files app).
    case appDocuments
    /// An external drive, identified by `AVExternalStorageDevice.uuid`.
    case external(UUID)

    var label: String {
        switch self {
        case .photoLibrary: return "Photos"
        case .appDocuments: return "Files"
        case .external: return "External"
        }
    }
}

struct ExternalDrive: Identifiable, Equatable {
    let id: UUID
    let name: String
    let freeBytes: Int64
    let totalBytes: Int64
    let isRecommendedForCapture: Bool
}

// MARK: Monitoring

struct MonitorTools: Equatable {
    var zebras = false
    /// Display level (0…1) above which zebras are drawn.
    var zebraLevel: Float = 0.95
    var falseColor = false
    var focusPeaking = false
    /// Anamorphic de-squeeze factor for the preview (1 = spherical).
    var desqueeze: Float = 1
    /// Show the signal through the monitor LUT (false = raw signal, e.g. flat log).
    var viewAssist = true
}

enum FrameGuide: String, Codable, CaseIterable, Identifiable {
    case none, r239, r2, r185, r16x9, r4x3, r1x1, r4x5, r9x16

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "Off"
        case .r239: return "2.39:1"
        case .r2: return "2:1"
        case .r185: return "1.85:1"
        case .r16x9: return "16:9"
        case .r4x3: return "4:3"
        case .r1x1: return "1:1"
        case .r4x5: return "4:5"
        case .r9x16: return "9:16"
        }
    }

    var ratio: Double? {
        switch self {
        case .none: return nil
        case .r239: return 2.39
        case .r2: return 2.0
        case .r185: return 1.85
        case .r16x9: return 16.0 / 9.0
        case .r4x3: return 4.0 / 3.0
        case .r1x1: return 1.0
        case .r4x5: return 4.0 / 5.0
        case .r9x16: return 9.0 / 16.0
        }
    }
}

/// Luma histogram and waveform of the current frame, produced a few times per second.
struct ScopeData: Equatable {
    /// 128 bins, normalised so the tallest bin is 1.
    var histogram: [Float] = []
    /// Fraction of pixels at or above the clipping level.
    var clippedHigh: Float = 0
    /// Fraction of pixels at or below black.
    var clippedLow: Float = 0
    /// Waveform density, `waveformColumns × waveformRows`, row 0 = brightest, values 0…1.
    var waveform: [Float] = []
    var waveformColumns = 0
    var waveformRows = 0
}

struct AudioLevels: Equatable {
    /// Peak level per channel in dBFS (−160 = silence).
    var left: Float = -160
    var right: Float = -160
}

enum AudioFormat: String, Codable, CaseIterable, Identifiable {
    case aac, pcm
    var id: String { rawValue }
    var label: String { self == .aac ? "AAC" : "PCM 24-bit" }
}

// MARK: Errors

struct CaptureError: LocalizedError, Equatable {
    let title: String
    let message: String

    var errorDescription: String? { message }

    init(_ title: String, _ message: String) {
        self.title = title
        self.message = message
    }
}

// MARK: Frame rates

enum FrameRates {
    /// Rates offered in the interface when the active format supports them.
    static let standard: [Double] = [23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60, 100, 120, 240]

    /// Exact frame duration, using 1001-based timing for NTSC rates.
    static func duration(for fps: Double) -> CMTime {
        switch fps {
        case 23.976: return CMTime(value: 1001, timescale: 24000)
        case 29.97: return CMTime(value: 1001, timescale: 30000)
        case 59.94: return CMTime(value: 1001, timescale: 60000)
        default:
            let rounded = fps.rounded()
            if abs(fps - rounded) < 0.001 {
                return CMTime(value: 1, timescale: CMTimeScale(rounded))
            }
            return CMTime(value: 1000, timescale: CMTimeScale((fps * 1000).rounded()))
        }
    }

    static func label(_ fps: Double) -> String {
        if abs(fps - fps.rounded()) < 0.001 { return String(Int(fps.rounded())) }
        return String(format: "%.2f", fps)
    }

    /// Nominal integer rate used for timecode (24 for 23.976, 30 for 29.97…).
    static func timecodeQuanta(for fps: Double) -> Int {
        Int(fps.rounded())
    }
}
