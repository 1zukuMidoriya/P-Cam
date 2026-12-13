import Foundation
import AVFoundation
import CoreMedia
import CoreGraphics
import ImageIO

/// What the photo pipeline can do with the current camera and format.
struct PhotoCapabilities: Equatable {
    /// Always contains `.off`; `.bayer` and `.proRAW` when the camera offers them.
    var rawModes: [PhotoRAWMode]
    /// `.none` plus every processed format that can be produced.
    var processedFormats: [PhotoProcessedFormat]
    /// The active format's photo sizes, smallest first.
    var maxDimensionOptions: [CMVideoDimensions]
    var supportsJPEGXLCompressedRAW: Bool
    var supportsFlash: Bool

    static func == (a: PhotoCapabilities, b: PhotoCapabilities) -> Bool {
        a.rawModes == b.rawModes
            && a.processedFormats == b.processedFormats
            && a.supportsJPEGXLCompressedRAW == b.supportsJPEGXLCompressedRAW
            && a.supportsFlash == b.supportsFlash
            && a.maxDimensionOptions.count == b.maxDimensionOptions.count
            && zip(a.maxDimensionOptions, b.maxDimensionOptions).allSatisfy { $0.width == $1.width && $0.height == $1.height }
    }
}

struct PhotoCaptureResult {
    var thumbnail: CGImage?
    var fileCount: Int
    /// For example "RAW + HEIF 10-bit".
    var summary: String
}

/// Takes still photos: decides what to capture for a request, develops and encodes the result and saves it.
final class PhotoCaptureController {
    let photoOutput: AVCapturePhotoOutput

    private let mediaStore: MediaStore
    private let developer = PhotoDeveloper.shared
    private let processingQueue = DispatchQueue(label: "app.argent.photo.processing", qos: .userInitiated)
    private let lock = NSLock()
    /// Delegates of captures in flight, keyed by `AVCapturePhotoSettings.uniqueID`.
    private var inFlight: [Int64: CaptureDelegate] = [:]

    init(photoOutput: AVCapturePhotoOutput, mediaStore: MediaStore = .shared) {
        self.photoOutput = photoOutput
        self.mediaStore = mediaStore
    }

    // MARK: Configuration

    /// Call on the session queue after the output is in the session and whenever the device or active
    /// format changes (the caller wraps it in beginConfiguration/commitConfiguration).
    func configureOutput(for device: AVCaptureDevice, wantsProRAW: Bool) {
        if let largest = device.activeFormat.supportedMaxPhotoDimensions.max(by: { area($0) < area($1) }) {
            let current = photoOutput.maxPhotoDimensions
            if current.width != largest.width || current.height != largest.height {
                photoOutput.maxPhotoDimensions = largest
            }
        }
        if photoOutput.maxPhotoQualityPrioritization != .quality {
            photoOutput.maxPhotoQualityPrioritization = .quality
        }
        let enableProRAW = wantsProRAW && photoOutput.isAppleProRAWSupported
        if photoOutput.isAppleProRAWEnabled != enableProRAW {
            photoOutput.isAppleProRAWEnabled = enableProRAW
        }
        // Responsive capture depends on zero shutter lag, so that one goes first.
        if photoOutput.isZeroShutterLagSupported && !photoOutput.isZeroShutterLagEnabled {
            photoOutput.isZeroShutterLagEnabled = true
        }
        if photoOutput.isResponsiveCaptureSupported && !photoOutput.isResponsiveCaptureEnabled {
            photoOutput.isResponsiveCaptureEnabled = true
        }
    }

    /// Capabilities of the current configuration (call on the session queue after `configureOutput`).
    func capabilities(for device: AVCaptureDevice) -> PhotoCapabilities {
        let rawFormats = photoOutput.availableRawPhotoPixelFormatTypes

        var rawModes: [PhotoRAWMode] = [.off]
        if rawFormats.contains(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }) {
            rawModes.append(.bayer)
        }
        if photoOutput.isAppleProRAWSupported {
            rawModes.append(.proRAW)
        }

        // Every processed format is written by the app itself, so they do not depend on the camera.
        var processed: [PhotoProcessedFormat] = [.none, .heif, .jpeg]
        if ImageEncoder.canEncodeJPEGXL { processed.append(.jpegXL) }
        processed.append(.tiff)

