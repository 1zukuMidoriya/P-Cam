import Foundation
import SwiftUI
import Observation
import AVFoundation
import UIKit

/// The camera's state as the interface sees it. Views read properties and call the `select…` / `set…` methods;
/// the capture engine reports back what the hardware actually accepted.
@MainActor
@Observable
final class CameraModel {
    enum RecordingState: Equatable {
        case idle, starting, recording, stopping
    }

    // MARK: Engine

    @ObservationIgnored let engine = CaptureEngine()
    /// The Metal renderer behind the preview, or nil if the GPU is unavailable.
    var renderer: FrameRenderer? { engine.renderer }
    /// The capture session (only needed for the system preview layer in ProRes RAW mode).
    var session: AVCaptureSession { engine.session }

    // MARK: Session status

    /// nil until the user has answered the camera permission prompt.
    private(set) var cameraAuthorized: Bool?
    private(set) var microphoneAuthorized = true
    private(set) var isInterrupted = false
    private(set) var interruptionReason: String?
    private(set) var isReconfiguring = false
    /// A problem the user must see. Set to nil to dismiss.
    var alert: CaptureError?
    /// A short, self-dismissing status line.
    private(set) var toast: String?

    // MARK: Mode and lens

    private(set) var mode = CaptureMode.photo
    private(set) var lenses: [LensDescriptor] = []
    private(set) var lensID: String?
    private(set) var isFrontCamera = false

    // MARK: Video setup (resolved by the engine)

    private(set) var video = VideoSetup()
    private(set) var engines: [VideoEngine] = [.native]
    private(set) var formats: [VideoFormatOption] = []
    private(set) var frameRates: [Double] = []
    private(set) var encodings: [EncodingOption] = []
    private(set) var codecs: [VideoCodec] = []
    private(set) var stabilizationModes: [StabilizationMode] = [.off]
    private(set) var recordWidth = 0
    private(set) var recordHeight = 0
    private(set) var streamWidth = 0
    private(set) var streamHeight = 0
    /// True in ProRes RAW mode, where the system preview layer replaces the Metal preview.
    private(set) var usesSystemPreview = false

    // MARK: Photo setup

    private(set) var photoCapabilities = PhotoCapabilities(rawModes: [.off], processedFormats: [.none, .heif, .jpeg],
                                                           maxDimensionOptions: [], supportsJPEGXLCompressedRAW: false,
                                                           supportsFlash: false)
    private(set) var photoRAW = PhotoRAWMode.off
    private(set) var photoFormat = PhotoProcessedFormat.heif
    private(set) var photoBitDepth = 10
    private(set) var photoProcessing = PhotoProcessing.apple
    var photoAspect = PhotoAspect.r4x3
    /// Index into `photoCapabilities.maxDimensionOptions`; nil = the largest.
    var photoResolutionIndex: Int?
    var flash = FlashSetting.off
    /// Lossy quality for JPEG / HEIF / JPEG XL, 0.5…1.
    var photoQuality = 0.92
    /// Store RAW files with JPEG XL compression when the iPhone supports it.
    var compressRAWWithJPEGXL = false
    private(set) var photosInFlight = 0
    private(set) var lastThumbnail: CGImage?
    /// Increments on every finished photo (drives the shutter animation and haptics).
    private(set) var photoCount = 0

    // MARK: Look

    private(set) var look = Look.none
    private(set) var bakeLook = false
    private(set) var recipes: [FilmRecipe] = RecipeLibrary.builtIn
    private(set) var userLUTs: [UserLUT] = []

    // MARK: Exposure, focus, white balance, zoom

    private(set) var exposureMode = ExposureMode.auto
    private(set) var shutter: Double = 1.0 / 48.0
    private(set) var iso: Float = 100
    private(set) var bias: Float = 0
    private(set) var focusSetting = FocusSetting.auto
    private(set) var lensPosition: Float = 0.5
    private(set) var whiteBalance = WhiteBalanceSetting.auto
    private(set) var kelvin: Float = 5600
    private(set) var tint: Float = 0
    private(set) var zoom: CGFloat = 1
    private(set) var torch = false
    private(set) var limits = DeviceLimits()
    /// Live values from the camera (what auto modes are currently doing).
    private(set) var readout = LiveReadout()
    /// Where the last tap-to-focus landed, in preview view coordinates. nil when no reticle should show.
    private(set) var focusPoint: CGPoint?

    // MARK: Monitoring

    private var toolsStorage = MonitorTools()
    private var showHistogramStorage = true
    private var showWaveformStorage = false
    var frameGuide = FrameGuide.none
    var showGrid = false
    var showAudioMeters = true
    private(set) var scopes = ScopeData()
    private(set) var audioLevels = AudioLevels()

    // MARK: Recording

    private(set) var recordingState = RecordingState.idle
    private(set) var recordingDuration: Double = 0
    private(set) var recordedFrames = 0
    private(set) var droppedFrames = 0
    /// Frame rate the Sensor RAW engine is really delivering.
    private(set) var measuredFrameRate: Double?
    private(set) var lastClip: ClipSummary?
    private var startTimecodeFrame = 0
    private var timecodeQuanta = 24

    // MARK: Storage and system

