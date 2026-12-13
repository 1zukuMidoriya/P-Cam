import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox

/// Asks VideoToolbox which encoders this device really has, so the codec list never offers
/// something the phone cannot write.
enum CodecSupport {
    private static let lock = NSLock()
    private static var cache: [String: Bool] = [:]

    private static func codecType(for codec: VideoCodec) -> CMVideoCodecType? {
        switch codec {
        case .hevc: return kCMVideoCodecType_HEVC
        case .proRes422Proxy: return kCMVideoCodecType_AppleProRes422Proxy
        case .proRes422LT: return kCMVideoCodecType_AppleProRes422LT
        case .proRes422: return kCMVideoCodecType_AppleProRes422
        case .proRes422HQ: return kCMVideoCodecType_AppleProRes422HQ
        case .proRes4444: return kCMVideoCodecType_AppleProRes4444
        case .proRes4444XQ: return kCMVideoCodecType_AppleProRes4444XQ
        case .proResRAW, .proResRAWHQ, .cinemaDNG: return nil
        }
    }

    /// True when an encoder for `codec` can be created at this frame size.
    static func canEncode(_ codec: VideoCodec, width: Int, height: Int) -> Bool {
        guard let type = codecType(for: codec), width > 0, height > 0 else { return false }
        let key = "\(codec.rawValue)-\(width)x\(height)"
        lock.lock()
        if let known = cache[key] {
            lock.unlock()
            return known
        }
        lock.unlock()

        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault,
                                                width: Int32(width),
                                                height: Int32(height),
                                                codecType: type,
                                                encoderSpecification: nil,
                                                imageBufferAttributes: nil,
                                                compressedDataAllocator: nil,
                                                outputCallback: nil,
                                                refcon: nil,
                                                compressionSessionOut: &session)
        if let session {
            VTCompressionSessionInvalidate(session)
        }
        let available = status == noErr && session != nil
        lock.lock()
        cache[key] = available
        lock.unlock()
        return available
    }

    /// Processed (non-RAW) codecs this device can write at the given size, in menu order.
    static func processedCodecs(width: Int, height: Int) -> [VideoCodec] {
        let candidates: [VideoCodec] = [.hevc, .proRes422Proxy, .proRes422LT, .proRes422, .proRes422HQ,
                                        .proRes4444, .proRes4444XQ]
        return candidates.filter { canEncode($0, width: width, height: height) }
    }

    /// Target bit rate for HEVC, scaled from 4K30 by pixel count and frame rate.
    static func hevcBitsPerSecond(width: Int, height: Int, frameRate: Double) -> Int {
        let pixels = Double(width * height) / (3840.0 * 2160.0)
        let rate = max(frameRate, 1) / 30.0
        // Frame-rate scaling is sub-linear: neighbouring frames get more alike as the rate rises.
        let mbps = VideoCodec.hevc.megabitsPerSecondAt4K30 * pixels * pow(rate, 0.75)
        return Int(max(mbps, 6) * 1_000_000)
    }

    /// Approximate megabits per second a codec produces at this size and rate (for remaining-time estimates).
    static func megabitsPerSecond(_ codec: VideoCodec, width: Int, height: Int, frameRate: Double) -> Double {
        if codec == .hevc {
            return Double(hevcBitsPerSecond(width: width, height: height, frameRate: frameRate)) / 1_000_000
        }
        let pixels = Double(width * height) / (3840.0 * 2160.0)
        return codec.megabitsPerSecondAt4K30 * pixels * max(frameRate, 1) / 30.0
    }
}
