import Foundation
import AVFoundation
import CoreMedia
import CoreVideo

// Manual controls, recording and photo capture. Everything here hops to the session queue.

extension CaptureEngine {
    // MARK: Manual controls

    func setExposure(mode: ExposureMode, shutter: Double, iso: Float, bias: Float) {
        sessionQueue.async {
            self.controls.exposureMode = mode
            self.controls.shutter = shutter
            self.controls.iso = iso
            self.controls.bias = bias
            self.withDevice { self.applyExposure(to: $0) }
        }
    }

    func setFocus(_ setting: FocusSetting, lensPosition: Float) {
        sessionQueue.async {
            self.controls.focus = setting
            self.controls.lensPosition = lensPosition
            self.withDevice { self.applyFocus(to: $0) }
        }
    }

    func setWhiteBalance(_ setting: WhiteBalanceSetting, kelvin: Float, tint: Float) {
        sessionQueue.async {
            self.controls.whiteBalance = setting
            self.controls.kelvin = kelvin
            self.controls.tint = tint
            self.withDevice { self.applyWhiteBalance(to: $0) }
        }
    }

    func setZoom(_ factor: CGFloat) {
        sessionQueue.async {
            self.controls.zoom = factor
            self.withDevice { self.applyZoom(to: $0) }
        }
    }

    func setTorch(_ on: Bool) {
        sessionQueue.async {
            self.controls.torch = on
            self.withDevice { self.applyTorch(to: $0) }
        }
    }

