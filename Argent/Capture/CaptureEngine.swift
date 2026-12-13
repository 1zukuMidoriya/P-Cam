import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import QuartzCore

/// Owns the capture session. Everything that touches AVFoundation capture runs on `sessionQueue`;
/// frames arrive on `videoQueue` and `audioQueue`; results go back to the main actor through `onEvent`.
final class CaptureEngine: NSObject,
                           AVCaptureVideoDataOutputSampleBufferDelegate,
                           AVCaptureAudioDataOutputSampleBufferDelegate,
                           AVCaptureSessionControlsDelegate,
                           @unchecked Sendable {
    // MARK: Types

    enum RecordRoute {
        case none
        /// Camera sample buffers go straight to the encoder.
        case passthrough
        /// Frames go through the renderer (log transcode, baked look) first.
        case rendered
        /// Bayer sample buffers go straight to the ProRes RAW encoder.
        case bayer
    }

    /// What the frame callbacks need. Copied under `routingLock` at the start of every callback.
    struct FrameRouting {
        var recorder: MovieRecorder?
        var route = RecordRoute.none
        var pool: CVPixelBufferPool?
        var audioRecorder: AudioRecorder?
        var rawStream: SensorRAWStream?
        var rawPreviewActive = false
        var usesSystemPreview = false
        var scopesEnabled = false
        var scopes = ScopeConfiguration()
    }

    struct ControlState {
        var exposureMode = ExposureMode.auto
        var shutter: Double = 1.0 / 48.0
        var iso: Float = 100
        var bias: Float = 0
        var focus = FocusSetting.auto
        var lensPosition: Float = 0.5
        var whiteBalance = WhiteBalanceSetting.auto
        var kelvin: Float = 5600
        var tint: Float = 0
        var zoom: CGFloat = 1
        var torch = false
    }

    struct ActiveRecording {
        var engine: VideoEngine
        var destination: StorageDestination
        var baseName: String
        var fileName: String
        var sequenceDirectory: URL?
        /// The movie file of the take, when it writes one.
        var clipURL: URL?
        var restoreFocusMode: AVCaptureDevice.FocusMode?
        var restoreWhiteBalanceMode: AVCaptureDevice.WhiteBalanceMode?
        var isStopping = false
    }

    private struct RenderRequest: Equatable {
        var transcode: LogTranscode?
        var signal: ColorEncoding
        var look: Look
        var bake: Bool
        var grain: Bool
    }

    // MARK: Session objects

    let session = AVCaptureSession()
    let renderer: FrameRenderer?
    let sessionQueue = DispatchQueue(label: "argent.session", qos: .userInitiated)
    let videoQueue = DispatchQueue(label: "argent.video", qos: .userInteractive)
    let audioQueue = DispatchQueue(label: "argent.audio", qos: .userInitiated)
    private let lutQueue = DispatchQueue(label: "argent.lut", qos: .userInitiated)

    let videoOutput = AVCaptureVideoDataOutput()
    let audioOutput = AVCaptureAudioDataOutput()
    let photoOutput = AVCapturePhotoOutput()
    let photoController: PhotoCaptureController
    let mediaStore = MediaStore.shared
    private(set) var rawStream: SensorRAWStream?

    /// Receives every engine event on the main actor. Set once before `start()`.
    var onEvent: (@MainActor (EngineEvent) -> Void)?

    // MARK: Session-queue state

    var devices: [AVCaptureDevice] = []
    var device: AVCaptureDevice?
    var videoInput: AVCaptureDeviceInput?
    var audioInput: AVCaptureDeviceInput?
    var outputsReady = false
    var cameraAuthorized = false
    var microphoneAuthorized = false
    var pendingConfiguration: EngineConfiguration?
    var configuration = EngineConfiguration()
    var state = EngineState()
    var sourcePlan: SourcePlan?
    var rawPixelFormat: OSType = 0
    var rawDimensions = CMVideoDimensions(width: 0, height: 0)
    var bayerVideoPixelFormat: OSType = 0
    var controls = ControlState()
    var lookSetup = LookSetup()
    var activeRecording: ActiveRecording?
    /// File or folder created for a take that has not started yet (cleaned up if the start fails).
    var startingClipURL: URL?
    /// Whether the app wants the camera running (false in the background).
    var wantsSessionRunning = true
    /// Audio captured before a Sensor RAW movie accepts sound. Touched on the audio queue only.
    var audioPreRoll: [CMSampleBuffer] = []
    var tapFocusActive = false
    private var controlsOmitZoom = false
    private var pollTimer: DispatchSourceTimer?
    private var tickCount = 0
    private var lastReadout = LiveReadout()
    private var observers: [NSObjectProtocol] = []
    private var renderGeneration = 0
    private var lastRenderRequest: RenderRequest?

    // MARK: Cross-queue state

    let routingLock = NSLock()
    var routing = FrameRouting()
    private var captureAngleValue: CGFloat = 90
    private var previewAngleValue: CGFloat = 90
    /// Written on the session queue, read on the main thread; both under `routingLock`.
    private var frontCamera = false

    // LUT cache (lutQueue only).
    private var lutCache: [String: LUT3D] = [:]
    private var lutCacheOrder: [String] = []

    // Video-queue state.
    private var lastScopeTime: CFTimeInterval = 0
    // Audio-queue state.
    private var lastLevelTime: CFTimeInterval = 0
    private var heldLevels = AudioLevels()

    // Main-thread state.
    private weak var previewLayer: CALayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservations: [NSKeyValueObservation] = []

    // MARK: Init

    override init() {
        renderer = FrameRenderer()
        photoController = PhotoCaptureController(photoOutput: photoOutput)
        super.init()
        if let renderer {
            rawStream = SensorRAWStream(photoOutput: photoOutput, renderer: renderer, captureQueue: sessionQueue)
        }
    }

    deinit {
        pollTimer?.cancel()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: Events

    func emit(_ event: EngineEvent) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.onEvent?(event)
            }
        }
    }

    // MARK: Start-up

    /// Asks for camera and microphone access, then configures and starts the session.
    func start(with configuration: EngineConfiguration) {
        Task {
            let camera = await AVCaptureDevice.requestAccess(for: .video)
            let microphone = camera ? await AVCaptureDevice.requestAccess(for: .audio) : false
            self.emit(.authorization(camera: camera, microphone: microphone))
            self.sessionQueue.async {
                self.cameraAuthorized = camera
                self.microphoneAuthorized = microphone
                guard camera else { return }
                self.installObservers()
                self.startPolling()
                let pending = self.pendingConfiguration ?? configuration
                self.pendingConfiguration = nil
                self.applyConfiguration(pending, allowFallback: true)
            }
        }
    }

    func configure(_ configuration: EngineConfiguration) {
        sessionQueue.async {
            self.applyConfiguration(configuration, allowFallback: true)
        }
    }

    /// Pauses the session when the app leaves the foreground and resumes it when it returns.
    func setSessionActive(_ active: Bool) {
        sessionQueue.async {
            self.wantsSessionRunning = active
            self.applySessionActivity(attempt: 0)
        }
    }

    private func applySessionActivity(attempt: Int) {
        guard cameraAuthorized, videoInput != nil else { return }
        if wantsSessionRunning {
            if !session.isRunning {
                session.startRunning()
            }
        } else if session.isRunning {
            if activeRecording == nil {
                session.stopRunning()
            } else if attempt < 20 {
                // A take is still being closed; the camera stops as soon as it is.
                sessionQueue.asyncAfter(deadline: .now() + 0.5) {
                    self.applySessionActivity(attempt: attempt + 1)
                }
            }
        }
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                            object: session, queue: nil) { [weak self] note in
            let raw = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
            let reason = raw.flatMap { AVCaptureSession.InterruptionReason(rawValue: $0) }
            let text = CaptureEngine.describe(reason)
            self?.emit(.interruption(active: true, reason: text))
            // No frames arrive while interrupted; close the take now rather than leave a frozen gap in it.
            self?.sessionQueue.async {
                self?.finishRecording(because: CaptureError("Recording stopped",
                                                            text ?? "The camera was interrupted."))
            }
        })
        observers.append(center.addObserver(forName: AVCaptureSession.interruptionEndedNotification,
                                            object: session, queue: nil) { [weak self] _ in
            self?.emit(.interruption(active: false, reason: nil))
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                            object: session, queue: nil) { [weak self] note in
            guard let self else { return }
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
            self.sessionQueue.async {
                // The session stopped; a take in progress gets no more frames.
                self.finishRecording(because: CaptureError("Recording stopped",
                                                           error?.localizedDescription ?? "The camera stopped."))
                if error?.code == .mediaServicesWereReset, !self.session.isRunning {
                    self.session.startRunning()
                } else if let error {
                    self.emit(.notice(CaptureError("Camera error", error.localizedDescription)))
                }
            }
        })
        observers.append(center.addObserver(forName: AVCaptureDevice.subjectAreaDidChangeNotification,
                                            object: nil, queue: nil) { [weak self] _ in
            self?.sessionQueue.async {
                self?.subjectAreaChanged()
            }
        })
    }

    private static func describe(_ reason: AVCaptureSession.InterruptionReason?) -> String? {
        guard let reason else { return nil }
        switch reason {
        case .videoDeviceNotAvailableInBackground:
            return "The camera pauses while Argent is in the background."
        case .audioDeviceInUseByAnotherClient:
            return "Another app is using the microphone."
        case .videoDeviceInUseByAnotherClient:
            return "Another app is using the camera."
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            return "The camera is unavailable while several apps share the screen."
        case .videoDeviceNotAvailableDueToSystemPressure:
            return "The iPhone is too hot or too busy. The camera will return when it cools down."
        default:
            return "The camera is temporarily unavailable."
        }
    }

    // MARK: Configuration

    private func setUpOutputsIfNeeded() {
        guard !outputsReady else { return }
        outputsReady = true
        session.automaticallyConfiguresCaptureDeviceForWideColor = false

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }
        audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        if session.supportsControls {
            session.setControlsDelegate(self, queue: sessionQueue)
        }
    }

    private func updateAudio(enabled: Bool) {
        if enabled {
            if audioInput == nil, let microphone = AVCaptureDevice.default(for: .audio),
               let input = try? AVCaptureDeviceInput(device: microphone), session.canAddInput(input) {
                session.addInput(input)
                audioInput = input
            }
            if audioInput != nil, !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
                session.addOutput(audioOutput)
            }
        } else {
            if session.outputs.contains(audioOutput) {
                session.removeOutput(audioOutput)
            }
            if let input = audioInput {
                session.removeInput(input)
                audioInput = nil
            }
        }
    }

    private func updateControls(for device: AVCaptureDevice, includeZoom: Bool) {
        guard session.supportsControls else { return }
        for control in session.controls {
            session.removeControl(control)
        }
        if includeZoom {
            let zoom = AVCaptureSystemZoomSlider(device: device)
            if session.canAddControl(zoom) {
                session.addControl(zoom)
            }
        }
        let bias = AVCaptureSystemExposureBiasSlider(device: device)
        if session.canAddControl(bias) {
            session.addControl(bias)
        }
    }

    private static func nearestRate(_ wanted: Double, in rates: [Double]) -> Double? {
        if let exact = rates.first(where: { abs($0 - wanted) < 0.005 }) { return exact }
        let lower = rates.filter { $0 <= wanted }
        return lower.max() ?? rates.min()
    }

    private static let bayerVideoFormats: [OSType] = [
        kCVPixelFormatType_96VersatileBayerPacked12,
        kCVPixelFormatType_16VersatileBayer,
        kCVPixelFormatType_14Bayer_RGGB,
        kCVPixelFormatType_14Bayer_GRBG,
        kCVPixelFormatType_14Bayer_GBRG,
        kCVPixelFormatType_14Bayer_BGGR
    ]

    /// Applies a configuration: picks the camera, the sensor format, the colour space and the outputs,
    /// then publishes what is really active. Options the hardware can't honour are replaced and explained.
    func applyConfiguration(_ requested: EngineConfiguration, allowFallback: Bool, carriedNotice: String? = nil) {
        guard cameraAuthorized else {
            pendingConfiguration = requested
            return
        }
        guard activeRecording == nil else {
            // Not while recording. Report the unchanged setup so the interface doesn't wait for one forever.
            emit(.configured(state))
            return
        }
        if devices.isEmpty {
            devices = DeviceCatalog.discoverDevices()
        }
        guard let device = devices.first(where: { $0.uniqueID == requested.lensID })
                ?? DeviceCatalog.defaultDevice(in: devices) else {
            emit(.notice(CaptureError("No camera", "No usable camera was found on this device.")))
            return
        }

        var resolved = requested
        resolved.lensID = device.uniqueID
        var notice = carriedNotice
        let deviceChanged = videoInput?.device.uniqueID != device.uniqueID

        // Pass 1: inputs and the sensor format.
        session.beginConfiguration()
        setUpOutputsIfNeeded()
        if deviceChanged {
            if let old = videoInput {
                session.removeInput(old)
                videoInput = nil
            }
            if let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
                videoInput = input
            }
        }
        guard videoInput != nil else {
            session.commitConfiguration()
            emit(.notice(CaptureError("Camera unavailable", "The selected camera could not be opened.")))
            emit(.configured(state))
            return
        }
        self.device = device
        updateAudio(enabled: resolved.mode == .video && resolved.video.recordsAudio && microphoneAuthorized)

        let nativeOptions = DeviceCatalog.videoOptions(for: device)
        let photoFormat = DeviceCatalog.photoFormat(for: device)
        // ProRes RAW is encoded from sensor modes that deliver Bayer frames; only some iPhones have them.
        let rawOptions = DeviceCatalog.rawVideoOptions(for: device)
        let hasProResRAWFamily = !rawOptions.isEmpty
        var engines: [VideoEngine] = [.native]
        if photoFormat != nil, renderer != nil { engines.append(.sensorRAW) }
        if hasProResRAWFamily { engines.append(.proResRAW) }
        if !engines.contains(resolved.video.engine) {
            resolved.video.engine = .native
        }

        var plan: SourcePlan?
        var option: VideoFormatOption?
        var availableSpaces = Set<AVCaptureColorSpace>()

        do {
            try device.lockForConfiguration()
            if resolved.mode == .photo || resolved.video.engine == .sensorRAW {
                if let photoFormat, photoFormat != device.activeFormat {
                    device.activeFormat = photoFormat
                }
                let spaces = device.activeFormat.supportedColorSpaces
                let wanted: AVCaptureColorSpace = (resolved.mode == .photo && spaces.contains(.P3_D65)) ? .P3_D65 : .sRGB
                if spaces.contains(wanted), device.activeColorSpace != wanted {
                    device.activeColorSpace = wanted
                }
                if resolved.mode == .video {
                    let rates = SensorRAWFraming.frameRates.filter { DeviceCatalog.supports(device.activeFormat, frameRate: $0) }
                    let rate = CaptureEngine.nearestRate(resolved.video.frameRate, in: rates) ?? 24
                    resolved.video.frameRate = rate
                    if DeviceCatalog.supports(device.activeFormat, frameRate: rate) {
                        let duration = FrameRates.duration(for: rate)
                        device.activeVideoMinFrameDuration = duration
                        device.activeVideoMaxFrameDuration = duration
                    }
                } else {
                    device.activeVideoMinFrameDuration = .invalid
                    device.activeVideoMaxFrameDuration = .invalid
                }
            } else if resolved.video.engine == .proResRAW {
                option = rawOptions.first { $0.id == resolved.video.formatID } ?? rawOptions.first
                if let chosen = option {
                    resolved.video.formatID = chosen.id
                    let rate = CaptureEngine.nearestRate(resolved.video.frameRate, in: chosen.frameRates) ?? 24
                    resolved.video.frameRate = rate
                    if let format = DeviceCatalog.bestRawFormat(device: device, width: chosen.width,
                                                                 height: chosen.height, frameRate: rate) {
                        if format != device.activeFormat {
                            device.activeFormat = format
                        }
                        let duration = FrameRates.duration(for: rate)
                        device.activeVideoMinFrameDuration = duration
                        device.activeVideoMaxFrameDuration = duration
                    }
                }
            } else {
                option = nativeOptions.first { $0.id == resolved.video.formatID }
                    ?? DeviceCatalog.defaultOption(in: nativeOptions)
                if let chosen = option {
                    resolved.video.formatID = chosen.id
                    let rate = CaptureEngine.nearestRate(resolved.video.frameRate, in: chosen.frameRates) ?? 30
                    resolved.video.frameRate = rate
                    availableSpaces = DeviceCatalog.colorSpaces(device: device, width: chosen.width,
                                                               height: chosen.height, frameRate: rate)
                    plan = DeviceCatalog.sourcePlan(for: resolved.video.encoding, available: availableSpaces)
                    if plan == nil {
                        notice = "\(resolved.video.encoding.displayName) isn't available in this format. Switched to Rec.709."
                        resolved.video.encoding = .rec709
                        plan = DeviceCatalog.sourcePlan(for: .rec709, available: availableSpaces)
                    }
                    if let plan, let format = DeviceCatalog.bestFormat(device: device, width: chosen.width,
                                                                       height: chosen.height, frameRate: rate,
                                                                       colorSpace: plan.colorSpace) {
                        if format != device.activeFormat {
                            device.activeFormat = format
                        }
                        if device.activeColorSpace != plan.colorSpace {
                            device.activeColorSpace = plan.colorSpace
                        }
                        let duration = FrameRates.duration(for: rate)
                        device.activeVideoMinFrameDuration = duration
                        device.activeVideoMaxFrameDuration = duration
                    }
                }
            }
            device.unlockForConfiguration()
        } catch {
            notice = "The camera could not be configured: \(error.localizedDescription)"
        }
        session.commitConfiguration()

        // Pass 2: output formats, connections and the photo output, now that the sensor format is active.
        session.beginConfiguration()
        let nativePixel = DeviceCatalog.pixelFormat(of: device.activeFormat)
        var wantedPixel = nativePixel
        bayerVideoPixelFormat = 0
        if resolved.mode == .video, resolved.video.engine == .proResRAW {
            let offered = videoOutput.availableVideoPixelFormatTypes
            if let bayer = CaptureEngine.bayerVideoFormats.first(where: { offered.contains($0) }) {
                wantedPixel = bayer
                bayerVideoPixelFormat = bayer
            }
        }
        if videoOutput.availableVideoPixelFormatTypes.contains(wantedPixel) {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: wantedPixel]
        } else {
            // An empty dictionary means the device's native format. Never keep a pixel format left over from the
            // previous configuration (e.g. 8-bit from the photo format), which would convert 10-bit log to 8-bit.
            videoOutput.videoSettings = [:]
        }
        if let connection = videoOutput.connection(with: .video) {
            // Buffers stay in the sensor's own orientation; the preview and the movie track rotate instead.
            if connection.isVideoRotationAngleSupported(0) {
                connection.videoRotationAngle = 0
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            if connection.isVideoStabilizationSupported {
                var mode = AVCaptureVideoStabilizationMode.off
                if resolved.mode == .video, resolved.video.engine == .native,
                   device.activeFormat.isVideoStabilizationModeSupported(resolved.video.stabilization.avMode) {
                    mode = resolved.video.stabilization.avMode
                } else {
                    resolved.video.stabilization = .off
                }
                connection.preferredVideoStabilizationMode = mode
            }
        }
        photoController.configureOutput(for: device, wantsProRAW: resolved.mode == .photo && resolved.wantsProRAW)
        let rawVideo = resolved.mode == .video && resolved.video.engine == .sensorRAW
        if deviceChanged || rawVideo != controlsOmitZoom {
            controlsOmitZoom = rawVideo
            updateControls(for: device, includeZoom: !rawVideo)
        }
        session.commitConfiguration()

        // Engine-specific checks that only make sense once everything is committed.
        rawPixelFormat = 0
        if resolved.mode == .video, resolved.video.engine == .sensorRAW {
            let bayer = photoOutput.availableRawPhotoPixelFormatTypes.first {
                AVCapturePhotoOutput.isBayerRAWPixelFormat($0) && BayerPattern(pixelFormat: $0) != nil
            }
            if let bayer {
                rawPixelFormat = bayer
                rawDimensions = DeviceCatalog.sensorRAWDimensions(for: device.activeFormat,
                                                                  limit: photoOutput.maxPhotoDimensions)
            } else if allowFallback {
                var fallback = resolved
                fallback.video.engine = .native
                applyConfiguration(fallback, allowFallback: false,
                                   carriedNotice: "This camera doesn't offer Bayer RAW frames, so Sensor RAW is unavailable.")
                return
            }
        }
        if resolved.mode == .video, resolved.video.engine == .proResRAW {
            let codecs = videoOutput.availableVideoCodecTypesForAssetWriter(writingTo: .mov)
            if bayerVideoPixelFormat == 0 || !codecs.contains(.proResRAW) {
                if allowFallback {
                    var fallback = resolved
                    fallback.video.engine = .native
                    applyConfiguration(fallback, allowFallback: false,
                                       carriedNotice: "ProRes RAW isn't offered in this format on this iPhone.")
                    return
                }
            }
        }

        configuration = resolved
        sourcePlan = plan
        routingLock.lock()
        frontCamera = device.position == .front
        routingLock.unlock()

        // Publish what is active.
        var next = EngineState()
        next.mode = resolved.mode
        next.lenses = DeviceCatalog.lensDescriptors(for: devices)
        next.lensID = device.uniqueID
        next.isFrontCamera = device.position == .front
        next.engines = engines
        next.notice = notice
        let stream = DeviceCatalog.dimensions(of: device.activeFormat)
        next.streamWidth = Int(stream.width)
        next.streamHeight = Int(stream.height)
        next.limits = DeviceCatalog.limits(for: device, mode: resolved.mode, frameRate: resolved.video.frameRate)
        if rawVideo {
            next.limits.minZoom = 1
            next.limits.maxZoom = 1
        }
        next.photo = photoController.capabilities(for: device)

        if resolved.mode == .video {
            switch resolved.video.engine {
            case .sensorRAW:
                let rawWidth = Int(rawDimensions.width)
                let rawHeight = Int(rawDimensions.height)
                next.formats = SensorRAWFraming.allCases.map { framing in
                    let p = framing.plan(rawWidth: rawWidth, rawHeight: rawHeight)
                    return VideoFormatOption(id: framing.rawValue,
                                             label: framing.label(rawWidth: rawWidth),
                                             width: p.width, height: p.height,
                                             isOpenGate: framing == .openGate || framing == .openGateHalf,
                                             frameRates: SensorRAWFraming.frameRates,
                                             supportsAppleLog: true, supportsAppleLog2: true,
                                             supportsHLG: false, supportsProResRAW: false)
                }
                let framing = SensorRAWFraming(rawValue: resolved.video.formatID ?? "") ?? .uhd
                resolved.video.formatID = framing.rawValue
                let p = framing.plan(rawWidth: rawWidth, rawHeight: rawHeight)
                next.recordWidth = p.width
                next.recordHeight = p.height
                next.frameRates = SensorRAWFraming.frameRates.filter {
                    DeviceCatalog.supports(device.activeFormat, frameRate: $0)
                }
                if resolved.video.encoding == .hlg2020 {
                    resolved.video.encoding = .appleLog
                }
                next.encodings = ColorEncoding.allCases.filter { $0 != .hlg2020 }.map {
                    EncodingOption(encoding: $0, authenticity: .sensorRAW)
                }
                next.codecs = CodecSupport.processedCodecs(width: p.width, height: p.height) + [.cinemaDNG]
                next.stabilizationModes = [.off]
            case .proResRAW:
                next.formats = rawOptions
                next.recordWidth = next.streamWidth
                next.recordHeight = next.streamHeight
                next.frameRates = option?.frameRates ?? []
                next.encodings = []
                next.codecs = [.proResRAW, .proResRAWHQ]
                next.stabilizationModes = [.off]
                next.usesSystemPreview = true
            case .native:
                next.formats = nativeOptions
                next.recordWidth = next.streamWidth
                next.recordHeight = next.streamHeight
                next.frameRates = option?.frameRates ?? []
                next.encodings = DeviceCatalog.encodingOptions(available: availableSpaces)
                next.codecs = CodecSupport.processedCodecs(width: next.streamWidth, height: next.streamHeight)
                next.stabilizationModes = StabilizationMode.allCases.filter {
                    $0 == .off || device.activeFormat.isVideoStabilizationModeSupported($0.avMode)
                }
            }
            if !next.codecs.contains(resolved.video.codec), let first = next.codecs.first {
                resolved.video.codec = first
            }
        } else {
            next.formats = nativeOptions
            next.recordWidth = next.streamWidth
            next.recordHeight = next.streamHeight
        }
        configuration = resolved
        next.video = resolved.video
        state = next

        routingLock.lock()
        routing.usesSystemPreview = next.usesSystemPreview
        routingLock.unlock()

        if !session.isRunning {
            session.startRunning()
        }
        applyControls()
        scheduleRenderUpdate(force: true)
        emit(.configured(next))

        let current = device
        DispatchQueue.main.async { [weak self] in
            self?.rebuildRotationCoordinator(for: current)
        }
    }

    // MARK: Rendering configuration

    func setLook(_ setup: LookSetup) {
        sessionQueue.async {
            self.lookSetup = setup
            self.scheduleRenderUpdate(force: false)
        }
    }

    func setMonitorTools(_ tools: MonitorTools) {
        renderer?.setTools(tools)
    }

    func setScopes(enabled: Bool, configuration: ScopeConfiguration) {
        routingLock.lock()
        routing.scopesEnabled = enabled
        routing.scopes = configuration
        routingLock.unlock()
    }

    /// Works out what the renderer should do with the current setup and builds the LUTs off the session queue.
    func scheduleRenderUpdate(force: Bool) {
        guard let renderer else { return }
        let video = configuration.video
        // A take that is stopping has already handed the monitor back to Apple's Rec.709 stream.
        let recordingRAW = activeRecording.map { $0.engine == .sensorRAW && !$0.isStopping } ?? false

        var request = RenderRequest(transcode: nil, signal: .rec709, look: lookSetup.look, bake: false, grain: true)
        if configuration.mode == .video {
            switch video.engine {
            case .native:
                request.transcode = sourcePlan?.transcode
                request.signal = video.encoding
                request.bake = lookSetup.bakeIntoVideo && lookSetup.look != .none
            case .sensorRAW:
                // Idle: the monitor shows Apple's Rec.709 stream. Recording: it shows the developed signal.
                request.signal = recordingRAW ? video.encoding : .rec709
                request.bake = recordingRAW && lookSetup.bakeIntoVideo && lookSetup.look != .none
            case .proResRAW:
                request.look = .none
            }
            request.grain = request.bake
        }
        if !force, request == lastRenderRequest { return }
        lastRenderRequest = request
        renderGeneration += 1
        let generation = renderGeneration

        lutQueue.async { [weak self] in
            guard let self else { return }
            var stale = false
            self.sessionQueue.sync { stale = generation != self.renderGeneration }
            if stale { return }

            var config = RenderConfiguration()
            config.transcode = request.transcode
            config.outputMatrix = .rec709
            let lut = self.cachedLUT(signal: request.signal, look: request.look)
            if request.bake {
                config.bakeLUT = lut
            } else {
                config.monitorLUT = lut
            }
            if request.grain, case .recipe(let recipe) = request.look {
                config.grainAmount = Float(recipe.grainAmount)
                config.grainScale = Float(recipe.grainScale)
                config.bakeGrain = request.bake
            }
            renderer.setConfiguration(config)
        }
    }

    /// lutQueue only.
    private func cachedLUT(signal: ColorEncoding, look: Look) -> LUT3D? {
        let key = signal.rawValue + "|" + look.lutSignature
        if let hit = lutCache[key] { return hit }
        guard let lut = ColorPipeline.displayLUT(signal: signal, look: look, gamma: .srgb, size: 33) else {
            return nil
        }
        lutCache[key] = lut
        lutCacheOrder.append(key)
        if lutCacheOrder.count > 8 {
            let evicted = lutCacheOrder.removeFirst()
            lutCache[evicted] = nil
        }
        return lut
    }

    // MARK: Rotation (main thread)

    /// Gives the engine the layer the preview is drawn in, so the system can report how to keep it upright.
    func attachPreviewLayer(_ layer: CALayer) {
        previewLayer = layer
        sessionQueue.async {
            let current = self.device
            DispatchQueue.main.async {
                if let current {
                    self.rebuildRotationCoordinator(for: current)
                }
            }
        }
    }

    private func rebuildRotationCoordinator(for device: AVCaptureDevice) {
        rotationObservations.removeAll()
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator
        let hasLayer = previewLayer != nil
        rotationObservations.append(coordinator.observe(\.videoRotationAngleForHorizonLevelCapture,
                                                        options: [.initial, .new]) { [weak self] object, _ in
            self?.setAngles(capture: object.videoRotationAngleForHorizonLevelCapture, preview: nil)
        })
        rotationObservations.append(coordinator.observe(\.videoRotationAngleForHorizonLevelPreview,
                                                        options: [.initial, .new]) { [weak self] object, _ in
            // Without a layer the coordinator has nothing to measure against; keep the portrait default.
            guard hasLayer else { return }
            self?.setAngles(capture: nil, preview: object.videoRotationAngleForHorizonLevelPreview)
        })
        applyPreviewOrientation()
    }

    private func setAngles(capture: CGFloat?, preview: CGFloat?) {
        routingLock.lock()
        if let capture { captureAngleValue = capture }
        if let preview { previewAngleValue = preview }
        routingLock.unlock()
        if preview != nil {
            applyPreviewOrientation()
        }
    }

    private func applyPreviewOrientation() {
        routingLock.lock()
        let angle = previewAngleValue
        let front = frontCamera
        routingLock.unlock()
        // The video connection is pinned to 0°, so the coordinator's angle is the whole rotation.
        let degrees = (Int(angle.rounded()) % 360 + 360) % 360
        renderer?.setPreviewOrientation(rotationDegrees: degrees, mirrored: front)
    }

    /// Clockwise rotation that makes captured media level with the horizon.
    var captureAngle: CGFloat {
        routingLock.lock()
        defer { routingLock.unlock() }
        return captureAngleValue
    }

    /// The camera currently in use (for the system preview layer in ProRes RAW mode).
    func currentDevice(_ completion: @escaping (AVCaptureDevice?) -> Void) {
        sessionQueue.async {
            let current = self.device
            DispatchQueue.main.async {
                completion(current)
            }
        }
    }

    // MARK: Polling

    private func startPolling() {
        guard pollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: sessionQueue)
        timer.schedule(deadline: .now() + 0.2, repeating: 0.125, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        pollTimer = timer
        timer.resume()
    }

    private func tick() {
        guard let device, session.isRunning else { return }
        tickCount += 1

        var readout = LiveReadout()
        readout.iso = device.iso
        readout.shutter = device.exposureDuration.seconds
        readout.lensPosition = device.lensPosition
        let values = device.temperatureAndTintValues(for: clampedGains(device.deviceWhiteBalanceGains, device: device))
        readout.kelvin = values.temperature
        readout.tint = values.tint
        readout.exposureOffset = device.exposureTargetOffset
        readout.bias = device.exposureTargetBias
        readout.zoom = device.videoZoomFactor
        readout.isAdjustingFocus = device.isAdjustingFocus
        if readout != lastReadout {
            lastReadout = readout
            emit(.readout(readout))
        }

        // Shutter priority: the shutter stays put and ISO follows the meter.
        if controls.exposureMode == .shutterPriority, device.exposureMode == .custom, !device.isAdjustingExposure {
            let offset = device.exposureTargetOffset
            if abs(offset) > 0.1 {
                let format = device.activeFormat
                let target = min(max(device.iso * powf(2, -offset * 0.6), format.minISO), format.maxISO)
                if abs(target - device.iso) > device.iso * 0.01, (try? device.lockForConfiguration()) != nil {
                    device.setExposureModeCustom(duration: AVCaptureDevice.currentExposureDuration, iso: target)
                    device.unlockForConfiguration()
                }
            }
        }

        if let recording = activeRecording, !recording.isStopping, tickCount % 2 == 0 {
            emit(.recordingProgress(currentProgress()))
        }
    }

    func currentProgress() -> RecordingProgress {
        routingLock.lock()
        let recorder = routing.recorder
        let stream = routing.rawStream
        routingLock.unlock()
        var progress = RecordingProgress()
        if let stream, activeRecording?.engine == .sensorRAW {
            let stats = stream.stats
            progress.duration = stats.duration
            progress.frames = stats.frames
            progress.droppedFrames = stats.dropped
            progress.measuredFrameRate = stats.measuredFrameRate
        } else if let recorder {
            let p = recorder.progress
            progress.duration = p.duration
            progress.frames = p.frames
            progress.droppedFrames = p.dropped
        }
        return progress
    }

    func clampedGains(_ gains: AVCaptureDevice.WhiteBalanceGains, device: AVCaptureDevice) -> AVCaptureDevice.WhiteBalanceGains {
        let limit = max(device.maxWhiteBalanceGain, 1)
        var result = gains
        result.redGain = min(max(gains.redGain, 1), limit)
        result.greenGain = min(max(gains.greenGain, 1), limit)
        result.blueGain = min(max(gains.blueGain, 1), limit)
        return result
    }

    // MARK: Frame callbacks

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOutput {
            handleAudio(sampleBuffer)
        } else if output === videoOutput {
            handleVideo(sampleBuffer)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output === videoOutput else { return }
        routingLock.lock()
        let recorder = routing.route == .none ? nil : routing.recorder
        routingLock.unlock()
        recorder?.noteDroppedFrame()
    }

    private func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        routingLock.lock()
        let route = routing
        routingLock.unlock()

        if route.route == .bayer {
            route.recorder?.appendVideo(sampleBuffer)
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard !route.usesSystemPreview else { return }

        if !route.rawPreviewActive {
            renderer?.displayCameraFrame(pixelBuffer)
        }

        switch route.route {
        case .passthrough:
            route.recorder?.appendVideo(sampleBuffer)
        case .rendered:
            if let pool = route.pool, let rendered = renderer?.renderCameraFrame(pixelBuffer, into: pool) {
                PixelBufferTags.applyRec709(to: rendered)
                route.recorder?.appendVideo(pixelBuffer: rendered,
                                            time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            } else {
                route.recorder?.noteDroppedFrame()
            }
        case .none, .bayer:
            break
        }

        if route.scopesEnabled {
            let now = CACurrentMediaTime()
            if now - lastScopeTime > 0.2 {
                lastScopeTime = now
                routingLock.lock()
                let angle = previewAngleValue
                let front = frontCamera
                routingLock.unlock()
                let degrees = (Int(angle.rounded()) % 360 + 360) % 360
                if let data = ScopeAnalyzer.analyze(pixelBuffer, configuration: route.scopes,
                                                    rotation: degrees, mirrored: front) {
                    emit(.scopes(data))
                }
            }
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        routingLock.lock()
        let route = routing
        routingLock.unlock()

        if route.rawStream != nil, route.audioRecorder == nil {
            // Sensor RAW movie: the file begins at the first RAW frame's capture time, but that frame only reaches
            // the recorder once it has been developed. Sound from that gap is held and written as soon as the
            // recorder takes audio (it discards anything from before the first frame itself).
            if let recorder = route.recorder, recorder.isAcceptingAudio {
                for held in audioPreRoll {
                    recorder.appendAudio(held)
                }
                audioPreRoll.removeAll()
                recorder.appendAudio(sampleBuffer)
            } else {
                audioPreRoll.append(sampleBuffer)
                if audioPreRoll.count > 256 {
                    audioPreRoll.removeFirst(audioPreRoll.count - 256)
                }
            }
        } else {
            if !audioPreRoll.isEmpty {
                audioPreRoll.removeAll()
            }
            route.recorder?.appendAudio(sampleBuffer)
            if let audioRecorder = route.audioRecorder, let stream = route.rawStream {
                audioRecorder.append(sampleBuffer, notBefore: stream.firstFrameTime)
            }
        }

        let levels = CaptureEngine.peakLevels(of: sampleBuffer)
        heldLevels.left = max(heldLevels.left, levels.left)
        heldLevels.right = max(heldLevels.right, levels.right)
        let now = CACurrentMediaTime()
        if now - lastLevelTime > 0.07 {
            lastLevelTime = now
            emit(.audioLevels(heldLevels))
            heldLevels = AudioLevels()
        }
    }

    /// Peak level per channel in dBFS for interleaved 16-bit, 32-bit integer or 32-bit float PCM.
    private static func peakLevels(of sampleBuffer: CMSampleBuffer) -> AudioLevels {
        var levels = AudioLevels()
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return levels }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &length,
                                          totalLengthOut: nil, dataPointerOut: &pointer) == kCMBlockBufferNoErr,
              let pointer, length > 0 else { return levels }

        let isFloat = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let interleaved = description.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let channels = interleaved ? max(Int(description.mChannelsPerFrame), 1) : 1
        let bits = Int(description.mBitsPerChannel)
        let raw = UnsafeRawPointer(pointer)
        var peaks: [Float] = [0, 0]

        if isFloat, bits == 32 {
            let count = length / MemoryLayout<Float>.size
            let samples = raw.assumingMemoryBound(to: Float.self)
            var i = 0
            while i < count {
                let channel = min(i % channels, 1)
                peaks[channel] = max(peaks[channel], abs(samples[i]))
                i += 1
            }
        } else if !isFloat, bits == 16 {
            let count = length / MemoryLayout<Int16>.size
            let samples = raw.assumingMemoryBound(to: Int16.self)
            var i = 0
            while i < count {
                let channel = min(i % channels, 1)
                peaks[channel] = max(peaks[channel], abs(Float(samples[i])) / 32768.0)
                i += 1
            }
        } else if !isFloat, bits == 32 {
            let count = length / MemoryLayout<Int32>.size
            let samples = raw.assumingMemoryBound(to: Int32.self)
            var i = 0
            while i < count {
                let channel = min(i % channels, 1)
                peaks[channel] = max(peaks[channel], abs(Float(samples[i])) / 2_147_483_648.0)
                i += 1
            }
        } else {
            return levels
        }

        if channels == 1 { peaks[1] = peaks[0] }
        levels.left = 20 * log10f(max(peaks[0], 1e-8))
        levels.right = 20 * log10f(max(peaks[1], 1e-8))
        return levels
    }

    // MARK: AVCaptureSessionControlsDelegate

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}
