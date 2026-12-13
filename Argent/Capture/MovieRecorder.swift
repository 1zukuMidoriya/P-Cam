import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// Writes one QuickTime movie: video (camera sample buffers or rendered pixel buffers), optional audio
/// and an optional timecode track. Video and audio may be appended from different queues.
final class MovieRecorder: @unchecked Sendable {
    struct VideoSettings {
        var width: Int
        var height: Int
        var frameRate: Double
        /// Complete `AVAssetWriterInput` output settings.
        var outputSettings: [String: Any]
        /// Rotation applied on playback.
        var transform: CGAffineTransform
        var mediaTimeScale: CMTimeScale
    }

    struct TimecodeSettings {
        var startFrame: Int
        var frameQuanta: Int
        var frameDuration: CMTime
    }

    struct Summary {
        var url: URL
        var duration: Double
        var frames: Int
        var droppedFrames: Int
    }

    private enum State {
        case idle, recording, finishing, finished, failed
    }

    let url: URL
    private let video: VideoSettings
    private let audioSettings: [String: Any]?
    private let timecode: TimecodeSettings?
    private let metadata: [AVMetadataItem]
    private let frameDuration: CMTime

    private let lock = NSLock()
    private var state = State.idle
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var timecodeInput: AVAssetWriterInput?
    private var timecodeFormat: CMTimeCodeFormatDescription?
    private var sessionStarted = false
    private var startTime = CMTime.invalid
    private var lastVideoTime = CMTime.invalid
    private var frames = 0
    private var dropped = 0
    private var failure: Error?
    private var cachedFormat: CMVideoFormatDescription?

    /// Called once, on an arbitrary queue, if the writer fails while recording.
    var onFailure: ((Error) -> Void)?

    init(url: URL,
         video: VideoSettings,
         audioSettings: [String: Any]?,
         timecode: TimecodeSettings?,
         metadata: [AVMetadataItem]) {
        self.url = url
        self.video = video
        self.audioSettings = audioSettings
        self.timecode = timecode
        self.metadata = metadata
        self.frameDuration = FrameRates.duration(for: video.frameRate)
    }

    // MARK: Settings helpers