    /// Focuses and meters on a point given in sensor coordinates (0…1, origin top-left of the landscape frame).
    func focusAndExpose(at point: CGPoint) {
        sessionQueue.async {
            guard self.activeRecording?.engine != .sensorRAW else { return }
            self.withDevice { device in
                if self.controls.focus == .auto, device.isFocusPointOfInterestSupported,
                   device.isFocusModeSupported(.autoFocus) {
                    device.focusPointOfInterest = point
                    device.focusMode = .autoFocus
                }
                if self.controls.exposureMode == .auto, device.isExposurePointOfInterestSupported,
                   device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposurePointOfInterest = point
                    device.exposureMode = .continuousAutoExposure
                }
                device.isSubjectAreaChangeMonitoringEnabled = true
                self.tapFocusActive = true
            }
        }
    }

    /// The scene changed after a tap-to-focus: go back to continuous focus and metering on the centre.
    func subjectAreaChanged() {
        guard tapFocusActive, activeRecording?.engine != .sensorRAW else { return }
        tapFocusActive = false
        withDevice { device in
            let centre = CGPoint(x: 0.5, y: 0.5)
            if self.controls.focus == .auto {
                if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = centre }
                if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            }
            if self.controls.exposureMode == .auto {
                if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = centre }
                if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            }
            device.isSubjectAreaChangeMonitoringEnabled = false
        }
        emit(.subjectAreaChanged)
    }

    /// Runs `body` with the active camera locked for configuration.
    func withDevice(_ body: (AVCaptureDevice) -> Void) {
        guard let device else { return }
        do {
            try device.lockForConfiguration()
            body(device)
            device.unlockForConfiguration()
        } catch {
            emit(.notice(CaptureError("Camera busy", "The camera settings could not be changed.")))
        }
    }

    /// Re-applies every manual control (after the camera or its format changed).
    func applyControls() {
        withDevice { device in
            self.applyExposure(to: device)
            self.applyFocus(to: device)
            self.applyWhiteBalance(to: device)
            self.applyZoom(to: device)
            self.applyTorch(to: device)
        }
    }

    private func clampedDuration(_ seconds: Double, device: AVCaptureDevice) -> CMTime {
        let format = device.activeFormat
        var duration = CMTime(seconds: max(seconds, 0.000_001), preferredTimescale: 1_000_000_000)
        var longest = format.maxExposureDuration
        if configuration.mode == .video {
            let frame = FrameRates.duration(for: configuration.video.frameRate)
            if frame < longest { longest = frame }
        }
        if duration > longest { duration = longest }
        if duration < format.minExposureDuration { duration = format.minExposureDuration }
        return duration
    }

    private func clampedISO(_ iso: Float, device: AVCaptureDevice) -> Float {
        min(max(iso, device.activeFormat.minISO), device.activeFormat.maxISO)
    }

    private func applyExposure(to device: AVCaptureDevice) {
        let bias = min(max(controls.bias, device.minExposureTargetBias), device.maxExposureTargetBias)
        switch controls.exposureMode {
        case .auto:
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.setExposureTargetBias(bias)
        case .shutterPriority:
            guard device.isExposureModeSupported(.custom) else { return }
            // Keep the ISO the meter last settled on; the polling loop steers it from here.
            let iso = clampedISO(device.iso, device: device)
            device.setExposureModeCustom(duration: clampedDuration(controls.shutter, device: device), iso: iso)
            device.setExposureTargetBias(bias)
        case .manual:
            guard device.isExposureModeSupported(.custom) else { return }
            device.setExposureModeCustom(duration: clampedDuration(controls.shutter, device: device),
                                         iso: clampedISO(controls.iso, device: device))
        }
    }

    private func applyFocus(to device: AVCaptureDevice) {
        switch controls.focus {
        case .auto:
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isSmoothAutoFocusSupported {
                device.isSmoothAutoFocusEnabled = configuration.mode == .video
            }
        case .manual:
            if device.isLockingFocusWithCustomLensPositionSupported {
                device.setFocusModeLocked(lensPosition: min(max(controls.lensPosition, 0), 1))
            }
        }
    }

    private func applyWhiteBalance(to device: AVCaptureDevice) {
        switch controls.whiteBalance {
        case .auto:
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        case .locked:
            if device.isWhiteBalanceModeSupported(.locked) {
                device.whiteBalanceMode = .locked
            }
        case .manual:
            guard device.isLockingWhiteBalanceWithCustomDeviceGainsSupported else { return }
            let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: controls.kelvin,
                                                                              tint: controls.tint)
            let gains = clampedGains(device.deviceWhiteBalanceGains(for: values), device: device)
            device.setWhiteBalanceModeLocked(with: gains)
        }
    }

    private func applyZoom(to device: AVCaptureDevice) {
        let upper = min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor)
        let lower = device.minAvailableVideoZoomFactor
        var wanted = controls.zoom
        if configuration.mode == .video, configuration.video.engine == .sensorRAW {
            // Sensor RAW reads the whole sensor; digital zoom doesn't exist there.
            wanted = 1
        }
        device.videoZoomFactor = min(max(wanted, lower), max(upper, lower))
    }

    private func applyTorch(to device: AVCaptureDevice) {
        guard device.hasTorch, device.isTorchAvailable else { return }
        let wanted: AVCaptureDevice.TorchMode = (controls.torch && configuration.mode == .video) ? .on : .off
        if device.isTorchModeSupported(wanted), device.torchMode != wanted {
            device.torchMode = wanted
        }
    }

    // MARK: Photo

    func capturePhoto(_ request: PhotoRequest) {
        sessionQueue.async {
            guard self.configuration.mode == .photo, self.device != nil else { return }
            var request = request
            request.rotationAngle = self.captureAngle
            self.photoController.capture(request) { [weak self] result in
                // PhotoCaptureController completes on the main queue.
                let mapped: Result<PhotoCaptureResult, CaptureError> = result.mapError { error in
                    (error as? CaptureError) ?? CaptureError("Photo failed", error.localizedDescription)
                }
                MainActor.assumeIsolated {
                    self?.onEvent?(.photoFinished(mapped))
                }
            }
        }
    }

    // MARK: Recording

    func startRecording(destination: StorageDestination) {
        sessionQueue.async {
            guard self.configuration.mode == .video, self.activeRecording == nil, let device = self.device else {
                // The interface is already waiting in its starting state; it must hear back either way.
                let reason = self.activeRecording != nil ? "The previous take is still being saved."
                    : "The camera isn't ready to record."
                self.emit(.recordingFinished(.failure(CaptureError("Can't start recording", reason))))
                return
            }
            do {
                switch self.configuration.video.engine {
                case .native:
                    try self.startNativeRecording(device: device, destination: destination)
                case .sensorRAW:
                    try self.startSensorRAWRecording(device: device, destination: destination)
                case .proResRAW:
                    try self.startProResRAWRecording(device: device, destination: destination)
                }
            } catch {
                self.detachRouting()
                self.activeRecording = nil
                if let url = self.startingClipURL {
                    // Nothing usable was written; remove the empty file or folder and let go of the drive.
                    self.startingClipURL = nil
                    try? FileManager.default.removeItem(at: url)
                    self.releaseExternalScope(url, destination: destination)
                }
                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                // Undo any focus or white-balance lock taken before the failure.
                self.applyControls()
                self.scheduleRenderUpdate(force: true)
                let wrapped = (error as? CaptureError) ?? CaptureError("Can't start recording", error.localizedDescription)
                self.emit(.recordingFinished(.failure(wrapped)))
            }
        }
    }

    func stopRecording() {
        sessionQueue.async {
            self.finishRecording(because: nil)
        }
    }

    private func timecodeSettings(frameRate: Double) -> MovieRecorder.TimecodeSettings {
        let quanta = FrameRates.timecodeQuanta(for: frameRate)
        let parts = Calendar.current.dateComponents([.hour, .minute, .second, .nanosecond], from: Date())
        let seconds = (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
        let fraction = Double(parts.nanosecond ?? 0) / 1_000_000_000
        let frame = min(Int(fraction * Double(quanta)), max(quanta - 1, 0))
        return MovieRecorder.TimecodeSettings(startFrame: seconds * quanta + frame,
                                              frameQuanta: quanta,
                                              frameDuration: FrameRates.duration(for: frameRate))
    }

    private static let machineIdentifier: String = {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
        }
    }()

    private func movieMetadata(note: String) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item
        }
        return [
            item(.quickTimeMetadataMake, "Apple"),
            item(.quickTimeMetadataModel, CaptureEngine.machineIdentifier),
            item(.quickTimeMetadataSoftware, "Argent"),
            item(.quickTimeMetadataCreationDate, ISO8601DateFormatter().string(from: Date())),
            item(.quickTimeMetadataComment, note)
        ]
    }

    private func encodingNote(authenticity: LogAuthenticity?) -> String {
        let video = configuration.video
        var parts = ["Argent", video.engine.label, video.encoding.displayName]
        if let authenticity { parts.append(authenticity.label) }
        if lookSetup.bakeIntoVideo, lookSetup.look != .none {
            parts.append("Look: \(lookSetup.look.name)")
        }
        return parts.joined(separator: " · ")
    }

    private func audioSettings(pcm: Bool) -> [String: Any]? {
        guard configuration.video.recordsAudio, audioInput != nil, session.outputs.contains(audioOutput) else { return nil }
        let recommended = audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov)
        if !pcm { return recommended }
        let rate = (recommended?[AVSampleRateKey] as? NSNumber)?.doubleValue ?? 48_000
        let channels = (recommended?[AVNumberOfChannelsKey] as? NSNumber)?.intValue ?? 1
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        if let layout = recommended?[AVChannelLayoutKey] {
            settings[AVChannelLayoutKey] = layout
        }
        return settings
    }

    private func playbackTransform() -> CGAffineTransform {
        CGAffineTransform(rotationAngle: captureAngle * .pi / 180)
    }

    private func attach(_ recorder: MovieRecorder) {
        recorder.onFailure = { [weak self] error in
            self?.sessionQueue.async {
                let wrapped = (error as? CaptureError) ?? CaptureError("Recording stopped", error.localizedDescription)
                self?.finishRecording(because: wrapped)
            }
        }
    }

    /// Clears everything the frame callbacks use for recording and returns what was attached.
    @discardableResult
    func detachRouting() -> (recorder: MovieRecorder?, audio: AudioRecorder?) {
        routingLock.lock()
        let recorder = routing.recorder
        let audio = routing.audioRecorder
        routing.recorder = nil
        routing.audioRecorder = nil
        routing.route = .none
        routing.pool = nil
        routing.rawStream = nil
        routing.rawPreviewActive = false
        routingLock.unlock()
        return (recorder, audio)
    }

    // MARK: Native engine

    private func startNativeRecording(device: AVCaptureDevice, destination: StorageDestination) throws {
        let video = configuration.video
        guard !video.codec.isRAW else {
            throw CaptureError("Codec unavailable", "Pick HEVC or ProRes for the native engine.")
        }
        let width = state.recordWidth
        let height = state.recordHeight
        let baseName = MediaStore.makeBaseName()
        let url = try mediaStore.newClipURL(destination: destination, baseName: baseName, pathExtension: "mov")
        startingClipURL = url

        // The renderer is only in the path when the signal has to change: a log transcode or a baked look.
        let needsRender = sourcePlan?.transcode != nil || (lookSetup.bakeIntoVideo && lookSetup.look != .none)
        var pool: CVPixelBufferPool?
        let settings: [String: Any]?
        if needsRender {
            guard let renderer else {
                throw CaptureError("Can't record", "The graphics processor is unavailable.")
            }
            let format = FrameRenderer.outputPixelFormat(for: video.codec.chroma)
            pool = renderer.makeOutputPool(width: width, height: height, pixelFormat: format)
            guard pool != nil else {
                throw CaptureError("Can't record", "Not enough memory for \(width)×\(height) frames.")
            }
            settings = MovieRecorder.outputSettings(codec: video.codec, width: width, height: height,
                                                    frameRate: video.frameRate, tenBit: true,
                                                    colorProperties: MovieRecorder.rec709ColorProperties)
        } else {
            let tenBit = DeviceCatalog.isTenBit(DeviceCatalog.pixelFormat(of: device.activeFormat))
            settings = MovieRecorder.outputSettings(codec: video.codec, width: width, height: height,
                                                    frameRate: video.frameRate, tenBit: tenBit,
                                                    colorProperties: nil)
        }
        guard let settings else {
            throw CaptureError("Codec unavailable", "This codec can't be used here.")
        }

        let timecode = timecodeSettings(frameRate: video.frameRate)
        let recorder = MovieRecorder(
            url: url,
            video: MovieRecorder.VideoSettings(width: width, height: height, frameRate: video.frameRate,
                                               outputSettings: settings, transform: playbackTransform(),
                                               mediaTimeScale: MovieRecorder.mediaTimeScale(for: video.frameRate)),
            audioSettings: audioSettings(pcm: video.audioFormat == .pcm),
            timecode: timecode,
            metadata: movieMetadata(note: encodingNote(authenticity: sourcePlan?.authenticity)))
        attach(recorder)
        try recorder.start()

        videoOutput.alwaysDiscardsLateVideoFrames = false
        startingClipURL = nil
        activeRecording = ActiveRecording(engine: .native, destination: destination, baseName: baseName,
                                          fileName: url.lastPathComponent, clipURL: url)
        routingLock.lock()
        routing.recorder = recorder
        routing.pool = pool
        routing.route = needsRender ? .rendered : .passthrough
        routingLock.unlock()

        emit(.recordingStarted(startTimecodeFrame: timecode.startFrame, frameQuanta: timecode.frameQuanta))
    }

    // MARK: Sensor RAW engine

    private func startSensorRAWRecording(device: AVCaptureDevice, destination: StorageDestination) throws {
        guard let stream = rawStream, rawPixelFormat != 0 else {
            throw CaptureError("Sensor RAW unavailable", "This camera isn't offering Bayer RAW frames right now.")
        }
        if !photoOutput.isShutterSoundSuppressionSupported {
            emit(.notice(CaptureError("Shutter sound",
                                      "This iPhone's region requires the shutter sound, which will be heard on every frame.")))
        }
        let video = configuration.video
        let framing = SensorRAWFraming(rawValue: video.formatID ?? "") ?? .uhd
        let baseName = MediaStore.makeBaseName()
        let isSequence = video.codec == .cinemaDNG

        // Focus and white balance hold still for the whole take so every frame develops identically.
        var recording = ActiveRecording(engine: .sensorRAW, destination: destination, baseName: baseName,
                                        fileName: baseName)
        recording.restoreFocusMode = device.focusMode
        recording.restoreWhiteBalanceMode = device.whiteBalanceMode
        let kelvin = Double(device.temperatureAndTintValues(
            for: clampedGains(device.deviceWhiteBalanceGains, device: device)).temperature)
        withDevice { device in
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            // Bayer frames can only be captured unzoomed.
            if device.videoZoomFactor != 1, device.minAvailableVideoZoomFactor <= 1 { device.videoZoomFactor = 1 }
        }
        if let connection = photoOutput.connection(with: .video) {
            let angle = captureAngle
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }

        var configuration = SensorRAWStream.Configuration(frameRate: video.frameRate,
                                                          encoding: video.encoding,
                                                          framing: framing,
                                                          chroma: video.codec.chroma,
                                                          rawPixelFormat: rawPixelFormat,
                                                          maxPhotoDimensions: rawDimensions,
                                                          sceneKelvin: kelvin,
                                                          cinemaDNGDirectory: nil,
                                                          baseName: baseName,
                                                          device: device)
        var audioRecorder: AudioRecorder?

        if isSequence {
            let directory = try mediaStore.newSequenceDirectory(destination: destination, baseName: baseName)
            startingClipURL = directory
            configuration.cinemaDNGDirectory = directory
            recording.sequenceDirectory = directory
            recording.fileName = directory.lastPathComponent
            if let settings = audioSettings(pcm: true) {
                let audio = AudioRecorder(url: directory.appendingPathComponent(baseName + ".wav"), settings: settings)
                try audio.start()
                audioRecorder = audio
            }
            stream.makeRecorder = nil
        } else {
            let url = try mediaStore.newClipURL(destination: destination, baseName: baseName, pathExtension: "mov")
            startingClipURL = url
            recording.fileName = url.lastPathComponent
            recording.clipURL = url
            let audio = audioSettings(pcm: video.audioFormat == .pcm)
            let timecode = timecodeSettings(frameRate: video.frameRate)
            let metadata = movieMetadata(note: encodingNote(authenticity: .sensorRAW))
            let transform = playbackTransform()
            stream.makeRecorder = { [weak self, weak stream] plan in
                guard let self,
                      let settings = MovieRecorder.outputSettings(codec: video.codec, width: plan.width,
                                                                  height: plan.height, frameRate: video.frameRate,
                                                                  tenBit: true,
                                                                  colorProperties: MovieRecorder.rec709ColorProperties)
                else { return nil }
                let recorder = MovieRecorder(
                    url: url,
                    video: MovieRecorder.VideoSettings(width: plan.width, height: plan.height,
                                                       frameRate: video.frameRate, outputSettings: settings,
                                                       transform: transform,
                                                       mediaTimeScale: MovieRecorder.mediaTimeScale(for: video.frameRate)),
                    audioSettings: audio,
                    timecode: timecode,
                    metadata: metadata)
                self.attach(recorder)
                do {
                    try recorder.start()
                } catch {
                    return nil
                }
                self.routingLock.lock()
                guard let stream, self.routing.rawStream === stream else {
                    // The take already ended (a capture outlived the stop timeout). Nobody would finish this
                    // recorder, so drop it now; with no frames written that also removes the empty file.
                    self.routingLock.unlock()
                    recorder.finish { _ in }
                    return nil
                }
                self.routing.recorder = recorder
                self.routingLock.unlock()
                return recorder
            }
        }
        stream.onFailure = { [weak self] error in
            self?.sessionQueue.async {
                self?.finishRecording(because: error)
            }
        }

        startingClipURL = nil
        activeRecording = recording
        routingLock.lock()
        routing.audioRecorder = audioRecorder
        routing.rawStream = stream
        routing.rawPreviewActive = true
        routingLock.unlock()
        scheduleRenderUpdate(force: true)
        stream.start(configuration)

        let started = timecodeSettings(frameRate: video.frameRate)
        emit(.recordingStarted(startTimecodeFrame: started.startFrame, frameQuanta: started.frameQuanta))
    }

    // MARK: ProRes RAW engine

    private func startProResRAWRecording(device: AVCaptureDevice, destination: StorageDestination) throws {
        let video = configuration.video
        guard bayerVideoPixelFormat != 0, let codec = video.codec.avCodec, video.codec.isProResRAW,
              videoOutput.availableVideoCodecTypesForAssetWriter(writingTo: .mov).contains(codec) else {
            throw CaptureError("ProRes RAW unavailable", "This iPhone isn't offering ProRes RAW in the current format.")
        }
        let baseName = MediaStore.makeBaseName()
        let url = try mediaStore.newClipURL(destination: destination, baseName: baseName, pathExtension: "mov")
        startingClipURL = url

        // Apple requires a locked white balance before it will describe the RAW stream.
        var recording = ActiveRecording(engine: .proResRAW, destination: destination, baseName: baseName,
                                        fileName: url.lastPathComponent, clipURL: url)
        recording.restoreWhiteBalanceMode = device.whiteBalanceMode
        withDevice { device in
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
        }
        guard device.whiteBalanceMode == .locked,
              let settings = videoOutput.recommendedVideoSettings(forVideoCodecType: codec,
                                                                  assetWriterOutputFileType: .mov,
                                                                  outputFileURL: url) else {
            throw CaptureError("ProRes RAW unavailable",
                               "The camera didn't provide ProRes RAW settings. ProRes RAW usually needs an external drive.")
        }
        var metadata = videoOutput.recommendedMovieMetadata(forVideoCodecType: codec,
                                                            assetWriterOutputFileType: .mov) ?? []
        metadata.append(contentsOf: movieMetadata(note: "Argent · ProRes RAW"))
        let timeScale = videoOutput.recommendedMediaTimeScaleForAssetWriter
        let timecode = timecodeSettings(frameRate: video.frameRate)
        let width = (settings[AVVideoWidthKey] as? NSNumber)?.intValue ?? state.recordWidth
        let height = (settings[AVVideoHeightKey] as? NSNumber)?.intValue ?? state.recordHeight

        let recorder = MovieRecorder(
            url: url,
            video: MovieRecorder.VideoSettings(width: width, height: height, frameRate: video.frameRate,
                                               outputSettings: settings, transform: playbackTransform(),
                                               mediaTimeScale: timeScale > 0 ? timeScale
                                                   : MovieRecorder.mediaTimeScale(for: video.frameRate)),
            audioSettings: audioSettings(pcm: true),
            timecode: timecode,
            metadata: metadata)
        attach(recorder)
        try recorder.start()

        videoOutput.alwaysDiscardsLateVideoFrames = false
        startingClipURL = nil
        activeRecording = recording
        routingLock.lock()
        routing.recorder = recorder
        routing.route = .bayer
        routingLock.unlock()

        emit(.recordingStarted(startTimecodeFrame: timecode.startFrame, frameQuanta: timecode.frameQuanta))
    }

    // MARK: Finishing

    /// Stops the current recording. `problem` is set when something failed mid-take.
    func finishRecording(because problem: CaptureError?) {
        guard var recording = activeRecording, !recording.isStopping else { return }
        recording.isStopping = true
        activeRecording = recording
        let snapshot = recording

        switch recording.engine {
        case .native, .proResRAW:
            let attached = detachRouting()
            videoOutput.alwaysDiscardsLateVideoFrames = true
            restoreDeviceModes(snapshot)
            finishMovie(attached.recorder, recording: snapshot, measuredFrameRate: nil, problem: problem)

        case .sensorRAW:
            guard let stream = rawStream else {
                detachRouting()
                activeRecording = nil
                emit(.recordingFinished(.failure(problem ?? CaptureError("Recording failed", "Sensor RAW stopped."))))
                return
            }
            stream.stop { [weak self] stats in
                self?.sessionQueue.async {
                    guard let self else { return }
                    let attached = self.detachRouting()
                    self.restoreDeviceModes(snapshot)
                    self.scheduleRenderUpdate(force: true)
                    if snapshot.sequenceDirectory != nil {
                        let finishSequence = {
                            self.sessionQueue.async {
                                self.activeRecording = nil
                                if let directory = snapshot.sequenceDirectory {
                                    if stats.frames == 0 {
                                        // Nothing was captured; don't leave an empty folder behind.
                                        try? FileManager.default.removeItem(at: directory)
                                    }
                                    self.releaseExternalScope(directory, destination: snapshot.destination)
                                }
                                if let problem { self.emit(.notice(problem)) }
                                if stats.frames > 0 {
                                    let summary = ClipSummary(fileName: snapshot.fileName, duration: stats.duration,
                                                              frames: stats.frames, droppedFrames: stats.dropped,
                                                              destination: snapshot.destination,
                                                              measuredFrameRate: stats.measuredFrameRate)
                                    self.emit(.recordingFinished(.success(summary)))
                                } else {
                                    self.emit(.recordingFinished(.failure(
                                        problem ?? CaptureError("Nothing recorded", "No RAW frames arrived."))))
                                }
                            }
                        }
                        if let audio = attached.audio {
                            audio.finish(completion: finishSequence)
                        } else {
                            finishSequence()
                        }
                    } else {
                        self.finishMovie(attached.recorder, recording: snapshot,
                                         measuredFrameRate: stats.measuredFrameRate, problem: problem)
                    }
                }
            }
        }
    }

    /// Takes that end without a finished movie never reach `finishClip`, which is what closes an external
    /// drive's security scope. Leaving it open leaks a kernel resource for every such take.
    private func releaseExternalScope(_ url: URL, destination: StorageDestination) {
        guard case .external = destination else { return }
        Task { try? await self.mediaStore.finishClip(at: url, destination: destination) }
    }

    private func restoreDeviceModes(_ recording: ActiveRecording) {
        guard recording.restoreFocusMode != nil || recording.restoreWhiteBalanceMode != nil else { return }
        // The model's settings are the source of truth; re-applying them undoes the temporary locks.
        applyControls()
    }

    private func finishMovie(_ recorder: MovieRecorder?, recording: ActiveRecording,
                             measuredFrameRate: Double?, problem: CaptureError?) {
        guard let recorder else {
            activeRecording = nil
            if let url = recording.clipURL {
                try? FileManager.default.removeItem(at: url)
                releaseExternalScope(url, destination: recording.destination)
            }
            emit(.recordingFinished(.failure(problem ?? CaptureError("Nothing recorded", "No frames reached the file."))))
            return
        }
        recorder.finish { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.releaseExternalScope(recorder.url, destination: recording.destination)
                self.sessionQueue.async {
                    self.activeRecording = nil
                    let wrapped = problem ?? (error as? CaptureError)
                        ?? CaptureError("Recording failed", error.localizedDescription)
                    self.emit(.recordingFinished(.failure(wrapped)))
                }
            case .success(let summary):
                Task {
                    var destination = recording.destination
                    var saveProblem: CaptureError?
                    do {
                        try await self.mediaStore.finishClip(at: summary.url, destination: recording.destination)
                    } catch let error as CaptureError where error.title == "Saved to Files" {
                        // The store already moved the take into the app's folder.
                        destination = .appDocuments
                        saveProblem = error
                    } catch {
                        // Never lose a take: if its destination refuses it, keep it in the app's folder.
                        if FileManager.default.fileExists(atPath: summary.url.path),
                           let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                            var target = documents.appendingPathComponent(summary.url.lastPathComponent)
                            if summary.url.deletingLastPathComponent().standardizedFileURL.path
                                == documents.standardizedFileURL.path {
                                target = summary.url
                            } else {
                                if FileManager.default.fileExists(atPath: target.path) {
                                    target = documents.appendingPathComponent(
                                        String(UUID().uuidString.prefix(6)) + "_" + summary.url.lastPathComponent)
                                }
                                try? FileManager.default.moveItem(at: summary.url, to: target)
                            }
                            destination = .appDocuments
                            saveProblem = CaptureError("Saved to Files",
                                                       "The clip couldn't be added to its destination, so it was kept in Argent's folder in Files. \(error.localizedDescription)")
                        } else {
                            saveProblem = (error as? CaptureError)
                                ?? CaptureError("Couldn't save clip", error.localizedDescription)
                        }
                    }
                    let savedTo = destination
                    let saveNotice = saveProblem
                    let lost = saveProblem != nil && !FileManager.default.fileExists(atPath: summary.url.path)
                        && savedTo != .appDocuments
                    self.sessionQueue.async {
                        self.activeRecording = nil
                        if let problem { self.emit(.notice(problem)) }
                        if lost, let saveNotice {
                            self.emit(.recordingFinished(.failure(saveNotice)))
                            return
                        }
                        if let saveNotice { self.emit(.notice(saveNotice)) }
                        let clip = ClipSummary(fileName: recording.fileName, duration: summary.duration,
                                               frames: summary.frames, droppedFrames: summary.droppedFrames,
                                               destination: savedTo, measuredFrameRate: measuredFrameRate)
                        self.emit(.recordingFinished(.success(clip)))
                    }
                }
            }
        }
    }
}