    private(set) var destination = StorageDestination.photoLibrary
    private(set) var externalDrives: [ExternalDrive] = []
    private(set) var freeBytes: Int64?
    private(set) var thermalState = ProcessInfo.ThermalState.nominal
    private(set) var batteryLevel: Float = 1

    // MARK: Private

    @ObservationIgnored private var requestedVideo = VideoSetup()
    @ObservationIgnored private var requestedLensID: String?
    @ObservationIgnored private var userChoseNativeEngine = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var statusTimer: Timer?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var toastQueue: [String] = []
    @ObservationIgnored private var focusTask: Task<Void, Never>?
    @ObservationIgnored private var thermalObserver: NSObjectProtocol?
    @ObservationIgnored private var whiteBalanceFromRecipe = false
    @ObservationIgnored private var requestedProRAW = false
    /// When the user last moved zoom / exposure compensation here, so a stale camera readout can't pull the dial back.
    @ObservationIgnored private var lastLocalZoomChange = Date.distantPast
    @ObservationIgnored private var lastLocalBiasChange = Date.distantPast

    // MARK: Init

    init() {
        recipes = RecipeLibrary.builtIn + RecipeLibrary.loadUserRecipes()
        userLUTs = LUTLibrary.load()
        restoreSettings()
        engine.onEvent = { [weak self] event in
            self?.handle(event)
        }
    }

    // MARK: Lifecycle

