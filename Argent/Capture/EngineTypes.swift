import Foundation
import AVFoundation
import CoreGraphics
import CoreVideo
import CoreMedia

// Values exchanged between `CaptureEngine` (session queue) and `CameraModel` (main actor).

/// A recording colour encoding the current engine and format can deliver, with how faithful it is.
struct EncodingOption: Identifiable, Equatable {
    let encoding: ColorEncoding
    let authenticity: LogAuthenticity

    var id: String { encoding.rawValue }
}

/// What the user asked the video side to be. The engine resolves it against the hardware.
struct VideoSetup: Equatable, Codable {
    var engine: VideoEngine = .native
    /// `VideoFormatOption.id`; nil picks the engine's default.
    var formatID: String?
    var frameRate: Double = 24
    var encoding: ColorEncoding = .rec709
    var codec: VideoCodec = .hevc
    var stabilization: StabilizationMode = .off
    var audioFormat: AudioFormat = .aac
    var recordsAudio = true
}

/// Everything needed to (re)configure the capture session.
struct EngineConfiguration: Equatable {
    var mode: CaptureMode = .photo
    /// `LensDescriptor.id`; nil picks the main back camera.
    var lensID: String?
    var video = VideoSetup()
    var wantsProRAW = false
}

/// Ranges of the active camera and format.
struct DeviceLimits: Equatable {
    var minISO: Float = 25
    var maxISO: Float = 3200
    /// Exposure time range in seconds.
    var minShutter: Double = 1.0 / 8000.0
    var maxShutter: Double = 1.0
    var minZoom: CGFloat = 1
    var maxZoom: CGFloat = 1
    var minBias: Float = -4
    var maxBias: Float = 4
    var supportsManualExposure = false
    var supportsManualFocus = false
    var supportsManualWhiteBalance = false
    var supportsTapToFocus = false
    var supportsTapToExpose = false
    var hasTorch = false
    var aperture: Float = 1.8
}

/// Live camera state, refreshed several times per second.
struct LiveReadout: Equatable {
    var iso: Float = 100
    /// Exposure time in seconds.
    var shutter: Double = 1.0 / 60.0
    var lensPosition: Float = 0.5
    var kelvin: Float = 5600
    var tint: Float = 0
    /// Metered exposure relative to the target, in stops.
    var exposureOffset: Float = 0
    var bias: Float = 0
    var zoom: CGFloat = 1
    var isAdjustingFocus = false
}

/// Snapshot the engine publishes after every (re)configuration.
struct EngineState: Equatable {
    var mode: CaptureMode = .photo
    var lenses: [LensDescriptor] = []
    var lensID: String?
    var isFrontCamera = false

    // Video
    var video = VideoSetup()
    var engines: [VideoEngine] = [.native]
    var formats: [VideoFormatOption] = []
    var frameRates: [Double] = []
    var encodings: [EncodingOption] = []
    var codecs: [VideoCodec] = []
    var stabilizationModes: [StabilizationMode] = [.off]
    /// Pixel size of the frames being recorded with the current setup.
    var recordWidth = 0
    var recordHeight = 0
    /// Pixel size of the camera stream that feeds the preview (unrotated sensor orientation).
    var streamWidth = 0
    var streamHeight = 0

    // Photo
    var photo = PhotoCapabilities(rawModes: [.off], processedFormats: [.none, .heif, .jpeg],
                                  maxDimensionOptions: [], supportsJPEGXLCompressedRAW: false,
                                  supportsFlash: false)

    var limits = DeviceLimits()
    /// True when the system camera preview layer must be shown instead of the Metal preview (ProRes RAW).
    var usesSystemPreview = false
    /// Non-fatal notes about the current setup, e.g. why an option was changed.
    var notice: String?
}

struct ClipSummary: Equatable {
    var fileName: String
    var duration: Double
    var frames: Int
    var droppedFrames: Int
    var destination: StorageDestination
    /// Average delivered frame rate (Sensor RAW only).
    var measuredFrameRate: Double?
}

struct RecordingProgress: Equatable {
    var duration: Double = 0
    var frames = 0
    var droppedFrames = 0
    var measuredFrameRate: Double?
}

enum EngineEvent {
    case authorization(camera: Bool, microphone: Bool)
    case configured(EngineState)
    case readout(LiveReadout)
    case scopes(ScopeData)
    case audioLevels(AudioLevels)
    case recordingStarted(startTimecodeFrame: Int, frameQuanta: Int)
    case recordingProgress(RecordingProgress)
    case recordingFinished(Result<ClipSummary, CaptureError>)
    case photoFinished(Result<PhotoCaptureResult, CaptureError>)
    case interruption(active: Bool, reason: String?)
    case subjectAreaChanged
    case notice(CaptureError)
}

