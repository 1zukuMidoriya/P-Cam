import Foundation
import CoreGraphics
import CoreImage
import ImageIO

/// Writes a developed image as HEIF, JPEG, JPEG XL or TIFF, with the capture's metadata.
enum ImageEncoder {
    private static let jpegXLType = "public.jpeg-xl"

    /// True when this system's ImageIO can write JPEG XL.
    static let canEncodeJPEGXL: Bool = {
        let identifiers = (CGImageDestinationCopyTypeIdentifiers() as NSArray) as? [String] ?? []
        return identifiers.contains(jpegXLType)
    }()

    /// The bit depth actually written for a request (the nearest depth the container supports).
    static func effectiveBitDepth(_ requested: Int, for format: PhotoProcessedFormat) -> Int {
        let depths = format.bitDepths
        if depths.contains(requested) { return requested }
        return depths.filter { $0 <= requested }.max() ?? depths.min() ?? 8
    }

    static func typeIdentifier(for format: PhotoProcessedFormat) -> String {
        switch format {
        case .none: return "public.data"
        case .heif: return "public.heic"
        case .jpeg: return "public.jpeg"
        case .jpegXL: return jpegXLType
        case .tiff: return "public.tiff"
        }
    }

    /// Encodes a developed image. `properties` is the capture's ImageIO metadata; its orientation says how
    /// the pixels of `image` have to be turned to be upright. HEIF and JPEG keep that orientation as
    /// metadata; TIFF and JPEG XL, whose orientation tags are not honoured everywhere, get upright pixels.
    static func encode(_ image: CIImage, format: PhotoProcessedFormat, bitDepth: Int, quality: Double,
                       properties: [String: Any], context: CIContext) throws -> PhotoFile {
        guard format != .none else {
            throw CaptureError("Nothing to encode", "No processed image format is selected.")
        }
        guard !image.extent.isInfinite, !image.extent.isEmpty else {
            throw CaptureError("Encoding failed", "The developed image has no pixels.")
        }
        if format == .jpegXL && !canEncodeJPEGXL {
            throw CaptureError("JPEG XL unavailable", "This version of iOS cannot write JPEG XL files.")
        }

        let source = atOrigin(image)
        let depth = effectiveBitDepth(bitDepth, for: format)
        let lossyQuality = min(max(quality, 0.05), 1.0)
        let orientation = orientationValue(in: properties)
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

        let data: Data
        switch format {
        case .heif, .jpeg:
            let tagged = sanitized(properties, pixelSize: source.extent.size, orientation: orientation)
            var encoded = try compressed(source, format: format, depth: depth, quality: lossyQuality,
                                         properties: tagged, colorSpace: colorSpace, context: context)
            if !carriesMetadata(encoded, expected: tagged, orientation: orientation) {
                if let rewritten = rewritingMetadata(of: encoded, properties: tagged, orientation: orientation,
                                                     allowReencode: depth <= 8) {
                    encoded = rewritten
                }
            }
            if orientation != 1 && storedOrientation(in: encoded) != orientation {
                // The orientation tag did not survive: turn the pixels instead so the photo is upright.
                let turned = upright(source, orientation: orientation)
                let plain = sanitized(properties, pixelSize: turned.extent.size, orientation: 1)
                encoded = try compressed(turned, format: format, depth: depth, quality: lossyQuality,
                                         properties: plain, colorSpace: colorSpace, context: context)
            }
            data = encoded

        case .tiff, .jpegXL:
            let turned = upright(source, orientation: orientation)
            let plain = sanitized(properties, pixelSize: turned.extent.size, orientation: 1)
            data = try bitmapFile(turned, format: format, depth: depth, quality: lossyQuality,
                                  properties: plain, colorSpace: colorSpace, context: context)

        case .none:
            throw CaptureError("Nothing to encode", "No processed image format is selected.")
        }

        return PhotoFile(data: data,
                         fileExtension: format.fileExtension,
                         uniformTypeIdentifier: typeIdentifier(for: format),
                         isRAW: false)
    }

    // MARK: Encoders

