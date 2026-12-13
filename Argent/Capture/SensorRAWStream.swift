import Foundation
import AVFoundation
import CoreMedia
import CoreVideo

/// The Sensor RAW video engine: pulls unprocessed Bayer frames from the photo pipeline at the frame cadence,
/// develops each one on the GPU (debayer → white balance → gamut → log curve) and hands the result to a
/// movie recorder, or stores the frames untouched as a CinemaDNG sequence.
///
/// Because the frames never pass through Apple's video processing, this works on every iPhone that can shoot
/// Bayer RAW photos. The sustainable frame rate depends on the phone and is measured while recording.
final class SensorRAWStream: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    struct Configuration {
        var frameRate: Double
        var encoding: ColorEncoding
        var framing: SensorRAWFraming
        var chroma: ChromaSubsampling
        var rawPixelFormat: OSType
        var maxPhotoDimensions: CMVideoDimensions
        /// The camera's white-balance temperature when recording starts.
        var sceneKelvin: Double?
        /// Set to store the Bayer frames as a DNG sequence here instead of developing them into a movie.
        var cinemaDNGDirectory: URL?
        var baseName: String
        /// The camera in use. Bayer capture is only legal at 1× zoom, so the stream checks it before every frame.
        var device: AVCaptureDevice?
    }

    struct Stats {
        var frames = 0
        var dropped = 0
        var measuredFrameRate: Double?
        var duration: Double = 0
    }

    private let photoOutput: AVCapturePhotoOutput
    private let renderer: FrameRenderer
    private let captureQueue: DispatchQueue
    private let processingQueue = DispatchQueue(label: "argent.raw.process", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "argent.raw.io", qos: .userInitiated)

    private let lock = NSLock()
    private var configuration: Configuration?
    private var timer: DispatchSourceTimer?
    private var running = false
    private var stopping = false
    private var inFlight = 0
    private var backlog = 0
    private var pendingWrites = 0
    private var stopCompletion: ((Stats) -> Void)?
    private var failed = false
    private var generation = 0

    // Touched only on the processing queue.
    private var parameters: RawDevelopParameters?
    private var levels: BayerLevels?
    private var pool: CVPixelBufferPool?
    private var recorder: MovieRecorder?
    private var lastSlot = -1
    private var frameIndex = 0

    // Guarded by the lock.
    private var firstTime = CMTime.invalid
    private var lastTime = CMTime.invalid
    private var frames = 0
    private var dropped = 0

    /// Maximum captures waiting on the sensor at once. More costs memory (a 12 MP Bayer frame is 24 MB).
    private let maxInFlight = 3
    private let maxBacklog = 2
    private let maxPendingWrites = 4

    /// Called on the processing queue when the first frame arrives and the output size is known.
    /// Return a started recorder (movie mode), or nil to abort.
    var makeRecorder: ((SensorRAWFraming.Plan) -> MovieRecorder?)?
    /// Called on an arbitrary queue when the stream cannot continue.
    var onFailure: ((CaptureError) -> Void)?

    init(photoOutput: AVCapturePhotoOutput, renderer: FrameRenderer, captureQueue: DispatchQueue) {
        self.photoOutput = photoOutput
        self.renderer = renderer
        self.captureQueue = captureQueue
        super.init()
    }

    /// Presentation time of the first frame, once known. Audio earlier than this is not recorded.
    var firstFrameTime: CMTime {
        lock.lock()
        defer { lock.unlock() }
        return firstTime
    }

    var stats: Stats {
        lock.lock()
        defer { lock.unlock() }
        return makeStats()
    }

    /// Call with the lock held.
    private func makeStats() -> Stats {
        var stats = Stats(frames: frames, dropped: dropped)
        if firstTime.isValid, lastTime.isValid, frames > 1 {
            let seconds = CMTimeSubtract(lastTime, firstTime).seconds
            if seconds > 0 {
                stats.measuredFrameRate = Double(frames - 1) / seconds
                stats.duration = seconds + 1.0 / Double(max(configuration?.frameRate ?? 24, 1))
            }
        }
        return stats
    }

    /// Starts pulling frames. Call on the capture (session) queue.
    func start(_ configuration: Configuration) {
        lock.lock()
        self.configuration = configuration
        generation += 1
        running = true
        stopping = false
        failed = false
        inFlight = 0
        backlog = 0
        pendingWrites = 0
        firstTime = .invalid
        lastTime = .invalid
        frames = 0
        dropped = 0
        lock.unlock()

        processingQueue.sync {
            parameters = nil
            levels = nil
            pool = nil
            recorder = nil
            lastSlot = -1
            frameIndex = 0
        }

        let interval = 1.0 / max(configuration.frameRate, 1)
        let timer = DispatchSource.makeTimerSource(queue: captureQueue)
        timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            self?.fire()
        }
        self.timer = timer
        timer.resume()
    }

    /// Stops pulling frames, lets captures already on their way finish, then reports the totals.
    /// Call on the capture queue. The completion runs on an arbitrary queue.
    func stop(completion: @escaping (Stats) -> Void) {
        timer?.cancel()
        timer = nil
        lock.lock()
        guard running else {
            let stats = makeStats()
            lock.unlock()
            completion(stats)
            return
        }
        stopping = true
        stopCompletion = completion
        let idle = inFlight == 0
        let current = generation
        lock.unlock()

        if idle {
            drainAndComplete(generation: current)
        } else {
            // Captures normally return within a frame or two; never wait on one forever.
            captureQueue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.drainAndComplete(generation: current)
            }
        }
    }

    /// Lets queued frames and file writes finish, then reports once for the given recording.
    private func drainAndComplete(generation expected: Int) {
        processingQueue.async { [weak self] in
            guard let self else { return }
            self.ioQueue.async {
                self.lock.lock()
                guard self.generation == expected, let completion = self.stopCompletion else {
                    self.lock.unlock()
                    return
                }
                self.stopCompletion = nil
                self.running = false
                let stats = self.makeStats()
                self.lock.unlock()
                self.renderer.endRAWPreview()
                completion(stats)
            }
        }
    }

    private func fire() {
        lock.lock()
        guard running, !stopping, !failed, let configuration else {
            lock.unlock()
            return
        }
        if inFlight >= maxInFlight || backlog >= maxBacklog {
            // The sensor or the GPU is behind; skipping the slot keeps latency and memory bounded.
            if firstTime.isValid { dropped += 1 }
            lock.unlock()
            return
        }
        inFlight += 1
        lock.unlock()

        guard let connection = photoOutput.connection(with: .video), connection.isEnabled, connection.isActive,
              photoOutput.availableRawPhotoPixelFormatTypes.contains(configuration.rawPixelFormat) else {
            lock.lock()
            inFlight -= 1
            lock.unlock()
            fail(CaptureError("Sensor RAW unavailable", "The camera stopped offering Bayer RAW frames in this format."))
            return
        }

        if let device = configuration.device, device.videoZoomFactor != 1 {
            // Something zoomed mid-take (for example the Camera Control). Put it back and skip this slot.
            if (try? device.lockForConfiguration()) != nil {
                device.videoZoomFactor = 1
                device.unlockForConfiguration()
            }
            lock.lock()
            inFlight -= 1
            dropped += 1
            lock.unlock()
            return
        }

        let settings = AVCapturePhotoSettings(rawPixelFormatType: configuration.rawPixelFormat)
        settings.flashMode = .off
        settings.photoQualityPrioritization = .speed
        let wanted = configuration.maxPhotoDimensions
        let limit = photoOutput.maxPhotoDimensions
        if wanted.width > 0, wanted.width <= limit.width, wanted.height <= limit.height {
            settings.maxPhotoDimensions = wanted
        }
        if photoOutput.isShutterSoundSuppressionSupported {
            settings.isShutterSoundSuppressionEnabled = true
        }
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    private func fail(_ error: CaptureError) {
        lock.lock()
        let first = !failed
        failed = true
        lock.unlock()
        if first { onFailure?(error) }
    }

    // MARK: AVCapturePhotoCaptureDelegate

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        lock.lock()
        let accept = running && !failed && error == nil && backlog < maxBacklog
        if accept {
            backlog += 1
        } else if running, firstTime.isValid {
            dropped += 1
        }
        lock.unlock()
        guard accept else { return }

        processingQueue.async { [weak self] in
            guard let self else { return }
            self.process(photo)
            self.lock.lock()
            self.backlog -= 1
            self.lock.unlock()
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        lock.lock()
        inFlight = max(0, inFlight - 1)
        let finishNow = stopping && inFlight == 0
        let current = generation
        lock.unlock()
        if finishNow {
            drainAndComplete(generation: current)
        }
    }

    // MARK: Processing (processing queue)

    private func process(_ photo: AVCapturePhoto) {
        lock.lock()
        let configuration = self.configuration
        let alreadyFailed = failed
        lock.unlock()
        guard let configuration, !alreadyFailed, let raw = photo.pixelBuffer else { return }

        let time = photo.timestamp
        guard time.isValid else { return }
        let frameDuration = FrameRates.duration(for: configuration.frameRate)

        // Where this frame's samples sit: confirms the buffer's scale on the first frame and finds the sensor's
        // clipping ceiling whenever highlights blow out.
        let statistics = BayerLevels.statistics(of: raw)

        // First frame: read the sensor description from its DNG once and size the output.
        var dngData: Data?
        if parameters == nil {
            guard let data = photo.fileDataRepresentation(), let metadata = try? DNGMetadata.parse(data) else {
                fail(CaptureError("Sensor RAW failed", "The first RAW frame could not be read."))
                return
            }
            dngData = data
            let rawWidth = CVPixelBufferGetWidth(raw)
            let rawHeight = CVPixelBufferGetHeight(raw)
            let rawFormat = CVPixelBufferGetPixelFormatType(raw)
            let plan = configuration.framing.plan(rawWidth: rawWidth, rawHeight: rawHeight)
            // The DNG's levels describe the DNG's samples (12-bit on iPhones); the buffer can be at 14 bits.
            let bufferLevels = BayerLevels.resolve(declaredBlack: metadata.meanBlackLevel,
                                                   declaredWhite: metadata.whiteLevel,
                                                   bufferBits: BayerLevels.bufferBits(pixelFormat: rawFormat),
                                                   statistics: statistics)
            guard let developed = metadata.developParameters(target: configuration.encoding,
                                                             sceneKelvin: configuration.sceneKelvin,
                                                             pixelFormat: rawFormat,
                                                             levels: bufferLevels,
                                                             halfResolution: plan.halfResolution,
                                                             crop: plan.crop) else {
                fail(CaptureError("Sensor RAW failed", "This camera's RAW layout is not supported."))
                return
            }
            if configuration.cinemaDNGDirectory == nil {
                let format = FrameRenderer.outputPixelFormat(for: configuration.chroma)
                guard let pool = renderer.makeOutputPool(width: plan.width, height: plan.height, pixelFormat: format),
                      let recorder = makeRecorder?(plan) else {
                    fail(CaptureError("Sensor RAW failed", "The movie file could not be created."))
                    return
                }
                self.pool = pool
                self.recorder = recorder
            }
            parameters = developed
            levels = bufferLevels
        }
        // Lower the clipping ceiling as soon as a frame shows the sensor clipping below the white level. It only
        // ever moves down, so clipped highlights keep one rendering for the rest of the take.
        if let statistics, let levels, let ceiling = levels.saturation(for: statistics),
           let current = parameters?.saturation, Float(ceiling) < current {
            parameters?.saturation = Float(ceiling)
        }
        guard let parameters else { return }

        // Put the frame on the constant-frame-rate grid. A slot the sensor missed stays empty.
        lock.lock()
        if !firstTime.isValid { firstTime = time }
        let origin = firstTime
        lock.unlock()
        let elapsed = CMTimeSubtract(time, origin).seconds
        let slot = Int((elapsed / frameDuration.seconds).rounded())
        guard slot > lastSlot else {
            lock.lock()
            dropped += 1
            lock.unlock()
            return
        }
        lastSlot = slot
        let presentation = CMTimeAdd(origin, CMTimeMultiply(frameDuration, multiplier: Int32(slot)))

        if let directory = configuration.cinemaDNGDirectory {
            // CinemaDNG: keep the Bayer data untouched; develop only for the monitor.
            _ = renderer.renderRAWFrame(raw, parameters: parameters, into: nil)
            guard let data = dngData ?? photo.fileDataRepresentation() else {
                lock.lock()
                dropped += 1
                lock.unlock()
                return
            }
            lock.lock()
            let busy = pendingWrites >= maxPendingWrites
            if busy { dropped += 1 } else { pendingWrites += 1 }
            lock.unlock()
            guard !busy else { return }
            frameIndex += 1
            let name = String(format: "%@_%06d.dng", configuration.baseName, frameIndex)
            let url = directory.appendingPathComponent(name)
            ioQueue.async { [weak self] in
                guard let self else { return }
                var written = true
                do {
                    try data.write(to: url)
                } catch {
                    written = false
                }
                self.lock.lock()
                self.pendingWrites -= 1
                if written {
                    self.frames += 1
                    self.lastTime = presentation
                } else {
                    self.dropped += 1
                }
                self.lock.unlock()
                if !written {
                    self.fail(CaptureError("Storage problem", "A CinemaDNG frame could not be written. Check free space."))
                }
            }
            return
        }

        guard let pool, let recorder else { return }
        guard let output = renderer.renderRAWFrame(raw, parameters: parameters, into: pool) else {
            lock.lock()
            dropped += 1
            lock.unlock()
            return
        }
        PixelBufferTags.applyRec709(to: output)
        recorder.appendVideo(pixelBuffer: output, time: presentation)
        lock.lock()
        frames += 1
        lastTime = presentation
        lock.unlock()
    }
}

// MARK: - Pixel buffer access for BayerLevels

extension BayerLevels {
    /// Significant bits a Bayer pixel format promises, nil if unknown.
    static func bufferBits(pixelFormat: OSType) -> Int? {
        switch pixelFormat {
        case kCVPixelFormatType_14Bayer_RGGB, kCVPixelFormatType_14Bayer_GRBG,
             kCVPixelFormatType_14Bayer_GBRG, kCVPixelFormatType_14Bayer_BGGR:
            return 14
        default:
            return nil
        }
    }

    /// Sparse statistics of a 16-bit single-plane Bayer pixel buffer.
    static func statistics(of buffer: CVPixelBuffer) -> Statistics? {
        guard !CVPixelBufferIsPlanar(buffer),
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        return statistics(samples: UnsafeRawPointer(base),
                          width: CVPixelBufferGetWidth(buffer),
                          height: CVPixelBufferGetHeight(buffer),
                          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
    }
}