/// How the look is applied to video.
struct LookSetup: Equatable {
    var look: Look = .none
    /// Burn the look into the recording instead of only monitoring through it.
    var bakeIntoVideo = false
}

extension CMVideoDimensions {
    var megapixelLabel: String {
        let mp = Double(width) * Double(height) / 1_000_000
        return String(format: mp >= 10 ? "%.0f MP" : "%.1f MP", mp)
    }
}

/// How a Sensor RAW recording is cut out of the 4:3 Bayer frame.
enum SensorRAWFraming: String, CaseIterable, Identifiable {
    /// The whole sensor at full resolution.
    case openGate = "raw-open"
    /// 16:9 across the full sensor width, delivered as UHD.
    case uhd = "raw-uhd"
    /// The whole sensor, each 2×2 Bayer block binned to one pixel.
    case openGateHalf = "raw-open-half"
    /// 16:9 across the full sensor width, binned, delivered as 1080p.
    case hd = "raw-hd"
    /// A pixel-for-pixel 1080p window from the centre of the sensor (about a 2× crop).
    case hdCrop = "raw-hd-crop"

    var id: String { rawValue }

    struct Plan: Equatable {
        var width: Int
        var height: Int
        var halfResolution: Bool
        /// Region of the developed frame that is recorded, normalised 0…1.
        var crop: CGRect
    }

    private static func even(_ value: Double) -> Int {
        max(2, Int(value / 2.0) * 2)
    }

    func plan(rawWidth: Int, rawHeight: Int) -> Plan {
        let w = Double(max(rawWidth, 2))
        let h = Double(max(rawHeight, 2))
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let wideHeight = min(h, (w * 9.0 / 16.0).rounded())
        let wideCrop = CGRect(x: 0, y: (h - wideHeight) / 2.0 / h, width: 1, height: wideHeight / h)

        switch self {
        case .openGate:
            return Plan(width: SensorRAWFraming.even(w), height: SensorRAWFraming.even(h),
                        halfResolution: false, crop: unit)
        case .openGateHalf:
            return Plan(width: SensorRAWFraming.even(w / 2), height: SensorRAWFraming.even(h / 2),
                        halfResolution: true, crop: unit)
        case .uhd:
            if w >= 3840 {
                return Plan(width: 3840, height: 2160, halfResolution: false, crop: wideCrop)
            }
            return Plan(width: SensorRAWFraming.even(w), height: SensorRAWFraming.even(wideHeight),
                        halfResolution: false, crop: wideCrop)
        case .hd:
            if w / 2 >= 1920 {
                return Plan(width: 1920, height: 1080, halfResolution: true, crop: wideCrop)
            }
            return Plan(width: SensorRAWFraming.even(w / 2), height: SensorRAWFraming.even(wideHeight / 2),
                        halfResolution: true, crop: wideCrop)
        case .hdCrop:
            let cw = min(1920.0, w)
            let ch = min(1080.0, h)
            let crop = CGRect(x: (w - cw) / 2.0 / w, y: (h - ch) / 2.0 / h, width: cw / w, height: ch / h)
            return Plan(width: SensorRAWFraming.even(cw), height: SensorRAWFraming.even(ch),
                        halfResolution: false, crop: crop)
        }
    }

    func label(rawWidth: Int) -> String {
        let k = String(format: "%.1fK", Double(rawWidth) / 1000.0)
        let halfK = String(format: "%.1fK", Double(rawWidth) / 2000.0)
        switch self {
        case .openGate: return "Open Gate \(k)"
        case .uhd: return rawWidth >= 3840 ? "4K" : "\(k) 16:9"
        case .openGateHalf: return "Open Gate \(halfK)"
        case .hd: return "1080p"
        case .hdCrop: return "1080p 2× Crop"
        }
    }

    /// Frame rates offered for Sensor RAW. What a phone really sustains is measured while recording.
    static let frameRates: [Double] = [12, 15, 18, 20, 23.976, 24, 25, 29.97, 30]
}

/// Colour tags for frames the app renders itself.
enum PixelBufferTags {
    /// Tags a rendered frame as Rec.709 (the container convention for display video and third-party log).
    static func applyRec709(to pixelBuffer: CVPixelBuffer) {
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey,
                              kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey,
                              kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }
}
