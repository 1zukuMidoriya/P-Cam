import Foundation
import AVFoundation
import CoreMedia
import CoreVideo

/// Where the recorded signal comes from for a requested encoding on the native engine.
struct SourcePlan: Equatable {
    /// Colour space the camera is switched to.
    var colorSpace: AVCaptureColorSpace
    /// Encoding of the frames the camera then delivers.
    var source: ColorEncoding
    /// Exact maths that turn the camera signal into the requested encoding; nil when the camera delivers it directly.
    var transcode: LogTranscode?
    var authenticity: LogAuthenticity
}

/// Stateless helpers that read what the cameras of this iPhone can do.
enum DeviceCatalog {
    // MARK: Cameras

    static func discoverDevices() -> [AVCaptureDevice] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video,
            position: .unspecified)
        let back = session.devices.filter { $0.position == .back }.sorted { rank($0) < rank($1) }
        let front = session.devices.filter { $0.position == .front }.sorted { rank($0) > rank($1) }
        return back + front
    }

    private static func rank(_ device: AVCaptureDevice) -> Double {
        let focal = Double(device.nominalFocalLengthIn35mmFilm)
        if focal > 0 { return focal }
        switch device.deviceType {
        case .builtInUltraWideCamera: return 13
        case .builtInTelephotoCamera: return 77
        default: return 26
        }
    }

    static func defaultDevice(in devices: [AVCaptureDevice]) -> AVCaptureDevice? {
        devices.first { $0.position == .back && $0.deviceType == .builtInWideAngleCamera }
            ?? devices.first { $0.position == .back }
            ?? devices.first
    }

    static func lensDescriptors(for devices: [AVCaptureDevice]) -> [LensDescriptor] {
        let backWide = devices.first { $0.position == .back && $0.deviceType == .builtInWideAngleCamera }
        let reference = backWide.map { Double($0.nominalFocalLengthIn35mmFilm) } ?? 0
        let frontCount = devices.filter { $0.position == .front }.count

        return devices.map { device in
            let focal = Double(device.nominalFocalLengthIn35mmFilm)
            let label: String
            if device.position == .front {
                if frontCount > 1, device.deviceType == .builtInUltraWideCamera {
                    label = "Front 0.5×"
                } else {
                    label = "Front"
                }
            } else if focal > 0, reference > 0 {
                label = zoomLabel(focal / reference)
            } else {
                switch device.deviceType {
                case .builtInUltraWideCamera: label = "0.5×"
                case .builtInTelephotoCamera: label = "Tele"
                default: label = "1×"
                }
            }
            return LensDescriptor(id: device.uniqueID,
                                  label: label,
                                  isFront: device.position == .front,
                                  focalLength35: focal > 0 ? focal : nil,
                                  aperture: Double(device.lensAperture))
        }
    }

    private static func zoomLabel(_ ratio: Double) -> String {
        let snapped = (ratio * 2).rounded() / 2
        let value = abs(ratio - snapped) < 0.13 ? snapped : (ratio * 10).rounded() / 10
        if abs(value - value.rounded()) < 0.01 {
            return "\(Int(value.rounded()))×"
        }
        return String(format: "%.1f×", value)
    }

    // MARK: Format facts

    static func dimensions(of format: AVCaptureDevice.Format) -> CMVideoDimensions {
        CMVideoFormatDescriptionGetDimensions(format.formatDescription)
    }

    static func pixelFormat(of format: AVCaptureDevice.Format) -> OSType {
        CMFormatDescriptionGetMediaSubType(format.formatDescription)
    }

    static func isTenBit(_ pixelFormat: OSType) -> Bool {
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarFullRange:
            return true
        default:
            return false
        }
    }

    /// Camera pixel formats the renderer understands.
    static func isUsablePixelFormat(_ pixelFormat: OSType) -> Bool {
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return true
        default:
            return isTenBit(pixelFormat)
        }
    }

    static func supports(_ format: AVCaptureDevice.Format, frameRate: Double) -> Bool {
        format.videoSupportedFrameRateRanges.contains { range in
            frameRate >= range.minFrameRate - 0.01 && frameRate <= range.maxFrameRate + 0.01
        }
    }

    static func maxFrameRate(of format: AVCaptureDevice.Format) -> Double {
        format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
    }

    private static func aspect(_ d: CMVideoDimensions) -> Double {
        Double(d.width) / Double(max(d.height, 1))
    }

    private static func isFourByThree(_ d: CMVideoDimensions) -> Bool {
        abs(aspect(d) - 4.0 / 3.0) < 0.02
    }

    static func optionID(width: Int, height: Int) -> String {
        "\(width)x\(height)"
    }

    private static func optionLabel(_ d: CMVideoDimensions) -> String {
        let w = Int(d.width)
        let h = Int(d.height)
        if isFourByThree(d) {
            return String(format: "Open Gate %.1fK", Double(w) / 1000.0)
        }
        switch (w, h) {
        case (3840, 2160): return "4K"
        case (4096, 2160): return "4K DCI"
        case (1920, 1080): return "1080p"
        case (1280, 720): return "720p"
        case (2560, 1440): return "1440p"
        default: return "\(w)×\(h)"
        }
    }

    // MARK: Video formats (native engine)

    /// Recordable sizes of a camera, largest first.
    static func videoOptions(for device: AVCaptureDevice) -> [VideoFormatOption] {
        struct Bucket {
            var dims: CMVideoDimensions
            var formats: [AVCaptureDevice.Format]
        }
        var buckets: [String: Bucket] = [:]
        for format in device.formats {
            let d = dimensions(of: format)
            guard d.width >= 1280, d.height >= 720, isUsablePixelFormat(pixelFormat(of: format)) else { continue }
            let key = optionID(width: Int(d.width), height: Int(d.height))
            if buckets[key] == nil {
                buckets[key] = Bucket(dims: d, formats: [])
            }
            buckets[key]?.formats.append(format)
        }

        var options: [VideoFormatOption] = []
        for (key, bucket) in buckets {
            let rates = FrameRates.standard.filter { rate in
                bucket.formats.contains { supports($0, frameRate: rate) }
            }
            guard !rates.isEmpty else { continue }
            var spaces = Set<AVCaptureColorSpace>()
            for format in bucket.formats {
                spaces.formUnion(format.supportedColorSpaces)
            }
            options.append(VideoFormatOption(id: key,
                                             label: optionLabel(bucket.dims),
                                             width: Int(bucket.dims.width),
                                             height: Int(bucket.dims.height),
                                             isOpenGate: isFourByThree(bucket.dims),
                                             frameRates: rates,
                                             supportsAppleLog: spaces.contains(.appleLog),
                                             supportsAppleLog2: spaces.contains(.appleLog2),
                                             supportsHLG: spaces.contains(.HLG_BT2020),
                                             supportsProResRAW: false))
        }
        return options.sorted {
            let a = $0.width * $0.height
            let b = $1.width * $1.height
            if a != b { return a > b }
            return $0.width > $1.width
        }
    }

    // MARK: Bayer video formats (ProRes RAW engine)

    /// Pixel formats of the sensor modes that deliver undeveloped Bayer frames, which Apple ProRes RAW is
    /// encoded from.
    static let bayerVideoPixelFormats: [OSType] = [
        kCVPixelFormatType_96VersatileBayerPacked12,
        kCVPixelFormatType_16VersatileBayer
    ]

    static func isBayerVideoFormat(_ format: AVCaptureDevice.Format) -> Bool {
        bayerVideoPixelFormats.contains(pixelFormat(of: format))
    }

    /// Bayer video sizes of a camera, largest first. Empty on iPhones without ProRes RAW capture.
    static func rawVideoOptions(for device: AVCaptureDevice) -> [VideoFormatOption] {
        var sizes: [String: (dims: CMVideoDimensions, rates: Set<Double>)] = [:]
        for format in device.formats where isBayerVideoFormat(format) {
            let d = dimensions(of: format)
            let key = optionID(width: Int(d.width), height: Int(d.height))
            let rates = FrameRates.standard.filter { supports(format, frameRate: $0) }
            guard !rates.isEmpty else { continue }
            var entry = sizes[key] ?? (dims: d, rates: [])
            entry.rates.formUnion(rates)
            sizes[key] = entry
        }
        let options = sizes.map { key, entry -> VideoFormatOption in
            // The full sensor is taller than 16:9; on the 17 Pro it is 4224×3024.
            let openGate = aspect(entry.dims) < 1.5
            let label = openGate ? String(format: "Open Gate %.1fK", Double(entry.dims.width) / 1000.0)
                : optionLabel(entry.dims)
            return VideoFormatOption(id: key,
                                     label: label,
                                     width: Int(entry.dims.width),
                                     height: Int(entry.dims.height),
                                     isOpenGate: openGate,
                                     frameRates: FrameRates.standard.filter { entry.rates.contains($0) },
                                     supportsAppleLog: false,
                                     supportsAppleLog2: false,
                                     supportsHLG: false,
                                     supportsProResRAW: true)
        }
        return options.sorted {
            let a = $0.width * $0.height
            let b = $1.width * $1.height
            if a != b { return a > b }
            return $0.width > $1.width
        }
    }

    /// The Bayer sensor mode to activate for a size and frame rate.
    static func bestRawFormat(device: AVCaptureDevice, width: Int, height: Int, frameRate: Double) -> AVCaptureDevice.Format? {
        let candidates = device.formats.filter { format in
            let d = dimensions(of: format)
            return isBayerVideoFormat(format) && Int(d.width) == width && Int(d.height) == height
                && supports(format, frameRate: frameRate)
        }
        // A mode built for this frame rate beats a high-speed mode running slowly.
        return candidates.min { maxFrameRate(of: $0) < maxFrameRate(of: $1) }
    }

    static func defaultOption(in options: [VideoFormatOption]) -> VideoFormatOption? {
        options.first { $0.width == 3840 && $0.height == 2160 }
            ?? options.first { $0.width == 1920 && $0.height == 1080 }
            ?? options.first
    }

    /// Colour spaces any format of this size offers at this frame rate.
    static func colorSpaces(device: AVCaptureDevice, width: Int, height: Int, frameRate: Double) -> Set<AVCaptureColorSpace> {
        var spaces = Set<AVCaptureColorSpace>()
        for format in device.formats {
            let d = dimensions(of: format)
            guard Int(d.width) == width, Int(d.height) == height,
                  isUsablePixelFormat(pixelFormat(of: format)),
                  supports(format, frameRate: frameRate) else { continue }
            spaces.formUnion(format.supportedColorSpaces)
        }
        return spaces
    }

    /// The camera format to activate for a size, frame rate and colour space.
    static func bestFormat(device: AVCaptureDevice, width: Int, height: Int, frameRate: Double,
                           colorSpace: AVCaptureColorSpace) -> AVCaptureDevice.Format? {
        let candidates = device.formats.filter { format in
            let d = dimensions(of: format)
            return Int(d.width) == width && Int(d.height) == height
                && isUsablePixelFormat(pixelFormat(of: format))
                && supports(format, frameRate: frameRate)
                && format.supportedColorSpaces.contains(colorSpace)
        }

        func pixelRank(_ format: AVCaptureDevice.Format) -> Int {
            let pixel = pixelFormat(of: format)
            let is422 = pixel == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
                || pixel == kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
            let tenBit = isTenBit(pixel)
            switch colorSpace {
            case .appleLog, .appleLog2:
                return is422 ? 0 : (tenBit ? 1 : 2)
            case .HLG_BT2020:
                return tenBit ? (is422 ? 1 : 0) : 2
            default:
                // Display-referred video: 10-bit when the sensor mode offers it, otherwise full-range 8-bit.
                if tenBit { return is422 ? 1 : 0 }
                return pixel == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? 2 : 3
            }
        }

        return candidates.min { a, b in
            let ra = pixelRank(a)
            let rb = pixelRank(b)
            if ra != rb { return ra < rb }
            // A mode built for this frame rate beats a binned high-speed mode running slowly.
            let ma = maxFrameRate(of: a)
            let mb = maxFrameRate(of: b)
            if ma != mb { return ma < mb }
            return a.videoFieldOfView > b.videoFieldOfView
        }
    }

    // MARK: Photo format (also the Sensor RAW source)

    /// The full-sensor 4:3 format with the best photo quality.
    static func photoFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let eightBit = device.formats.filter { format in
            let pixel = pixelFormat(of: format)
            return pixel == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || pixel == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        let fourByThree = eightBit.filter { isFourByThree(dimensions(of: $0)) }
        var pool = fourByThree.filter { $0.isHighestPhotoQualitySupported }
        if pool.isEmpty { pool = fourByThree }
        if pool.isEmpty { pool = eightBit }

        func photoArea(_ format: AVCaptureDevice.Format) -> Int {
            format.supportedMaxPhotoDimensions.map { Int($0.width) * Int($0.height) }.max() ?? 0
        }
        func videoArea(_ format: AVCaptureDevice.Format) -> Int {
            let d = dimensions(of: format)
            return Int(d.width) * Int(d.height)
        }

        return pool.max { a, b in
            let pa = photoArea(a)
            let pb = photoArea(b)
            if pa != pb { return pa < pb }
            let va = videoArea(a)
            let vb = videoArea(b)
            if va != vb { return va < vb }
            let fa = pixelFormat(of: a) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            let fb = pixelFormat(of: b) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            if fa != fb { return !fa && fb }
            return maxFrameRate(of: a) < maxFrameRate(of: b)
        }
    }

    /// The photo size used for Sensor RAW frames: about 12 MP when the sensor offers a choice,
    /// so every frame is a binned full-sensor readout that the phone can deliver quickly.
    static func sensorRAWDimensions(for format: AVCaptureDevice.Format, limit: CMVideoDimensions) -> CMVideoDimensions {
        let allowed = format.supportedMaxPhotoDimensions
            .filter { $0.width <= limit.width && $0.height <= limit.height }
            .sorted { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
        if let twelve = allowed.first(where: { $0.width >= 3800 }) {
            return twelve
        }
        return allowed.last ?? dimensions(of: format)
    }

    // MARK: Colour plan (native engine)

    /// Works out how to deliver `encoding` given the colour spaces the camera offers.
    static func sourcePlan(for encoding: ColorEncoding, available: Set<AVCaptureColorSpace>) -> SourcePlan? {
        let displaySpace: AVCaptureColorSpace = available.contains(.sRGB) ? .sRGB : (available.first ?? .sRGB)

        func derived(from source: ColorEncoding, space: AVCaptureColorSpace,
                     authenticity: LogAuthenticity) -> SourcePlan? {
            guard let curve = encoding.transfer.logCurve else { return nil }
            let transcode = LogTranscode(decode: SourceDecode(for: source),
                                         matrix: ColorPipeline.gamutMatrix(from: source, to: encoding),
                                         curve: curve)
            return SourcePlan(colorSpace: space, source: source, transcode: transcode, authenticity: authenticity)
        }

        /// Log estimated from a display-referred camera signal. Clearly labelled as such.
        func synthetic() -> SourcePlan? {
            if available.contains(.HLG_BT2020) {
                return derived(from: .hlg2020, space: .HLG_BT2020, authenticity: .synthetic)
            }
            return derived(from: .rec709, space: displaySpace, authenticity: .synthetic)
        }

        switch encoding {
        case .rec709:
            return SourcePlan(colorSpace: displaySpace, source: .rec709, transcode: nil, authenticity: .native)
        case .hlg2020:
            guard available.contains(.HLG_BT2020) else { return nil }
            return SourcePlan(colorSpace: .HLG_BT2020, source: .hlg2020, transcode: nil, authenticity: .native)
        case .appleLog:
            if available.contains(.appleLog) {
                return SourcePlan(colorSpace: .appleLog, source: .appleLog, transcode: nil, authenticity: .native)
            }
            return synthetic()
        case .appleLog2:
            if available.contains(.appleLog2) {
                return SourcePlan(colorSpace: .appleLog2, source: .appleLog2, transcode: nil, authenticity: .native)
            }
            if available.contains(.appleLog) {
                return derived(from: .appleLog, space: .appleLog, authenticity: .transcoded)
            }
            return synthetic()
        default:
            if available.contains(.appleLog2) {
                return derived(from: .appleLog2, space: .appleLog2, authenticity: .transcoded)
            }
            if available.contains(.appleLog) {
                return derived(from: .appleLog, space: .appleLog, authenticity: .transcoded)
            }
            return synthetic()
        }
    }

    /// Every encoding the native engine can deliver with the given colour spaces.
    static func encodingOptions(available: Set<AVCaptureColorSpace>) -> [EncodingOption] {
        ColorEncoding.allCases.compactMap { encoding in
            guard let plan = sourcePlan(for: encoding, available: available) else { return nil }
            return EncodingOption(encoding: encoding, authenticity: plan.authenticity)
        }
    }

    // MARK: Limits

    static func limits(for device: AVCaptureDevice, mode: CaptureMode, frameRate: Double) -> DeviceLimits {
        let format = device.activeFormat
        var limits = DeviceLimits()
        limits.minISO = format.minISO
        limits.maxISO = format.maxISO
        limits.minShutter = max(format.minExposureDuration.seconds, 1.0 / 100_000.0)
        var longest = format.maxExposureDuration.seconds
        if mode == .video, frameRate > 0 {
            // In video the exposure can't outlast the frame.
            longest = min(longest, 1.0 / frameRate)
        }
        limits.maxShutter = max(longest, limits.minShutter)
        limits.minZoom = device.minAvailableVideoZoomFactor
        limits.maxZoom = max(limits.minZoom, min(device.maxAvailableVideoZoomFactor, format.videoMaxZoomFactor, 15))
        limits.minBias = device.minExposureTargetBias
        limits.maxBias = device.maxExposureTargetBias
        limits.supportsManualExposure = device.isExposureModeSupported(.custom)
        limits.supportsManualFocus = device.isLockingFocusWithCustomLensPositionSupported
        limits.supportsManualWhiteBalance = device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        limits.supportsTapToFocus = device.isFocusPointOfInterestSupported
        limits.supportsTapToExpose = device.isExposurePointOfInterestSupported
        limits.hasTorch = device.hasTorch
        limits.aperture = device.lensAperture
        return limits
    }
}
