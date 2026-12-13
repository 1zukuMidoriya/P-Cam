import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import Metal

/// Develops a captured RAW or processed photo into the final image: neutral RAW conversion, aspect crop,
/// film look, clarity, sharpening and grain, then encoding.
final class PhotoDeveloper {
    static let shared = PhotoDeveloper()

    /// What the image is developed from.
    enum Source {
        /// A Bayer or Apple ProRAW DNG.
        case raw(Data)
        /// A HEIF or JPEG from Apple's pipeline.
        case processed(Data)
    }

    /// Shared by every photo; Metal-backed, half-float, extended linear sRGB working space.
    let context: CIContext

    private let cubeLock = NSLock()
    private var cachedCube: (signature: String, dimension: Int, data: Data)?

    init() {
        var options: [CIContextOption: Any] = [
            .cacheIntermediates: false,
            .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue),
            .name: "ArgentPhoto"
        ]
        if let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) {
            options[.workingColorSpace] = linear
        }
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
    }

    /// Develops a captured image into the final processed file.
    /// `metadata` is the capture's ImageIO metadata (`AVCapturePhoto.metadata`); it wins over the
    /// metadata stored in the source file.
    func develop(_ source: Source, request: PhotoRequest, metadata: [String: Any]) throws -> PhotoFile {
        guard request.processed != .none else {
            throw CaptureError("Nothing to develop", "No processed image format is selected.")
        }
        return try autoreleasepool { () throws -> PhotoFile in
            var properties: [String: Any] = [:]
            var image: CIImage
            var sharpenedInRAW = false

            switch source {
            case .raw(let data):
                guard let filter = CIRAWFilter(imageData: data, identifierHint: "com.adobe.raw-image") else {
                    throw CaptureError("RAW could not be developed", "The RAW data from the camera could not be read.")
                }
                // Keep the sensor's pixel layout; the orientation travels as metadata.
                filter.orientation = .up
                if request.processing == .natural {
                    configureNatural(filter, look: request.look)
                    sharpenedInRAW = true
                }
                guard let output = filter.outputImage else {
                    throw CaptureError("RAW could not be developed", "The RAW converter produced no image.")
                }
                image = output
                for (key, value) in filter.properties {
                    if let name = key as? String { properties[name] = value }
                }

            case .processed(let data):
                guard let decoded = CIImage(data: data, options: [.applyOrientationProperty: false]) else {
                    throw CaptureError("Photo could not be developed", "The image from the camera could not be read.")
                }
                image = decoded
                properties = decoded.properties
            }

            for (key, value) in metadata {
                properties[key] = value
            }

            guard !image.extent.isInfinite, !image.extent.isEmpty else {
                throw CaptureError("Photo could not be developed", "The image from the camera has no pixels.")
            }

            image = cropped(image, to: request.aspect)
            image = applyingLook(request.look, to: image)
            if case .recipe(let recipe) = request.look {
                image = applyingFinish(of: recipe, to: image, sharpen: !sharpenedInRAW)
            }

            return try ImageEncoder.encode(image,
                                           format: request.processed,
                                           bitDepth: request.bitDepth,
                                           quality: request.quality,
                                           properties: properties,
                                           context: context)
        }
    }

    // MARK: RAW

    /// A plain single-exposure rendering: no local tone mapping, modest sharpening and noise reduction.
    private func configureNatural(_ filter: CIRAWFilter, look: Look) {
        var sharpness: Float = 0.30
        var luminanceNR: Float = 0.25
        var colorNR: Float = 0.60
        if case .recipe(let recipe) = look {
            sharpness += 0.07 * Float(recipe.sharpness)
            luminanceNR += 0.06 * Float(recipe.noiseReduction)
            colorNR += 0.08 * Float(recipe.noiseReduction)
        }
        if filter.isLocalToneMapSupported {
            filter.localToneMapAmount = 0
        }
        filter.isGamutMappingEnabled = true
        if filter.isSharpnessSupported {
            filter.sharpnessAmount = min(max(sharpness, 0), 1)
        }
        if filter.isLuminanceNoiseReductionSupported {
            filter.luminanceNoiseReductionAmount = min(max(luminanceNR, 0), 1)
        }
        if filter.isColorNoiseReductionSupported {
            filter.colorNoiseReductionAmount = min(max(colorNR, 0), 1)
        }
        if filter.isLensCorrectionSupported {
            filter.isLensCorrectionEnabled = true
        }
    }

    // MARK: Crop

    /// Centre crop to the chosen aspect. The pixels are still in sensor layout (orientation is metadata),
    /// so the ratio's long side follows the long side of the pixel grid: a 16:9 frame held upright is
    /// still 16:9 on the sensor.
    private func cropped(_ image: CIImage, to aspect: PhotoAspect) -> CIImage {
        let extent = image.extent
        let width = extent.width
        let height = extent.height
        guard width > 2, height > 2 else { return image }

        let target = CGFloat(width >= height ? aspect.ratio : 1.0 / aspect.ratio)
        let current = width / height
        if abs(current - target) / target < 0.004 { return image }

        var cropWidth = width
        var cropHeight = height
        if current > target {
            cropWidth = height * target
        } else {
            cropHeight = width / target
        }
        // Even dimensions keep every encoder happy.
        cropWidth = max(2, (cropWidth / 2).rounded(.down) * 2)
        cropHeight = max(2, (cropHeight / 2).rounded(.down) * 2)
        let x = extent.minX + ((width - cropWidth) / 2).rounded(.down)
        let y = extent.minY + ((height - cropHeight) / 2).rounded(.down)
        let rect = CGRect(x: x, y: y, width: cropWidth, height: cropHeight)
        return image.cropped(to: rect)
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    // MARK: Look

    /// Colour cube for a look, over sRGB-encoded values. Nil when the look changes nothing.
    private func cube(for look: Look) -> (dimension: Int, data: Data)? {
        let signature = look.lutSignature
        cubeLock.lock()
        let cached = cachedCube
        cubeLock.unlock()
        if let cached, cached.signature == signature {
            return (cached.dimension, cached.data)
        }
        guard let lut = ColorPipeline.displayLUT(signal: .rec709, look: look, gamma: .srgb, size: 33) else {
            return nil
        }
        let data = lut.rgbaFloats().withUnsafeBufferPointer { Data(buffer: $0) }
        cubeLock.lock()
        cachedCube = (signature, lut.size, data)
        cubeLock.unlock()
        return (lut.size, data)
    }

    private func applyingLook(_ look: Look, to image: CIImage) -> CIImage {
        guard let cube = cube(for: look),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return image }
        let extent = image.extent
        return image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": cube.dimension,
            "inputCubeData": cube.data,
            "inputColorSpace": sRGB
        ]).cropped(to: extent)
    }

    // MARK: Clarity, sharpness, grain

    /// The recipe's spatial settings, applied on display-encoded values so they act the way they look.
    private func applyingFinish(of recipe: FilmRecipe, to image: CIImage, sharpen: Bool) -> CIImage {
        let wantsSharpen = sharpen && recipe.sharpness != 0
        guard recipe.clarity != 0 || wantsSharpen || recipe.grainAmount > 0 else { return image }

        let extent = image.extent
        let shortSide = Double(min(extent.width, extent.height))
        let longSide = Double(max(extent.width, extent.height))
        // Sizes are tuned for a 12 MP frame and grow with resolution.
        let scale = max(1.0, longSide / 4032.0)

        var encoded = image.applyingFilter("CILinearToSRGBToneCurve", parameters: [:])

        if recipe.clarity > 0 {
            encoded = encoded.clampedToExtent()
                .applyingFilter("CIUnsharpMask", parameters: [
                    "inputRadius": max(8.0, shortSide * 0.012),
                    "inputIntensity": 0.08 * Double(recipe.clarity)
                ])
                .cropped(to: extent)
        } else if recipe.clarity < 0 {
            let soft = encoded.clampedToExtent()
                .applyingGaussianBlur(sigma: max(2.0, shortSide * 0.004))
                .cropped(to: extent)
            encoded = blend(encoded, with: soft, amount: 0.07 * Double(-recipe.clarity), extent: extent)
        }

        if wantsSharpen {
            if recipe.sharpness > 0 {
                encoded = encoded.clampedToExtent()
                    .applyingFilter("CISharpenLuminance", parameters: [
                        "inputSharpness": 0.10 * Double(recipe.sharpness),
                        "inputRadius": 1.69 * scale
                    ])
                    .cropped(to: extent)
            } else {
                let soft = encoded.clampedToExtent()
                    .applyingGaussianBlur(sigma: 0.9 * scale)
                    .cropped(to: extent)
                encoded = blend(encoded, with: soft, amount: 0.15 * Double(-recipe.sharpness), extent: extent)
            }
        }

        if recipe.grainAmount > 0, let grain = grainLayer(amount: recipe.grainAmount, size: recipe.grainScale * scale) {
            // Soft light leaves black and white alone and is strongest in the midtones, like film grain.
            encoded = grain.applyingFilter("CISoftLightBlendMode", parameters: [
                "inputBackgroundImage": encoded
            ]).cropped(to: extent)
        }

        return encoded.applyingFilter("CISRGBToneCurveToLinear", parameters: [:]).cropped(to: extent)
    }

    /// `amount` of `other` mixed into `image` (0 = image, 1 = other).
    private func blend(_ image: CIImage, with other: CIImage, amount: Double, extent: CGRect) -> CIImage {
        image.applyingFilter("CIDissolveTransition", parameters: [
            "inputTargetImage": other,
            "inputTime": min(max(amount, 0), 1)
        ]).cropped(to: extent)
    }

    /// Monochrome noise centred on mid grey, endless in every direction, different for every photo.
    private func grainLayer(amount: Double, size: Double) -> CIImage? {
        guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return nil }
        let offset = CGAffineTransform(translationX: CGFloat(Int.random(in: 0..<4096)),
                                       y: CGFloat(Int.random(in: 0..<4096)))
        let magnify = CGAffineTransform(scaleX: CGFloat(max(size, 1)), y: CGFloat(max(size, 1)))
        // The generator's alpha channel is random too. Compositing over opaque black keeps the colour
        // values exactly as they are and makes the layer opaque.
        let field = noise.transformed(by: offset.concatenating(magnify))
            .applyingGaussianBlur(sigma: 0.30 + 0.25 * max(size, 1))
            .composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0)))

        // One noise channel into all three, re-centred on 0.5 with the contrast set by the grain amount.
        let contrast = CGFloat(0.26 * min(max(amount, 0), 1))
        let row = CIVector(x: contrast, y: 0, z: 0, w: 0)
        let bias = (1 - contrast) / 2
        return field.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": row,
            "inputGVector": row,
            "inputBVector": row,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 1)
        ])
    }
}