    /// Starts the camera. Call once when the interface appears.
    func start() {
        guard !started else { return }
        started = true
        guard engine.renderer != nil else {
            alert = CaptureError("Graphics unavailable", "Argent needs Metal to show and process the camera picture.")
            return
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        // Without this the system silences haptics (shutter, dial detents) while the microphone is in use.
        try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshSystemStatus()
            }
        }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshSystemStatus()
            }
        }
        refreshSystemStatus()
        pushMonitoring()
        pushLook()
        pushExposure()
        pushFocus()
        pushWhiteBalance()
        isReconfiguring = true
        engine.start(with: makeConfiguration())
    }

    /// Call when the app becomes active or leaves the foreground.
    func setActive(_ active: Bool) {
        guard started else { return }
        if !active {
            if recordingState == .recording {
                stopRecording()
            }
            saveSettings()
        }
        engine.setSessionActive(active)
        if active {
            refreshSystemStatus()
        }
    }

    // MARK: Engine events

    private func handle(_ event: EngineEvent) {
        switch event {
        case .authorization(let camera, let microphone):
            cameraAuthorized = camera
            microphoneAuthorized = microphone
            if !camera { isReconfiguring = false }

        case .configured(let state):
            apply(state)

        case .readout(let value):
            readout = value
            // Camera Control and pinch can both move zoom; keep the dial in step.
            let now = Date()
            if now.timeIntervalSince(lastLocalZoomChange) > 0.75, abs(value.zoom - zoom) > 0.005 {
                zoom = value.zoom
            }
            if exposureMode != .manual, now.timeIntervalSince(lastLocalBiasChange) > 0.75,
               abs(value.bias - bias) > 0.01 {
                bias = value.bias
            }

        case .scopes(let data):
            scopes = data

        case .audioLevels(let levels):
            audioLevels = levels

        case .recordingStarted(let frame, let quanta):
            startTimecodeFrame = frame
            timecodeQuanta = max(quanta, 1)
            recordingDuration = 0
            recordedFrames = 0
            droppedFrames = 0
            measuredFrameRate = nil
            recordingState = .recording

        case .recordingProgress(let progress):
            guard recordingState == .recording || recordingState == .stopping else { return }
            recordingDuration = progress.duration
            recordedFrames = progress.frames
            droppedFrames = progress.droppedFrames
            measuredFrameRate = progress.measuredFrameRate

        case .recordingFinished(let result):
            recordingState = .idle
            switch result {
            case .success(let clip):
                lastClip = clip
                recordingDuration = clip.duration
                var message = "Saved \(CameraModel.durationLabel(clip.duration)) to \(clip.destination.label)"
                if clip.droppedFrames > 0 {
                    message += " · \(clip.droppedFrames) dropped"
                }
                if let rate = clip.measuredFrameRate {
                    message += String(format: " · %.1f fps", rate)
                }
                showToast(message)
            case .failure(let error):
                alert = error
            }
            refreshSystemStatus()

        case .photoFinished(let result):
            photosInFlight = max(0, photosInFlight - 1)
            switch result {
            case .success(let photo):
                if let thumbnail = photo.thumbnail { lastThumbnail = thumbnail }
                photoCount += 1
                showToast(photo.summary)
            case .failure(let error):
                alert = error
            }

        case .interruption(let active, let reason):
            isInterrupted = active
            interruptionReason = active ? reason : nil

        case .subjectAreaChanged:
            focusPoint = nil

        case .notice(let error):
            showToast(error.message)
        }
    }

    private func apply(_ state: EngineState) {
        isReconfiguring = false
        mode = state.mode
        lenses = state.lenses
        lensID = state.lensID
        requestedLensID = state.lensID
        isFrontCamera = state.isFrontCamera
        video = state.video
        requestedVideo = state.video
        engines = state.engines
        formats = state.formats
        frameRates = state.frameRates
        encodings = state.encodings
        codecs = state.codecs
        stabilizationModes = state.stabilizationModes
        recordWidth = state.recordWidth
        recordHeight = state.recordHeight
        streamWidth = state.streamWidth
        streamHeight = state.streamHeight
        usesSystemPreview = state.usesSystemPreview
        photoCapabilities = state.photo
        limits = state.limits

        // Keep photo choices inside what this camera offers.
        if !photoCapabilities.rawModes.contains(photoRAW) {
            photoRAW = photoCapabilities.rawModes.contains(.bayer) && photoRAW == .proRAW ? .bayer : .off
        }
        if !photoCapabilities.processedFormats.contains(photoFormat) {
            photoFormat = .heif
        }
        if photoRAW == .off, photoFormat == .none {
            photoFormat = .heif
        }
        if !photoFormat.bitDepths.contains(photoBitDepth) {
            photoBitDepth = photoFormat.bitDepths.last ?? 8
        }
        if let index = photoResolutionIndex, index >= photoCapabilities.maxDimensionOptions.count {
            photoResolutionIndex = nil
        }
        if !photoCapabilities.supportsFlash { flash = .off }
        if photoProcessing == .natural, !photoCapabilities.rawModes.contains(.bayer) {
            photoProcessing = .apple
        }
        if photoProcessing == .apple, appleProcessingIsEightBit, photoBitDepth > 8 {
            photoBitDepth = 8
        }

        // Keep manual values inside the new camera's range.
        shutter = min(max(shutter, limits.minShutter), limits.maxShutter)
        iso = min(max(iso, limits.minISO), limits.maxISO)
        zoom = min(max(zoom, limits.minZoom), limits.maxZoom)
        if !limits.hasTorch { torch = false }
        focusPoint = nil

        if let notice = state.notice {
            showToast(notice)
        }
        refreshSystemStatus()
        // ProRAW has to be switched on in the camera; the answer can change once its abilities are known.
        syncProRAWNeed()
    }

    // MARK: Configuration requests

    private func makeConfiguration() -> EngineConfiguration {
        requestedProRAW = needsProRAW
        return EngineConfiguration(mode: mode, lensID: requestedLensID, video: requestedVideo,
                                   wantsProRAW: requestedProRAW)
    }

    private func reconfigure() {
        guard started, recordingState == .idle else { return }
        isReconfiguring = true
        engine.configure(makeConfiguration())
    }

    private var canChangeSetup: Bool { recordingState == .idle }

    func selectMode(_ newMode: CaptureMode) {
        guard canChangeSetup, newMode != mode else { return }
        mode = newMode
        if newMode == .photo { torch = false }
        reconfigure()
        pushExposure()
    }

    func selectLens(_ id: String) {
        guard canChangeSetup, id != lensID else { return }
        requestedLensID = id
        zoom = 1
        lastLocalZoomChange = Date()
        engine.setZoom(1)
        reconfigure()
    }

    /// Switches between the back and the front camera.
    func flipCamera() {
        guard let current = lenses.first(where: { $0.id == lensID }) else { return }
        let wantFront = !current.isFront
        let target = lenses.first { $0.isFront == wantFront && ($0.label == "1×" || $0.label == "Front") }
            ?? lenses.first { $0.isFront == wantFront }
        if let target { selectLens(target.id) }
    }

    func selectEngine(_ engine: VideoEngine) {
        guard canChangeSetup, engine != video.engine else { return }
        userChoseNativeEngine = engine == .native
        requestedVideo.engine = engine
        requestedVideo.formatID = nil
        if engine == .sensorRAW, !requestedVideo.encoding.isLog {
            requestedVideo.encoding = .appleLog
        }
        if engine == .proResRAW {
            requestedVideo.codec = .proResRAW
        } else if requestedVideo.codec.isProResRAW {
            requestedVideo.codec = .proRes422HQ
        }
        if engine == .native, requestedVideo.codec == .cinemaDNG {
            requestedVideo.codec = .proRes422HQ
        }
        reconfigure()
    }

    func selectFormat(_ id: String) {
        guard canChangeSetup, id != video.formatID else { return }
        requestedVideo.formatID = id
        reconfigure()
    }

    func selectFrameRate(_ rate: Double) {
        guard canChangeSetup, rate != video.frameRate else { return }
        // Hold the shutter angle across the change, as a cinema camera does.
        let angle = shutterAngle
        requestedVideo.frameRate = rate
        if exposureMode != .auto {
            shutter = min(max(angle / (360.0 * rate), limits.minShutter), 1.0 / rate)
            pushExposure()
        }
        reconfigure()
    }

    func selectEncoding(_ encoding: ColorEncoding) {
        guard canChangeSetup, encoding != video.encoding else { return }
        requestedVideo.encoding = encoding
        // True log on iPhones without Apple Log comes from the sensor, so go there unless the user
        // deliberately chose the native engine.
        if video.engine == .native, !userChoseNativeEngine, engines.contains(.sensorRAW),
           encodings.first(where: { $0.encoding == encoding })?.authenticity == .synthetic {
            requestedVideo.engine = .sensorRAW
            requestedVideo.formatID = nil
            if !SensorRAWFraming.frameRates.contains(requestedVideo.frameRate) {
                requestedVideo.frameRate = 24
            }
            showToast("Sensor RAW engine: scene-accurate \(encoding.displayName) on this iPhone")
        }
        reconfigure()
    }

    func selectCodec(_ codec: VideoCodec) {
        guard canChangeSetup, codec != video.codec else { return }
        requestedVideo.codec = codec
        reconfigure()
    }

    func selectStabilization(_ mode: StabilizationMode) {
        guard canChangeSetup, mode != video.stabilization else { return }
        requestedVideo.stabilization = mode
        reconfigure()
    }

    func selectAudioFormat(_ format: AudioFormat) {
        guard canChangeSetup else { return }
        requestedVideo.audioFormat = format
        video.audioFormat = format
        reconfigure()
    }

    func setRecordsAudio(_ on: Bool) {
        guard canChangeSetup else { return }
        requestedVideo.recordsAudio = on
        video.recordsAudio = on
        reconfigure()
    }

    /// How faithful the current encoding is on this camera and engine.
    var authenticity: LogAuthenticity? {
        encodings.first { $0.encoding == video.encoding }?.authenticity
    }

    var currentFormat: VideoFormatOption? {
        formats.first { $0.id == video.formatID }
    }

    var currentLens: LensDescriptor? {
        lenses.first { $0.id == lensID }
    }

    // MARK: Photo settings

    func selectPhotoRAW(_ raw: PhotoRAWMode) {
        guard photoCapabilities.rawModes.contains(raw) else { return }
        photoRAW = raw
        if raw == .off, photoFormat == .none { photoFormat = .heif }
        if photoFormat != .none, photoProcessing == .apple, appleProcessingIsEightBit, photoBitDepth > 8 {
            photoBitDepth = 8
            showToast("Next to a sensor RAW, Apple's processed image is 8-bit. Choose Natural for more.")
        }
        enforceZoomRule()
        syncProRAWNeed()
    }

    func selectPhotoFormat(_ format: PhotoProcessedFormat) {
        guard photoCapabilities.processedFormats.contains(format) else { return }
        if format == .none, photoRAW == .off { return }
        photoFormat = format
        if !format.bitDepths.contains(photoBitDepth) {
            photoBitDepth = format.bitDepths.last ?? 8
        }
        if photoProcessing == .apple, appleProcessingIsEightBit, photoBitDepth > 8 {
            photoBitDepth = format.bitDepths.first ?? 8
        }
        syncProRAWNeed()
    }

    func selectPhotoBitDepth(_ depth: Int) {
        guard photoFormat.bitDepths.contains(depth) else { return }
        if depth > 8, photoProcessing == .apple, appleProcessingIsEightBit {
            guard photoCapabilities.rawModes.contains(.bayer) else {
                showToast("This camera delivers 8-bit photos only.")
                return
            }
            photoProcessing = .natural
            showToast("More than 8 bits comes from the sensor RAW here, so processing is now Natural.")
            enforceZoomRule()
        }
        photoBitDepth = depth
        syncProRAWNeed()
    }

    func selectPhotoProcessing(_ processing: PhotoProcessing) {
        if processing == .natural, !photoCapabilities.rawModes.contains(.bayer) {
            showToast("This camera has no sensor RAW, so Natural processing isn't available.")
            return
        }
        photoProcessing = processing
        if processing == .apple, appleProcessingIsEightBit, photoBitDepth > 8, photoFormat != .none {
            photoBitDepth = 8
            showToast("Apple's processing is 8-bit on this setup. ProRAW or Natural give more.")
        }
        enforceZoomRule()
        syncProRAWNeed()
    }

    /// More than 8 bits has to come from RAW data: ProRAW under Apple's processing, the sensor RAW under Natural.
    /// True when Apple's processing can only give 8 bits with the current choices.
    private var appleProcessingIsEightBit: Bool {
        photoRAW == .bayer || !photoCapabilities.rawModes.contains(.proRAW)
    }

    /// ProRAW must be switched on in the camera before use, also when it is only the hidden source of a
    /// high-bit-depth file.
    private var needsProRAW: Bool {
        if photoRAW == .proRAW { return true }
        guard photoCapabilities.rawModes.contains(.proRAW) else { return false }
        return photoRAW == .off && photoFormat != .none && photoBitDepth > 8 && photoProcessing == .apple
    }

    private func syncProRAWNeed() {
        if needsProRAW != requestedProRAW {
            reconfigure()
        }
    }

    /// Single-exposure RAW can only be taken unzoomed.
    var zoomLocked: Bool {
        if mode == .video { return video.engine == .sensorRAW }
        return photoRAW == .bayer || (photoProcessing == .natural && photoFormat != .none)
    }

    private func enforceZoomRule() {
        if zoomLocked, zoom != 1 {
            zoom = 1
            lastLocalZoomChange = Date()
            engine.setZoom(1)
        }
    }

    var photoResolutionLabel: String {
        let options = photoCapabilities.maxDimensionOptions
        guard !options.isEmpty else { return "—" }
        let chosen = photoResolutionIndex.flatMap { $0 < options.count ? options[$0] : nil } ?? options[options.count - 1]
        return chosen.megapixelLabel
    }

    /// One-line description of what the shutter will write, e.g. "RAW + HEIF 10-bit".
    var photoSummary: String {
        var parts: [String] = []
        if photoRAW != .off { parts.append(photoRAW.label) }
        if photoFormat != .none {
            parts.append(photoFormat.bitDepths.count > 1 ? "\(photoFormat.label) \(photoBitDepth)-bit" : photoFormat.label)
        }
        return parts.joined(separator: " + ")
    }

    func capturePhoto() {
        guard mode == .photo, cameraAuthorized == true, !isReconfiguring, photosInFlight < 4 else { return }
        let options = photoCapabilities.maxDimensionOptions
        let dimensions = photoResolutionIndex.flatMap { $0 < options.count ? options[$0] : nil }
            ?? options.last ?? CMVideoDimensions(width: 0, height: 0)
        let request = PhotoRequest(raw: photoRAW,
                                   processed: photoFormat,
                                   bitDepth: photoBitDepth,
                                   processing: photoProcessing,
                                   look: look,
                                   aspect: photoAspect,
                                   maxDimensions: dimensions,
                                   flash: photoCapabilities.supportsFlash ? flash : .off,
                                   quality: photoQuality,
                                   rotationAngle: 0,
                                   destination: destination,
                                   prefersJPEGXLCompressedRAW: compressRAWWithJPEGXL
                                       && photoCapabilities.supportsJPEGXLCompressedRAW)
        photosInFlight += 1
        engine.capturePhoto(request)
    }

    // MARK: Look

    func selectLook(_ newLook: Look) {
        // A look can change white balance, exposure and (when baked in) the recorded picture.
        guard recordingState == .idle else {
            showToast("Stop recording to change the look.")
            return
        }
        look = newLook
        if case .recipe(let recipe) = newLook {
            // A recipe carries its own white balance and exposure nudge, as it does on the camera it came from.
            if let recipeKelvin = recipe.whiteBalance.kelvin {
                setWhiteBalance(.manual, kelvin: Float(recipeKelvin), tint: 0)
                whiteBalanceFromRecipe = whiteBalance == .manual
            } else if whiteBalanceFromRecipe {
                // Only undo a white balance a previous recipe set, never one the user dialled in.
                setWhiteBalance(.auto)
            }
            if exposureMode != .manual {
                setBias(Float(recipe.exposureCompensation))
            }
        }
        pushLook()
    }

    func setBakeLook(_ on: Bool) {
        guard recordingState == .idle else {
            showToast("Stop recording to change the look.")
            return
        }
        bakeLook = on
        pushLook()
    }

    private func pushLook() {
        engine.setLook(LookSetup(look: look, bakeIntoVideo: bakeLook))
    }

    var userRecipes: [FilmRecipe] { recipes.filter { !$0.isBuiltIn } }

    /// Adds a new recipe or replaces the one with the same id. Built-in recipes are saved as copies.
    func saveRecipe(_ recipe: FilmRecipe) {
        var edited = recipe
        if edited.isBuiltIn {
            edited.id = UUID()
            edited.isBuiltIn = false
        }
        if let index = recipes.firstIndex(where: { $0.id == edited.id }) {
            recipes[index] = edited
        } else {
            recipes.append(edited)
        }
        RecipeLibrary.saveUserRecipes(recipes)
        selectLook(.recipe(edited))
    }

    func deleteRecipe(_ recipe: FilmRecipe) {
        guard !recipe.isBuiltIn else { return }
        recipes.removeAll { $0.id == recipe.id }
        RecipeLibrary.saveUserRecipes(recipes)
        if case .recipe(let current) = look, current.id == recipe.id {
            selectLook(.none)
        }
    }

    /// Shows a recipe that is being edited without saving it.
    func previewRecipe(_ recipe: FilmRecipe) {
        guard recordingState == .idle else { return }
        look = .recipe(recipe)
        pushLook()
    }

    /// Puts a look back without touching white balance or exposure (used when an edit is cancelled).
    func restoreLook(_ previous: Look) {
        look = previous
        pushLook()
    }

    func importLUT(from url: URL, input: ColorEncoding) {
        do {
            let lut = try LUTLibrary.importCube(at: url, input: input)
            userLUTs.append(lut)
            selectLook(.userLUT(lut))
        } catch let error as LUT3D.CubeError {
            alert = CaptureError("Can't use this LUT", error.description)
        } catch let error as CaptureError {
            alert = error
        } catch {
            alert = CaptureError("Can't read LUT", error.localizedDescription)
        }
    }

    func setLUTInput(_ lut: UserLUT, input: ColorEncoding) {
        guard let index = userLUTs.firstIndex(where: { $0.id == lut.id }) else { return }
        userLUTs[index].input = input
        LUTLibrary.update(userLUTs[index])
        if case .userLUT(let current) = look, current.id == lut.id {
            selectLook(.userLUT(userLUTs[index]))
        }
    }

    func deleteLUT(_ lut: UserLUT) {
        userLUTs.removeAll { $0.id == lut.id }
        LUTLibrary.delete(lut)
        if case .userLUT(let current) = look, current.id == lut.id {
            selectLook(.none)
        }
    }

    // MARK: Exposure

    func setExposureMode(_ newMode: ExposureMode) {
        guard limits.supportsManualExposure || newMode == .auto else { return }
        if exposureMode == .auto, newMode != .auto {
            // Start manual control from where the meter is, so the picture doesn't jump.
            iso = min(max(readout.iso, limits.minISO), limits.maxISO)
            if mode == .video, video.frameRate > 0 {
                shutter = 1.0 / (2.0 * video.frameRate)
            } else {
                shutter = readout.shutter
            }
            shutter = min(max(shutter, limits.minShutter), limits.maxShutter)
        }
        exposureMode = newMode
        pushExposure()
    }

    func setShutter(_ seconds: Double) {
        shutter = min(max(seconds, limits.minShutter), limits.maxShutter)
        if exposureMode == .auto { exposureMode = .shutterPriority }
        pushExposure()
    }

    func setISO(_ value: Float) {
        iso = min(max(value, limits.minISO), limits.maxISO)
        exposureMode = .manual
        pushExposure()
    }

    func setBias(_ value: Float) {
        bias = min(max(value, limits.minBias), limits.maxBias)
        lastLocalBiasChange = Date()
        pushExposure()
    }

    private func pushExposure() {
        engine.setExposure(mode: exposureMode, shutter: shutter, iso: iso, bias: bias)
    }

    /// Shutter angle of the current (or metered) exposure at the video frame rate.
    var shutterAngle: Double {
        let seconds = exposureMode == .auto ? readout.shutter : shutter
        return min(360, 360.0 * video.frameRate * seconds)
    }

    func setShutterAngle(_ degrees: Double) {
        guard video.frameRate > 0 else { return }
        setShutter(degrees / (360.0 * video.frameRate))
    }

    /// The shutter and ISO to display: the manual values, or what the meter chose.
    var displayedShutter: Double { exposureMode == .auto ? readout.shutter : shutter }
    var displayedISO: Float { exposureMode == .manual ? iso : readout.iso }

    // MARK: Focus

    func setFocusSetting(_ setting: FocusSetting) {
        guard setting == .auto || limits.supportsManualFocus else { return }
        if setting == .manual, focusSetting == .auto {
            lensPosition = readout.lensPosition
        }
        focusSetting = setting
        focusPoint = nil
        pushFocus()
    }

    func setLensPosition(_ position: Float) {
        guard limits.supportsManualFocus else { return }
        lensPosition = min(max(position, 0), 1)
        focusSetting = .manual
        pushFocus()
    }

    private func pushFocus() {
        engine.setFocus(focusSetting, lensPosition: lensPosition)
    }

    /// Tap to focus and meter. `point` and `viewSize` are in the preview view's coordinate space.
    func focus(atViewPoint point: CGPoint, viewSize: CGSize) {
        guard !usesSystemPreview, let renderer,
              let devicePoint = renderer.devicePoint(forViewPoint: point, viewSize: viewSize) else { return }
        guard focusSetting == .auto || exposureMode == .auto else { return }
        if recordingState != .idle, video.engine == .sensorRAW { return }
        engine.focusAndExpose(at: devicePoint)
        focusPoint = point
        focusTask?.cancel()
        focusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.focusPoint = nil
        }
    }

    // MARK: White balance

    func setWhiteBalance(_ setting: WhiteBalanceSetting, kelvin newKelvin: Float? = nil, tint newTint: Float? = nil) {
        guard setting != .manual || limits.supportsManualWhiteBalance else { return }
        if setting == .manual, whiteBalance != .manual, newKelvin == nil {
            kelvin = readout.kelvin
            tint = readout.tint
        }
        if let newKelvin { kelvin = min(max(newKelvin, 2000), 12000) }
        if let newTint { tint = min(max(newTint, -150), 150) }
        whiteBalance = setting
        whiteBalanceFromRecipe = false
        pushWhiteBalance()
    }

    private func pushWhiteBalance() {
        engine.setWhiteBalance(whiteBalance, kelvin: kelvin, tint: tint)
    }

    var displayedKelvin: Float { whiteBalance == .manual ? kelvin : readout.kelvin }
    var displayedTint: Float { whiteBalance == .manual ? tint : readout.tint }

    // MARK: Zoom and torch

    func setZoom(_ factor: CGFloat) {
        guard !zoomLocked else { return }
        zoom = min(max(factor, limits.minZoom), limits.maxZoom)
        lastLocalZoomChange = Date()
        engine.setZoom(zoom)
    }

    func setTorch(_ on: Bool) {
        guard limits.hasTorch, mode == .video else { return }
        torch = on
        engine.setTorch(on)
    }

    // MARK: Monitoring

    /// Zebras, false colour, focus peaking, de-squeeze and the view-assist toggle.
    var tools: MonitorTools {
        get { toolsStorage }
        set {
            toolsStorage = newValue
            engine.setMonitorTools(newValue)
        }
    }

    var showHistogram: Bool {
        get { showHistogramStorage }
        set {
            showHistogramStorage = newValue
            pushMonitoring()
        }
    }

    var showWaveform: Bool {
        get { showWaveformStorage }
        set {
            showWaveformStorage = newValue
            pushMonitoring()
        }
    }

    private func pushMonitoring() {
        engine.setMonitorTools(toolsStorage)
        engine.setScopes(enabled: showHistogramStorage || showWaveformStorage,
                         configuration: ScopeConfiguration(histogram: showHistogramStorage,
                                                           waveform: showWaveformStorage))
    }

    /// Rectangle the picture occupies inside a preview view of the given size (for overlays).
    func pictureRect(in viewSize: CGSize) -> CGRect {
        guard !usesSystemPreview, let renderer else { return CGRect(origin: .zero, size: viewSize) }
        return renderer.pictureRect(inViewSize: viewSize)
    }

    // MARK: Recording

    var isRecording: Bool { recordingState == .recording || recordingState == .stopping }

    /// The shutter button: takes a photo, or starts / stops recording.
    func shutterPressed() {
        if mode == .photo {
            capturePhoto()
        } else {
            toggleRecording()
        }
    }

    func toggleRecording() {
        switch recordingState {
        case .idle: startRecording()
        case .recording: stopRecording()
        case .starting, .stopping: break
        }
    }

    func startRecording() {
        guard mode == .video, recordingState == .idle, cameraAuthorized == true, !isReconfiguring else { return }
        if case .external(let id) = destination, !externalDrives.contains(where: { $0.id == id }) {
            alert = CaptureError("Drive disconnected", "The external drive is no longer connected. Pick another destination.")
            return
        }
        if let free = freeBytes, free < 300_000_000 {
            alert = CaptureError("Storage full", "There isn't enough free space to record.")
            return
        }
        recordingState = .starting
        recordingDuration = 0
        droppedFrames = 0
        engine.startRecording(destination: destination)
    }

    func stopRecording() {
        guard recordingState == .recording else { return }
        recordingState = .stopping
        engine.stopRecording()
    }

    /// Time-of-day timecode of the frame being recorded, "HH:MM:SS:FF".
    var timecode: String {
        let quanta = max(timecodeQuanta, 1)
        let elapsedFrames = Int((recordingDuration * video.frameRate).rounded(.down))
        let total = startTimecodeFrame + max(elapsedFrames, 0)
        let frames = total % quanta
        let seconds = (total / quanta) % 60
        let minutes = (total / (quanta * 60)) % 60
        let hours = (total / (quanta * 3600)) % 24
        return String(format: "%02d:%02d:%02d:%02d", hours, minutes, seconds, frames)
    }

    /// Estimated megabits per second of the current video setup.
    var videoBitrate: Double {
        CodecSupport.megabitsPerSecond(video.codec, width: recordWidth, height: recordHeight, frameRate: video.frameRate)
    }

    /// Seconds of recording that fit in the free space, when known.
    var remainingRecordingTime: Double? {
        guard let freeBytes, videoBitrate > 0 else { return nil }
        return Double(freeBytes) * 8.0 / (videoBitrate * 1_000_000.0)
    }

    // MARK: Storage

    func selectDestination(_ newDestination: StorageDestination) {
        guard recordingState == .idle else { return }
        destination = newDestination
        freeBytes = MediaStore.shared.freeBytes(for: newDestination)
        Task { [weak self] in
            switch newDestination {
            case .photoLibrary:
                let allowed = await MediaStore.shared.requestPhotoLibraryAccess()
                if !allowed {
                    self?.destination = .appDocuments
                    self?.showToast("Photos access is off. Saving to Files instead.")
                }
            case .external:
                let allowed = await MediaStore.shared.requestExternalStorageAccess()
                if !allowed {
                    self?.destination = .appDocuments
                    self?.showToast("External storage access was denied. Saving to Files instead.")
                }
            case .appDocuments:
                break
            }
            self?.refreshSystemStatus()
        }
    }

    private func refreshSystemStatus() {
        thermalState = ProcessInfo.processInfo.thermalState
        let level = UIDevice.current.batteryLevel
        if level >= 0 { batteryLevel = level }
        let drives = MediaStore.shared.externalDrives()
        if drives != externalDrives { externalDrives = drives }
        if case .external(let id) = destination, !drives.contains(where: { $0.id == id }), recordingState == .idle {
            destination = .appDocuments
            showToast("External drive removed. Saving to Files.")
        }
        let free = MediaStore.shared.freeBytes(for: destination)
        if free != freeBytes { freeBytes = free }
        // A writer that runs out of space loses the whole take, so stop while the file can still be closed.
        // The reserve covers eight seconds at the current bitrate (this check runs every four).
        if recordingState == .recording, let free {
            let reserve = max(200_000_000.0, videoBitrate * 1_000_000.0)
            if Double(free) < reserve {
                stopRecording()
                alert = CaptureError("Storage almost full",
                                     "Recording stopped so the clip could be saved. Free up space or choose another destination.")
            }
        }
    }

    // MARK: Toast

    /// Shows a status line. Messages arriving close together are shown one after another, so none is lost.
    func showToast(_ message: String) {
        guard message != toast, message != toastQueue.last else { return }
        toastQueue.append(message)
        if toastQueue.count > 3 {
            toastQueue.removeFirst(toastQueue.count - 3)
        }
        guard toastTask == nil else { return }
        toastTask = Task { [weak self] in
            while let model = self, !model.toastQueue.isEmpty {
                let next = model.toastQueue.removeFirst()
                model.toast = next
                // Long messages stay up long enough to read.
                let seconds = min(max(1.5 + Double(next.count) / 22.0, 2.5), 7.0)
                try? await Task.sleep(for: .seconds(seconds))
            }
            self?.toast = nil
            self?.toastTask = nil
        }
    }

    // MARK: Labels

    static let shutterSpeeds: [Double] = [
        1.0 / 8000, 1.0 / 4000, 1.0 / 2000, 1.0 / 1000, 1.0 / 500, 1.0 / 250, 1.0 / 125, 1.0 / 100,
        1.0 / 60, 1.0 / 50, 1.0 / 48, 1.0 / 30, 1.0 / 25, 1.0 / 24, 1.0 / 15, 1.0 / 8, 1.0 / 4, 1.0 / 2, 1.0
    ]

    static let shutterAngles: [Double] = [11.25, 22.5, 45, 90, 144, 172.8, 180, 270, 360]

    static let isoStops: [Float] = [
        25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600,
        2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800
    ]

    /// Shutter speeds this camera can use right now.
    var availableShutterSpeeds: [Double] {
        CameraModel.shutterSpeeds.filter { $0 >= limits.minShutter * 0.999 && $0 <= limits.maxShutter * 1.001 }
    }

    var availableISOStops: [Float] {
        CameraModel.isoStops.filter { $0 >= limits.minISO && $0 <= limits.maxISO }
    }

    nonisolated static func shutterLabel(_ seconds: Double) -> String {
        guard seconds > 0 else { return "—" }
        if seconds >= 0.4 {
            return String(format: seconds >= 10 ? "%.0f″" : "%.1f″", seconds)
        }
        return "1/\(Int((1.0 / seconds).rounded()))"
    }

    nonisolated static func angleLabel(_ degrees: Double) -> String {
        abs(degrees - degrees.rounded()) < 0.05 ? "\(Int(degrees.rounded()))°" : String(format: "%.1f°", degrees)
    }

    nonisolated static func isoLabel(_ iso: Float) -> String {
        "\(Int(iso.rounded()))"
    }

    nonisolated static func durationLabel(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0).rounded(.down))
        let h = total / 3600
        let m = (total / 60) % 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    nonisolated static func bytesLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: Persistence

    private struct SavedSettings: Codable {
        var mode: CaptureMode
        var video: VideoSetup
        var photoRAW: PhotoRAWMode
        var photoFormat: PhotoProcessedFormat
        var photoBitDepth: Int
        var photoProcessing: PhotoProcessing
        var photoAspect: PhotoAspect
        var photoQuality: Double
        var compressRAWWithJPEGXL: Bool
        var recipeID: UUID?
        var lutID: UUID?
        var bakeLook: Bool
        var frameGuide: FrameGuide
        var showGrid: Bool
        var showHistogram: Bool
        var showWaveform: Bool
        var showAudioMeters: Bool
        var zebras: Bool
        var zebraLevel: Float
        var focusPeaking: Bool
        var savesToFiles: Bool
    }

    private static let settingsKey = "argent.settings.v1"

    func saveSettings() {
        var recipeID: UUID?
        var lutID: UUID?
        switch look {
        case .recipe(let recipe): recipeID = recipe.id
        case .userLUT(let lut): lutID = lut.id
        case .none: break
        }
        let saved = SavedSettings(mode: mode, video: requestedVideo, photoRAW: photoRAW, photoFormat: photoFormat,
                                  photoBitDepth: photoBitDepth, photoProcessing: photoProcessing,
                                  photoAspect: photoAspect, photoQuality: photoQuality,
                                  compressRAWWithJPEGXL: compressRAWWithJPEGXL, recipeID: recipeID, lutID: lutID,
                                  bakeLook: bakeLook, frameGuide: frameGuide, showGrid: showGrid,
                                  showHistogram: showHistogramStorage, showWaveform: showWaveformStorage,
                                  showAudioMeters: showAudioMeters, zebras: toolsStorage.zebras,
                                  zebraLevel: toolsStorage.zebraLevel, focusPeaking: toolsStorage.focusPeaking,
                                  savesToFiles: destination == .appDocuments)
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: CameraModel.settingsKey)
        }
    }

    private func restoreSettings() {
        guard let data = UserDefaults.standard.data(forKey: CameraModel.settingsKey),
              let saved = try? JSONDecoder().decode(SavedSettings.self, from: data) else { return }
        mode = saved.mode
        requestedVideo = saved.video
        video = saved.video
        photoRAW = saved.photoRAW
        photoFormat = saved.photoFormat
        photoBitDepth = saved.photoBitDepth
        photoProcessing = saved.photoProcessing
        photoAspect = saved.photoAspect
        photoQuality = min(max(saved.photoQuality, 0.5), 1)
        compressRAWWithJPEGXL = saved.compressRAWWithJPEGXL
        bakeLook = saved.bakeLook
        frameGuide = saved.frameGuide
        showGrid = saved.showGrid
        showHistogramStorage = saved.showHistogram
        showWaveformStorage = saved.showWaveform
        showAudioMeters = saved.showAudioMeters
        toolsStorage.zebras = saved.zebras
        toolsStorage.zebraLevel = saved.zebraLevel
        toolsStorage.focusPeaking = saved.focusPeaking
        destination = saved.savesToFiles ? .appDocuments : .photoLibrary
        if let id = saved.recipeID, let recipe = recipes.first(where: { $0.id == id }) {
            look = .recipe(recipe)
        } else if let id = saved.lutID, let lut = userLUTs.first(where: { $0.id == id }) {
            look = .userLUT(lut)
        }
    }
}