    /// HEIF and JPEG straight from Core Image, which also writes the image's properties as metadata.
    private static func compressed(_ image: CIImage, format: PhotoProcessedFormat, depth: Int, quality: Double,
                                   properties: [String: Any], colorSpace: CGColorSpace,
                                   context: CIContext) throws -> Data {
        let tagged = image.settingProperties(properties)
        let qualityKey = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        let options: [CIImageRepresentationOption: Any] = [qualityKey: quality]

        if format == .jpeg {
            guard let data = context.jpegRepresentation(of: tagged, colorSpace: colorSpace, options: options) else {
                throw CaptureError("Encoding failed", "The JPEG could not be written.")
            }
            return data
        }
        if depth > 8, let data = try? context.heif10Representation(of: tagged, colorSpace: colorSpace, options: options) {
            return data
        }
        guard let data = context.heifRepresentation(of: tagged, format: .RGBA8, colorSpace: colorSpace, options: options) else {
            throw CaptureError("Encoding failed", "The HEIF could not be written.")
        }
        return data
    }

    /// TIFF and JPEG XL through ImageIO, from an 8- or 16-bit bitmap.
    private static func bitmapFile(_ image: CIImage, format: PhotoProcessedFormat, depth: Int, quality: Double,
                                   properties: [String: Any], colorSpace: CGColorSpace,
                                   context: CIContext) throws -> Data {
        let pixelFormat: CIFormat = depth > 8 ? .RGBA16 : .RGBA8
        guard let rendered = context.createCGImage(image, from: image.extent, format: pixelFormat,
                                                   colorSpace: colorSpace, deferred: false) else {
            throw CaptureError("Encoding failed", "The image could not be rendered.")
        }
        let bitmap = withoutAlpha(rendered)

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData,
                                                                 typeIdentifier(for: format) as CFString, 1, nil) else {
            throw CaptureError("\(format.label) unavailable", "This iPhone cannot write \(format.label) files.")
        }
        var options = properties
        if format == .tiff {
            var tiff = options[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            tiff[kCGImagePropertyTIFFCompression as String] = 5 // LZW
            options[kCGImagePropertyTIFFDictionary as String] = tiff
        } else {
            options[kCGImageDestinationLossyCompressionQuality as String] = quality
        }
        CGImageDestinationAddImage(destination, bitmap, options as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length > 0 else {
            throw CaptureError("Encoding failed", "The \(format.label) file could not be written.")
        }
        return output as Data
    }

    /// The same pixels declared opaque, so no alpha channel is stored. Photos are fully opaque, which
    /// makes premultiplied and plain values identical; nothing is copied.
    private static func withoutAlpha(_ image: CGImage) -> CGImage {
        guard image.alphaInfo == .premultipliedLast || image.alphaInfo == .last,
              let provider = image.dataProvider,
              let space = image.colorSpace else { return image }
        let alphaMask: UInt32 = 0x1F
        let info = CGBitmapInfo(rawValue: (image.bitmapInfo.rawValue & ~alphaMask) | CGImageAlphaInfo.noneSkipLast.rawValue)
        return CGImage(width: image.width, height: image.height,
                       bitsPerComponent: image.bitsPerComponent, bitsPerPixel: image.bitsPerPixel,
                       bytesPerRow: image.bytesPerRow, space: space, bitmapInfo: info,
                       provider: provider, decode: nil, shouldInterpolate: false,
                       intent: image.renderingIntent) ?? image
    }

    // MARK: Geometry

    private static func atOrigin(_ image: CIImage) -> CIImage {
        let origin = image.extent.origin
        if origin == .zero { return image }
        return image.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
    }

    /// Turns pixels stored with an EXIF orientation into an upright image.
    private static func upright(_ image: CIImage, orientation: Int) -> CIImage {
        guard orientation != 1, let exif = CGImagePropertyOrientation(rawValue: UInt32(orientation)) else { return image }
        return atOrigin(image.oriented(exif))
    }

    // MARK: Metadata

    /// EXIF orientation (1…8) stored in an ImageIO property dictionary; 1 when absent or invalid.
    static func orientationValue(in properties: [String: Any]) -> Int {
        var value = (properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
        if value == nil, let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            value = (tiff[kCGImagePropertyTIFFOrientation as String] as? NSNumber)?.intValue
        }
        guard let orientation = value, (1...8).contains(orientation) else { return 1 }
        return orientation
    }

    /// Keeps the capture metadata that is still true for a developed image and drops the rest
    /// (pixel layout, colour profile, maker notes and DNG tags of the source file).
    static func sanitized(_ properties: [String: Any], pixelSize: CGSize, orientation: Int) -> [String: Any] {
        var result: [String: Any] = [:]
        let passthrough: [CFString] = [kCGImagePropertyGPSDictionary, kCGImagePropertyExifAuxDictionary,
                                       kCGImagePropertyIPTCDictionary]
        for key in passthrough {
            if let value = properties[key as String] { result[key as String] = value }
        }

        var exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension as String] = Int(pixelSize.width.rounded())
        exif[kCGImagePropertyExifPixelYDimension as String] = Int(pixelSize.height.rounded())
        exif.removeValue(forKey: kCGImagePropertyExifColorSpace as String)
        result[kCGImagePropertyExifDictionary as String] = exif

        var tiff: [String: Any] = [:]
        if let original = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            let kept: [CFString] = [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime,
                                    kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright,
                                    kCGImagePropertyTIFFHostComputer, kCGImagePropertyTIFFImageDescription]
            for key in kept {
                if let value = original[key as String] { tiff[key as String] = value }
            }
        }
        tiff[kCGImagePropertyTIFFSoftware as String] = "Argent"
        tiff[kCGImagePropertyTIFFOrientation as String] = orientation
        result[kCGImagePropertyTIFFDictionary as String] = tiff