        var sizes: [CMVideoDimensions] = []
        for size in device.activeFormat.supportedMaxPhotoDimensions.sorted(by: { area($0) < area($1) }) {
            if !sizes.contains(where: { $0.width == size.width && $0.height == size.height }) {
                sizes.append(size)
            }
        }

        let jpegXLRAW = photoOutput.availableRawPhotoFileTypes.contains(.dng)
            && photoOutput.availableRawPhotoCodecTypes.contains(.JPEGXL)
            && rawFormats.contains(where: {
                photoOutput.supportedRawPhotoCodecTypes(forRawPhotoPixelFormatType: $0, fileType: .dng).contains(.JPEGXL)
            })

        let flash = device.hasFlash && photoOutput.supportedFlashModes.contains(.on)

        return PhotoCapabilities(rawModes: rawModes,
                                 processedFormats: processed,
                                 maxDimensionOptions: sizes,
                                 supportsJPEGXLCompressedRAW: jpegXLRAW,
                                 supportsFlash: flash)
    }

    // MARK: Capture

    /// Takes a photo. Call on the session queue. `completion` is called on the main queue once all
    /// files are saved.
    func capture(_ request: PhotoRequest, completion: @escaping (Result<PhotoCaptureResult, Error>) -> Void) {
        func fail(_ title: String, _ message: String) {
            DispatchQueue.main.async { completion(.failure(CaptureError(title, message))) }
        }

        guard request.raw != .off || request.processed != .none else {
            fail("Nothing to capture", "Choose a RAW mode or an image format first.")
            return
        }
        guard let connection = photoOutput.connection(with: .video), connection.isEnabled, connection.isActive else {
            fail("Camera not ready", "The camera is not ready to take photos yet.")
            return
        }
        let device = sourceDevice(of: connection)
        if let device, device.activeColorSpace == .appleLog || device.activeColorSpace == .appleLog2 {
            // The system refuses photo capture while the camera delivers Apple Log.
            fail("Photos unavailable in Apple Log", "Switch the camera out of Apple Log to take photos.")
            return
        }

        // What the camera offers right now.
        let rawFormats = photoOutput.availableRawPhotoPixelFormatTypes
        let bayerFormat = rawFormats.first(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) })
        let proRAWFormat = photoOutput.isAppleProRAWEnabled
            ? rawFormats.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) })
            : nil
        // Bayer RAW is only allowed at a zoom factor of exactly 1.0; anything else raises an exception.
        let zoomed = (device?.videoZoomFactor ?? 1) != 1
        let usableBayerFormat = zoomed ? nil : bayerFormat

        // RAW file.
        var rawFormat: OSType?
        var rawIsProRAW = false
        var savesRAW = false
        switch request.raw {
        case .off:
            break
        case .bayer:
            if let format = usableBayerFormat {
                rawFormat = format
            } else if let format = proRAWFormat, bayerFormat == nil {
                rawFormat = format
                rawIsProRAW = true
            }
        case .proRAW:
            if let format = proRAWFormat {
                rawFormat = format
                rawIsProRAW = true
            } else if let format = usableBayerFormat {
                rawFormat = format
            }
        }
        if request.raw != .off {
            if rawFormat != nil {
                savesRAW = true
            } else if request.raw == .bayer && bayerFormat != nil && zoomed {
                fail("RAW needs 1× zoom", "Sensor RAW cannot be captured while zoomed in. Set the lens back to its native zoom and try again.")
                return
            } else if request.processed == .none {
                fail("RAW unavailable", "This camera cannot capture RAW in its current mode.")
                return
            }
        }

        // Photo size: one of the format's sizes, never above what the output was prepared for.
        let limit = photoOutput.maxPhotoDimensions
        let sizes = (device?.activeFormat.supportedMaxPhotoDimensions ?? [])
            .filter { $0.width <= limit.width && $0.height <= limit.height }
        var photoSize: CMVideoDimensions?
        if request.maxDimensions.width <= 0 || request.maxDimensions.height <= 0 {
            photoSize = sizes.max(by: { area($0) < area($1) })
        } else if let exact = sizes.first(where: { $0.width == request.maxDimensions.width && $0.height == request.maxDimensions.height }) {
            photoSize = exact
        } else {
            photoSize = sizes.filter { area($0) <= area(request.maxDimensions) }.max(by: { area($0) < area($1) })
                ?? sizes.min(by: { area($0) < area($1) })
        }
        let nativeSize = photoSize ?? limit
        let nativeIsFourByThree = nativeSize.height > 0
            && abs(Double(nativeSize.width) / Double(nativeSize.height) - 4.0 / 3.0) < 0.01

        // Processed file.
        let codecs = photoOutput.availablePhotoCodecTypes
        let hasHEVC = codecs.contains(.hevc)
        let hasJPEG = codecs.contains(.jpeg)
        var mode = ProcessedMode.none
        var processedCodec: AVVideoCodecType?
        var naturalUnavailable = false
        if request.processed != .none {
            let depth = ImageEncoder.effectiveBitDepth(request.bitDepth, for: request.processed)
            let untouched = request.processing == .apple && request.look == .none
                && request.aspect == .r4x3 && nativeIsFourByThree
            // Apple's own files carry 8 bits; anything deeper has to be developed from RAW data.
            let directHEIF = request.processed == .heif && hasHEVC && depth <= 8
            let directJPEG = request.processed == .jpeg && hasJPEG
            if untouched && (directHEIF || directJPEG) {
                mode = .direct
                processedCodec = directHEIF ? .hevc : .jpeg
            } else if request.processing == .natural {
                if rawFormat != nil {
                    mode = .developRAW
                } else if let format = usableBayerFormat {
                    // A RAW exposure only as the source of the developed image; the DNG is not kept.
                    rawFormat = format
                    mode = .developRAW
                } else if hasHEVC || hasJPEG {
                    // No sensor RAW right now (zoomed in, or this camera has none): Apple's image is the source.
                    mode = .developProcessed
                    processedCodec = hasHEVC ? .hevc : .jpeg
                    naturalUnavailable = true
                } else {
                    fail("Camera not ready", "The camera offers no image format right now.")
                    return
                }
            } else if rawFormat != nil && rawIsProRAW {
                // ProRAW already is Apple's processing, with more than 8 bits.
                mode = .developRAW
            } else if rawFormat == nil, depth > 8, let format = proRAWFormat {
                // ProRAW only as the high-bit-depth source of the developed image; the DNG is not kept.
                rawFormat = format
                rawIsProRAW = true
                mode = .developRAW
            } else if hasHEVC || hasJPEG {
                // Apple's processed image (alongside the sensor RAW, when one is being saved).
                mode = .developProcessed
                processedCodec = hasHEVC ? .hevc : .jpeg
            } else if rawFormat != nil {
                mode = .developRAW
            } else {
                fail("Camera not ready", "The camera offers no image format right now.")
                return
            }
        }

        // Settings.
        var processedFormat: [String: Any]?
        if let codec = processedCodec {
            // HEVC at exactly 1.0 switches to lossless coding, so the ceiling stays just below it.
            // An image that is only the source for developing is captured at that ceiling.
            let ceiling = codec == .hevc ? 0.98 : 1.0
            let quality = mode == .direct ? min(max(request.quality, 0.1), ceiling) : ceiling
            processedFormat = [
                AVVideoCodecKey: codec,
                AVVideoCompressionPropertiesKey: [AVVideoQualityKey: quality]
            ]
        }

        let settings: AVCapturePhotoSettings
        var rawIsJPEGXL = false
        if let rawFormat {
            let dng: AVFileType? = photoOutput.availableRawPhotoFileTypes.contains(.dng)
                && photoOutput.supportedRawPhotoPixelFormatTypes(for: .dng).contains(rawFormat) ? .dng : nil
            settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat,
                                              rawFileType: dng,
                                              processedFormat: processedFormat,
                                              processedFileType: nil)
            if savesRAW {
                if request.prefersJPEGXLCompressedRAW, dng != nil,
                   photoOutput.availableRawPhotoCodecTypes.contains(.JPEGXL),
                   photoOutput.supportedRawPhotoCodecTypes(forRawPhotoPixelFormatType: rawFormat, fileType: .dng).contains(.JPEGXL) {
                    // Quality 1.0 = lossless JPEG XL inside the DNG.
                    settings.rawFileFormat = [AVVideoCodecKey: AVVideoCodecType.JPEGXL, AVVideoQualityKey: 1.0]
                    rawIsJPEGXL = true
                }
                if let thumbnailCodec = settings.availableRawEmbeddedThumbnailPhotoCodecTypes.first {
                    settings.rawEmbeddedThumbnailPhotoFormat = [
                        AVVideoCodecKey: thumbnailCodec,
                        AVVideoWidthKey: 2048,
                        AVVideoHeightKey: 1536
                    ]
                }
            }
        } else {
            settings = AVCapturePhotoSettings(format: processedFormat)
        }

        if let photoSize {
            settings.maxPhotoDimensions = photoSize
        }
        if request.flash != .off && photoOutput.supportedFlashModes.contains(request.flash.avMode) {
            settings.flashMode = request.flash.avMode
        }

        // Bayer RAW captures must use speed prioritisation; everything else gets the best the output allows.
        let rawIsBayer = rawFormat != nil && !rawIsProRAW
        var prioritization: AVCapturePhotoOutput.QualityPrioritization = rawIsBayer ? .speed : .quality
        let highestAllowed = photoOutput.maxPhotoQualityPrioritization
        if prioritization.rawValue > highestAllowed.rawValue {
            prioritization = highestAllowed
        }
        settings.photoQualityPrioritization = prioritization

        if connection.isVideoRotationAngleSupported(request.rotationAngle) {
            connection.videoRotationAngle = request.rotationAngle
        }

        let plan = CapturePlan(request: request,
                               mode: mode,
                               savesRAW: savesRAW,
                               rawIsProRAW: rawIsProRAW,
                               rawIsJPEGXL: rawIsJPEGXL,
                               processedCodec: processedCodec,
                               naturalUnavailable: naturalUnavailable)
        let uniqueID = settings.uniqueID
        let delegate = CaptureDelegate { [weak self] captured in
            guard let self else { return }
            self.lock.withLock { _ = self.inFlight.removeValue(forKey: uniqueID) }
            self.processingQueue.async {
                self.finish(captured, plan: plan, completion: completion)
            }
        }
        lock.withLock { inFlight[uniqueID] = delegate }
        photoOutput.capturePhoto(with: settings, delegate: delegate)
    }

    // MARK: After the capture

    private enum ProcessedMode {
        /// No processed file.
        case none
        /// Apple's file, saved untouched.
        case direct
        /// Developed by the app from the RAW capture.
        case developRAW
        /// Developed by the app from Apple's processed image.
        case developProcessed
    }

    private struct CapturePlan {
        var request: PhotoRequest
        var mode: ProcessedMode
        var savesRAW: Bool
        var rawIsProRAW: Bool
        var rawIsJPEGXL: Bool
        var processedCodec: AVVideoCodecType?
        /// Natural processing was asked for but no sensor RAW could be taken, so Apple's image was used.
        var naturalUnavailable = false
    }

    /// Everything a capture delivered, copied out of the `AVCapturePhoto` objects.
    fileprivate struct CapturedData {
        var raw: Data?
        var rawMetadata: [String: Any] = [:]
        var processed: Data?
        var processedMetadata: [String: Any] = [:]
        var error: Error?
    }

    /// Runs on the processing queue: develops, encodes, saves and reports.
    private func finish(_ captured: CapturedData, plan: CapturePlan,
                        completion: @escaping (Result<PhotoCaptureResult, Error>) -> Void) {
        func report(_ result: Result<PhotoCaptureResult, Error>) {
            DispatchQueue.main.async { completion(result) }
        }
        let request = plan.request
        let reason = captured.error?.localizedDescription ?? "The camera delivered no image."

        var files: [PhotoFile] = []
        var labels: [String] = []
        var problem: CaptureError?

        if plan.savesRAW {
            if let raw = captured.raw {
                files.append(PhotoFile(data: raw, fileExtension: "dng",
                                       uniformTypeIdentifier: "com.adobe.raw-image", isRAW: true))
                let name = plan.rawIsProRAW ? "ProRAW" : "RAW"
                labels.append(plan.rawIsJPEGXL ? "\(name) JXL" : name)
            } else {
                problem = CaptureError("RAW capture failed", reason)
            }
        }

        let depth = ImageEncoder.effectiveBitDepth(request.bitDepth, for: request.processed)
        let developedLabel = depth > 8 ? "\(request.processed.label) \(depth)-bit" : request.processed.label
        switch plan.mode {
        case .none:
            break
        case .direct:
            if let data = captured.processed {
                let isHEVC = plan.processedCodec == .hevc
                files.append(PhotoFile(data: data,
                                       fileExtension: isHEVC ? "heic" : "jpg",
                                       uniformTypeIdentifier: isHEVC ? "public.heic" : "public.jpeg",
                                       isRAW: false))
                labels.append(request.processed.label)
            } else {
                problem = problem ?? CaptureError("Capture failed", reason)
            }
        case .developRAW, .developProcessed:
            let source: PhotoDeveloper.Source?
            let metadata: [String: Any]
            if plan.mode == .developRAW {
                source = captured.raw.map { PhotoDeveloper.Source.raw($0) }
                metadata = captured.rawMetadata
            } else {
                source = captured.processed.map { PhotoDeveloper.Source.processed($0) }
                metadata = captured.processedMetadata
            }
            if let source {
                do {
                    files.append(try developer.develop(source, request: request, metadata: metadata))
                    labels.append(plan.naturalUnavailable ? "\(developedLabel) (Apple processing)" : developedLabel)
                } catch let error as CaptureError {
                    problem = problem ?? error
                } catch {
                    problem = problem ?? CaptureError("Photo could not be developed", error.localizedDescription)
                }
            } else {
                problem = problem ?? CaptureError("Capture failed", reason)
            }
        }

        guard !files.isEmpty else {
            report(.failure(problem ?? CaptureError("Capture failed", reason)))
            return
        }

        let savedFiles = files
        let summary = labels.joined(separator: " + ")
        let outcome: Result<PhotoCaptureResult, Error>
        if let problem {
            // Part of the capture is still saved; say what is missing.
            outcome = .failure(CaptureError(problem.title, "\(summary) was saved, but: \(problem.message)"))
        } else {
            outcome = .success(PhotoCaptureResult(thumbnail: PhotoCaptureController.thumbnail(for: savedFiles),
                                                  fileCount: savedFiles.count,
                                                  summary: summary))
        }
        let store = mediaStore
        let destination = request.destination
        let baseName = MediaStore.makeBaseName()
        Task {
            do {
                try await store.savePhoto(savedFiles, destination: destination, baseName: baseName)
                report(outcome)
            } catch {
                report(.failure(error))
            }
        }
    }

    /// A small upright preview (at most 512 px) of the processed file, or of the RAW when there is no other.
    private static func thumbnail(for files: [PhotoFile]) -> CGImage? {
        guard let file = files.first(where: { !$0.isRAW }) ?? files.first,
              let source = CGImageSourceCreateWithData(file.data as CFData, nil) else { return nil }
        var options: [String: Any] = [
            kCGImageSourceThumbnailMaxPixelSize as String: 512,
            kCGImageSourceCreateThumbnailWithTransform as String: true,
            kCGImageSourceShouldCacheImmediately as String: true
        ]
        if file.isRAW {
            // A DNG carries an embedded preview; decoding the RAW itself is the fallback.
            options[kCGImageSourceCreateThumbnailFromImageIfAbsent as String] = true
        } else {
            options[kCGImageSourceCreateThumbnailFromImageAlways as String] = true
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: Helpers

    private func area(_ size: CMVideoDimensions) -> Int64 {
        Int64(size.width) * Int64(size.height)
    }

    private func sourceDevice(of connection: AVCaptureConnection) -> AVCaptureDevice? {
        for port in connection.inputPorts {
            if let input = port.input as? AVCaptureDeviceInput {
                return input.device
            }
        }
        return nil
    }

    // MARK: Delegate

    /// Collects the photos of one capture and hands their data over when the capture is complete.
    private final class CaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
        private let onFinish: (CapturedData) -> Void
        private let lock = NSLock()
        private var captured = CapturedData()
        private var finished = false

        init(onFinish: @escaping (CapturedData) -> Void) {
            self.onFinish = onFinish
        }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            if let error {
                lock.withLock { if captured.error == nil { captured.error = error } }
                return
            }
            // Copy the file data out now so the photo's buffers can be released.
            let data = photo.fileDataRepresentation()
            let metadata = photo.metadata
            let isRAW = photo.isRawPhoto
            lock.withLock {
                if isRAW {
                    captured.raw = data
                    captured.rawMetadata = metadata
                } else {
                    captured.processed = data
                    captured.processedMetadata = metadata
                }
            }
        }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
            let result: CapturedData? = lock.withLock {
                if finished { return nil }
                finished = true
                if let error, captured.error == nil { captured.error = error }
                return captured
            }
            if let result {
                onFinish(result)
            }
        }
    }
}