    /// Colour tags for frames the app renders itself (display-referred Rec.709 or a log signal carried in
    /// a Rec.709 container, as third-party log footage conventionally is).
    static let rec709ColorProperties: [String: Any] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
    ]

    /// Output settings for a processed codec. `colorProperties` nil lets the pixel buffers' own tags through
    /// (Apple Log, HLG and Rec.709 straight from the camera).
    static func outputSettings(codec: VideoCodec,
                               width: Int,
                               height: Int,
                               frameRate: Double,
                               tenBit: Bool,
                               colorProperties: [String: Any]?) -> [String: Any]? {
        guard let avCodec = codec.avCodec, !codec.isRAW else { return nil }
        var settings: [String: Any] = [
            AVVideoCodecKey: avCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        if let colorProperties {
            settings[AVVideoColorPropertiesKey] = colorProperties
        }
        if codec == .hevc {
            let profile = tenBit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: CodecSupport.hevcBitsPerSecond(width: width, height: height,
                                                                        frameRate: frameRate),
                AVVideoProfileLevelKey: profile as String,
                AVVideoExpectedSourceFrameRateKey: Int(frameRate.rounded()),
                AVVideoMaxKeyFrameIntervalDurationKey: 1.0
            ] as [String: Any]
        }
        return settings
    }

    /// Media time scale in which frame durations at `frameRate` are whole numbers.
    static func mediaTimeScale(for frameRate: Double) -> CMTimeScale {
        let d = FrameRates.duration(for: frameRate)
        return d.value == 1 ? d.timescale * 1000 : d.timescale
    }

    // MARK: Lifecycle

    /// Creates the file and gets ready for the first frame.
    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard state == .idle else { return }

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = false
        writer.metadata = metadata

        guard writer.canApply(outputSettings: video.outputSettings, forMediaType: .video) else {
            throw CaptureError("Can't record this format",
                               "This iPhone can't encode the selected codec at \(video.width)×\(video.height).")
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: video.outputSettings)
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = video.transform
        videoInput.mediaTimeScale = video.mediaTimeScale
        guard writer.canAdd(videoInput) else {
            throw CaptureError("Can't record this format", "The movie file rejected the video track.")
        }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if let audioSettings, writer.canApply(outputSettings: audioSettings, forMediaType: .audio) {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        var timecodeInput: AVAssetWriterInput?
        if let timecode {
            var format: CMTimeCodeFormatDescription?
            let status = CMTimeCodeFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                                           timeCodeFormatType: kCMTimeCodeFormatType_TimeCode32,
                                                           frameDuration: timecode.frameDuration,
                                                           frameQuanta: UInt32(max(timecode.frameQuanta, 1)),
                                                           flags: kCMTimeCodeFlag_24HourMax,
                                                           extensions: nil,
                                                           formatDescriptionOut: &format)
            if status == noErr, let format {
                let input = AVAssetWriterInput(mediaType: .timecode, outputSettings: nil, sourceFormatHint: format)
                input.expectsMediaDataInRealTime = true
                if writer.canAdd(input) {
                    writer.add(input)
                    let association = AVAssetTrack.AssociationType.timecode.rawValue
                    if videoInput.canAddTrackAssociation(withTrackOf: input, type: association) {
                        videoInput.addTrackAssociation(withTrackOf: input, type: association)
                    }
                    timecodeInput = input
                    timecodeFormat = format
                }
            }
        }

        guard writer.startWriting() else {
            throw writer.error ?? CaptureError("Can't start recording", "The movie file could not be created.")
        }

        self.writer = writer
        self.videoInput = videoInput
        self.audioInput = audioInput
        self.timecodeInput = timecodeInput
        state = .recording
    }

    /// Appends a camera frame as delivered by the capture output.
    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        var failed: Error?
        lock.lock()
        if state == .recording, let writer, let videoInput, time.isValid {
            if !sessionStarted {
                writer.startSession(atSourceTime: time)
                sessionStarted = true
                startTime = time
            }
            if lastVideoTime.isValid, time <= lastVideoTime {
                dropped += 1
            } else if !videoInput.isReadyForMoreMediaData {
                dropped += 1
            } else if videoInput.append(sampleBuffer) {
                lastVideoTime = time
                frames += 1
            } else {
                failed = markFailed(writer.error)
            }
        }
        lock.unlock()
        if let failed { onFailure?(failed) }
    }

    /// Appends a frame the app rendered itself.
    func appendVideo(pixelBuffer: CVPixelBuffer, time: CMTime) {
        guard time.isValid else { return }
        var failed: Error?
        lock.lock()
        if state == .recording, let writer, let videoInput {
            if cachedFormat == nil || !CMVideoFormatDescriptionMatchesImageBuffer(cachedFormat!, imageBuffer: pixelBuffer) {
                var format: CMVideoFormatDescription?
                CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                             imageBuffer: pixelBuffer,
                                                             formatDescriptionOut: &format)
                cachedFormat = format
            }
            if let format = cachedFormat {
                var timing = CMSampleTimingInfo(duration: frameDuration,
                                                presentationTimeStamp: time,
                                                decodeTimeStamp: .invalid)
                var sample: CMSampleBuffer?
                let status = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                                      imageBuffer: pixelBuffer,
                                                                      formatDescription: format,
                                                                      sampleTiming: &timing,
                                                                      sampleBufferOut: &sample)
                if status == noErr, let sample {
                    if !sessionStarted {
                        writer.startSession(atSourceTime: time)
                        sessionStarted = true
                        startTime = time
                    }
                    if lastVideoTime.isValid, time <= lastVideoTime {
                        dropped += 1
                    } else if !videoInput.isReadyForMoreMediaData {
                        dropped += 1
                    } else if videoInput.append(sample) {
                        lastVideoTime = time
                        frames += 1
                    } else {
                        failed = markFailed(writer.error)
                    }
                } else {
                    dropped += 1
                }
            } else {
                dropped += 1
            }
        }
        lock.unlock()
        if let failed { onFailure?(failed) }
    }

    /// True once the first video frame has started the file, which is when sound can be written.
    var isAcceptingAudio: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state == .recording && sessionStarted
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        var failed: Error?
        lock.lock()
        if state == .recording, sessionStarted, let writer, let audioInput {
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if time.isValid, time >= startTime, audioInput.isReadyForMoreMediaData {
                if !audioInput.append(sampleBuffer) {
                    failed = markFailed(writer.error)
                }
            }
        }
        lock.unlock()
        if let failed { onFailure?(failed) }
    }

    /// Call with the lock held.
    private func markFailed(_ error: Error?) -> Error {
        let resolved = error ?? CaptureError("Recording failed", "The movie file could not be written.")
        state = .failed
        failure = resolved
        return resolved
    }

    /// Frames written, frames skipped and the recorded duration so far.
    var progress: (duration: Double, frames: Int, dropped: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (currentDuration().seconds, frames, dropped)
    }

    /// Counts a frame the camera dropped before it reached the recorder.
    func noteDroppedFrame() {
        lock.lock()
        if state == .recording, sessionStarted { dropped += 1 }
        lock.unlock()
    }

    /// Call with the lock held.
    private func currentDuration() -> CMTime {
        guard sessionStarted, startTime.isValid, lastVideoTime.isValid else { return .zero }
        return CMTimeAdd(CMTimeSubtract(lastVideoTime, startTime), frameDuration)
    }

    private func makeTimecodeSample(frame: Int, time: CMTime, duration: CMTime,
                                    format: CMTimeCodeFormatDescription) -> CMSampleBuffer? {
        var frameNumber = Int32(truncatingIfNeeded: frame).bigEndian
        var block: CMBlockBuffer?
        let size = MemoryLayout<Int32>.size
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
                                                        memoryBlock: nil,
                                                        blockLength: size,
                                                        blockAllocator: kCFAllocatorDefault,
                                                        customBlockSource: nil,
                                                        offsetToData: 0,
                                                        dataLength: size,
                                                        flags: kCMBlockBufferAssureMemoryNowFlag,
                                                        blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { return nil }
        status = CMBlockBufferReplaceDataBytes(with: &frameNumber, blockBuffer: block,
                                               offsetIntoDestination: 0, dataLength: size)
        guard status == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sampleSize = size
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreate(allocator: kCFAllocatorDefault,
                                      dataBuffer: block,
                                      dataReady: true,
                                      makeDataReadyCallback: nil,
                                      refcon: nil,
                                      formatDescription: format,
                                      sampleCount: 1,
                                      sampleTimingEntryCount: 1,
                                      sampleTimingArray: &timing,
                                      sampleSizeEntryCount: 1,
                                      sampleSizeArray: &sampleSize,
                                      sampleBufferOut: &sample)
        return status == noErr ? sample : nil
    }

    /// Finishes the file. The completion runs on an arbitrary queue.
    func finish(completion: @escaping (Result<Summary, Error>) -> Void) {
        lock.lock()
        guard let writer, state == .recording || state == .failed else {
            let error = failure ?? CaptureError("Nothing recorded", "The recording had not started.")
            lock.unlock()
            completion(.failure(error))
            return
        }
        if state == .failed || !sessionStarted || frames == 0 {
            let error = failure ?? CaptureError("Nothing recorded", "No frames reached the file.")
            state = .failed
            let url = self.url
            lock.unlock()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            completion(.failure(error))
            return
        }

        state = .finishing
        let duration = currentDuration()
        let endTime = CMTimeAdd(startTime, duration)
        if let timecode, let timecodeInput, let timecodeFormat, timecodeInput.isReadyForMoreMediaData,
           let sample = makeTimecodeSample(frame: timecode.startFrame, time: startTime,
                                           duration: duration, format: timecodeFormat) {
            _ = timecodeInput.append(sample)
        }
        videoInput?.markAsFinished()
        audioInput?.markAsFinished()
        timecodeInput?.markAsFinished()
        writer.endSession(atSourceTime: endTime)
        let summary = Summary(url: url, duration: duration.seconds, frames: frames, droppedFrames: dropped)
        lock.unlock()

        // Strong capture: once the caller has detached the recorder nothing else keeps it alive, and the
        // completion must still run. The writer releases this block after calling it, so there is no lasting cycle.
        writer.finishWriting {
            self.lock.lock()
            let succeeded = writer.status == .completed
            self.state = succeeded ? .finished : .failed
            let error = writer.error
            self.lock.unlock()
            if succeeded {
                completion(.success(summary))
            } else {
                completion(.failure(error ?? CaptureError("Recording failed", "The movie file could not be finished.")))
            }
        }
    }
}