        result[kCGImagePropertyOrientation as String] = orientation
        return result
    }

    private static func storedProperties(in data: Data) -> [String: Any]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
    }

    private static func storedOrientation(in data: Data) -> Int {
        guard let stored = storedProperties(in: data) else { return 1 }
        return orientationValue(in: stored)
    }

    /// True when the encoded file already carries the orientation and the exposure data we asked for.
    private static func carriesMetadata(_ data: Data, expected: [String: Any], orientation: Int) -> Bool {
        guard let stored = storedProperties(in: data) else { return false }
        if orientationValue(in: stored) != orientation { return false }
        guard let wanted = expected[kCGImagePropertyExifDictionary as String] as? [String: Any] else { return true }
        let probes: [CFString] = [kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifExposureTime]
        let storedExif = stored[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        for key in probes where wanted[key as String] != nil {
            if storedExif[key as String] == nil { return false }
        }
        return true
    }

    /// Adds metadata to an already encoded HEIF or JPEG. First a container-level rewrite that leaves the
    /// compressed image untouched; if ImageIO cannot do that for this file and `allowReencode` is set,
    /// the image is re-added with the properties attached.
    private static func rewritingMetadata(of data: Data, properties: [String: Any], orientation: Int,
                                          allowReencode: Bool) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) else { return nil }

        let metadata = CGImageMetadataCreateMutable()
        let dictionaries: [CFString] = [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary,
                                        kCGImagePropertyGPSDictionary]
        for dictionaryKey in dictionaries {
            guard let values = properties[dictionaryKey as String] as? [String: Any] else { continue }
            for (key, value) in values {
                _ = CGImageMetadataSetValueMatchingImageProperty(metadata, dictionaryKey, key as CFString, value as AnyObject)
            }
        }

        let lossless = NSMutableData()
        if let destination = CGImageDestinationCreateWithData(lossless as CFMutableData, type, 1, nil) {
            let options: [String: Any] = [
                kCGImageDestinationMetadata as String: metadata,
                kCGImageDestinationMergeMetadata as String: true,
                kCGImageDestinationOrientation as String: orientation
            ]
            var error: Unmanaged<CFError>?
            let copied = CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error)
            error?.release()
            if copied && lossless.length > 0 { return lossless as Data }
        }

        guard allowReencode else { return nil }
        let readded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(readded as CFMutableData, type, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination), readded.length > 0 else { return nil }
        return readded as Data
    }
}