/// Writes microphone audio on its own (next to a CinemaDNG sequence).
final class AudioRecorder: @unchecked Sendable {
    private let url: URL
    private let settings: [String: Any]
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var sessionStarted = false
    private var finished = false
    /// Audio that arrived before the first picture frame's time was known (it is only known once that frame has
    /// been captured and processed, a few hundred milliseconds in).
    private var pending: [CMSampleBuffer] = []
    private let maxPending = 256

    init(url: URL, settings: [String: Any]) {
        self.url = url
        self.settings = settings
    }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .wav)
        guard writer.canApply(outputSettings: settings, forMediaType: .audio) else {
            throw CaptureError("Can't record audio", "The audio format is not supported.")
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            throw CaptureError("Can't record audio", "The audio file rejected the track.")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? CaptureError("Can't record audio", "The audio file could not be created.")
        }
        self.writer = writer
        self.input = input
    }

    /// Audio earlier than `notBefore` is skipped so the file starts with the first picture frame.
    func append(_ sampleBuffer: CMSampleBuffer, notBefore: CMTime) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let writer, let input, writer.status == .writing else { return }
        guard notBefore.isValid else {
            // A WAV has no timestamps: dropping this audio would make the file start late against the frames.
            if pending.count >= maxPending { pending.removeFirst() }
            pending.append(sampleBuffer)
            return
        }
        if !pending.isEmpty {
            let held = pending
            pending.removeAll()
            for buffer in held {
                write(buffer, notBefore: notBefore, writer: writer, input: input)
            }
        }
        write(sampleBuffer, notBefore: notBefore, writer: writer, input: input)
    }

    /// Call with the lock held.
    private func write(_ sampleBuffer: CMSampleBuffer, notBefore: CMTime, writer: AVAssetWriter, input: AVAssetWriterInput) {
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard time.isValid, time >= notBefore else { return }
        if !sessionStarted {
            writer.startSession(atSourceTime: time)
            sessionStarted = true
        }
        if input.isReadyForMoreMediaData {
            _ = input.append(sampleBuffer)
        }
    }

    func finish(completion: @escaping () -> Void) {
        lock.lock()
        guard !finished, let writer else {
            lock.unlock()
            completion()
            return
        }
        finished = true
        pending.removeAll()
        let started = sessionStarted
        let url = self.url
        input?.markAsFinished()
        lock.unlock()
        if started, writer.status == .writing {
            writer.finishWriting { completion() }
        } else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            completion()
        }
    }
}
