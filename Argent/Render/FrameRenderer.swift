import Foundation
import CoreGraphics
import CoreVideo
import Metal
import MetalKit
import QuartzCore

// MARK: - Pixel formats

/// Plane layout of the biplanar Y'CbCr formats the renderer and the scopes understand.
struct BiPlanarFormat {
    let bitDepth: Int
    let fullRange: Bool
    /// Luma samples per chroma sample.
    let subsamplingX: Int
    let subsamplingY: Int

    init?(pixelFormat: OSType) {
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            self.init(bitDepth: 8, fullRange: false, subsamplingX: 2, subsamplingY: 2)
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            self.init(bitDepth: 8, fullRange: true, subsamplingX: 2, subsamplingY: 2)
        case kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange:
            self.init(bitDepth: 8, fullRange: false, subsamplingX: 2, subsamplingY: 1)
        case kCVPixelFormatType_422YpCbCr8BiPlanarFullRange:
            self.init(bitDepth: 8, fullRange: true, subsamplingX: 2, subsamplingY: 1)
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            self.init(bitDepth: 10, fullRange: false, subsamplingX: 2, subsamplingY: 2)
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            self.init(bitDepth: 10, fullRange: true, subsamplingX: 2, subsamplingY: 2)
        case kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange:
            self.init(bitDepth: 10, fullRange: false, subsamplingX: 2, subsamplingY: 1)
        case kCVPixelFormatType_422YpCbCr10BiPlanarFullRange:
            self.init(bitDepth: 10, fullRange: true, subsamplingX: 2, subsamplingY: 1)
        case kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange:
            self.init(bitDepth: 10, fullRange: false, subsamplingX: 1, subsamplingY: 1)
        case kCVPixelFormatType_444YpCbCr10BiPlanarFullRange:
            self.init(bitDepth: 10, fullRange: true, subsamplingX: 1, subsamplingY: 1)
        default:
            return nil
        }
    }

    private init(bitDepth: Int, fullRange: Bool, subsamplingX: Int, subsamplingY: Int) {
        self.bitDepth = bitDepth
        self.fullRange = fullRange
        self.subsamplingX = subsamplingX
        self.subsamplingY = subsamplingY
    }

    var lumaPixelFormat: MTLPixelFormat { bitDepth == 8 ? .r8Unorm : .r16Unorm }
    var chromaPixelFormat: MTLPixelFormat { bitDepth == 8 ? .rg8Unorm : .rg16Unorm }

    /// Luma code value of black, in the format's own code units (8- or 10-bit).
    var lumaBlack: Float {
        if fullRange { return 0 }
        return bitDepth == 8 ? 16 : 64
    }

    /// Luma code span from black to white.
    var lumaSpan: Float {
        if fullRange { return bitDepth == 8 ? 255 : 1023 }
        return bitDepth == 8 ? 219 : 876
    }

    /// Code value of neutral chroma.
    var chromaCenter: Float { bitDepth == 8 ? 128 : 512 }

    /// Chroma code span for the range −0.5…0.5.
    var chromaSpan: Float {
        if fullRange { return bitDepth == 8 ? 255 : 1023 }
        return bitDepth == 8 ? 224 : 896
    }

    /// Multiplier that turns a normalised texture sample into a code value.
    /// 10-bit formats keep the code in the high bits of a 16-bit word (value << 6).
    var codesPerUnit: Float { bitDepth == 8 ? 255 : 65535.0 / 64.0 }

    /// (yOffset, yScale, cOffset, cScale): Y' = (sample − yOffset) × yScale, C = (sample − cOffset) × cScale.
    var sampleRange: SIMD4<Float> {
        let unit = codesPerUnit
        return SIMD4<Float>(lumaBlack / unit, unit / lumaSpan, chromaCenter / unit, unit / chromaSpan)
    }
}

// MARK: - Shader uniforms

/// Mirror of `ChainUniforms` in Shaders.metal. Only SIMD4 members so both layouts are identical.
private struct ChainUniforms {
    var srcRange = SIMD4<Float>(0, 1, 0.5, 1)
    var srcCoeffs = SIMD4<Float>(0.2126, 0.7152, 0.0722, 1)
    var dstCoeffs = SIMD4<Float>(0.2126, 0.7152, 0.0722, 0)
    var matRow0 = SIMD4<Float>(1, 0, 0, 0)
    var matRow1 = SIMD4<Float>(0, 1, 0, 0)
    var matRow2 = SIMD4<Float>(0, 0, 1, 0)
    var curveA = SIMD4<Float>(0, 0, 0, 0)
    var curveB = SIMD4<Float>(0, 0, 0, 0)
    var curveC = SIMD4<Float>(0, 0, 0, 0)
    var lutSizes = SIMD4<Float>(2, 2, 0, 0)
    var grain = SIMD4<Float>(0, 1, 0, 0)
    var tools = SIMD4<Float>(0.95, 0, 0.18, 0)
    var srcSize = SIMD4<Float>(1, 1, 1, 1)
    var crop = SIMD4<Float>(0, 0, 1, 1)
    var mode = SIMD4<Int32>(0, 0, 0, 0)
    var lutFlags = SIMD4<Int32>(0, 0, 0, 0)
    var toolFlags = SIMD4<Int32>(0, 0, 0, 0)
    var subsampling = SIMD4<Int32>(1, 1, 1, 1)
}

/// Mirror of `RawUniforms` in Shaders.metal.
private struct RawUniforms {
    var levels = SIMD4<Float>(0, 1, 1, 0)
    var whiteBalance = SIMD4<Float>(1, 1, 1, 0)
    var matRow0 = SIMD4<Float>(1, 0, 0, 0)
    var matRow1 = SIMD4<Float>(0, 1, 0, 0)
    var matRow2 = SIMD4<Float>(0, 0, 1, 0)
    var curveA = SIMD4<Float>(0, 0, 0, 0)
    var curveB = SIMD4<Float>(0, 0, 0, 0)
    var curveC = SIMD4<Float>(0, 0, 0, 0)
    var flags = SIMD4<Int32>(0, 0, 0, 0)
    var flags2 = SIMD4<Int32>(0, 0, 0, 0)
}

// MARK: - Helpers

/// Everything a frame needs from the shared state, captured under the lock.
private struct RenderSnapshot {
    var configuration: RenderConfiguration
    var tools: MonitorTools
    var bakeLUT: MTLTexture?
    var monitorLUT: MTLTexture?
    var seed: Int32
}

/// A Metal view of one pixel-buffer plane. `reference` must outlive every command buffer that uses `texture`.
private struct PlaneTexture {
    let reference: CVMetalTexture
    let texture: MTLTexture
}

/// Keeps textures and pixel buffers alive until a command buffer has finished with them.
private final class ResourceHolder: @unchecked Sendable {
    private let resources: [Any]

    init(_ resources: [Any]) {
        self.resources = resources
    }
}

/// Where the picture sits in the preview and how view positions map back to the sensor frame.
private struct PreviewGeometry {
    /// Shown picture in sensor-landscape pixels (after cropping, before de-squeeze).
    var pictureSize: CGSize
    /// Shown region of the source frame, normalised.
    var crop: CGRect
    /// Clockwise rotation applied for display: 0, 90, 180 or 270.
    var rotation: Int
    /// Horizontal mirroring applied after the rotation.
    var mirrored: Bool
    var desqueeze: CGFloat

    func pictureRect(in viewSize: CGSize) -> CGRect {
        let landscapeWidth = pictureSize.width * desqueeze
        let landscapeHeight = pictureSize.height
        let turned = rotation == 90 || rotation == 270
        let width = turned ? landscapeHeight : landscapeWidth
        let height = turned ? landscapeWidth : landscapeHeight
        guard width > 0, height > 0, viewSize.width > 0, viewSize.height > 0 else { return .zero }
        let scale = Swift.min(viewSize.width / width, viewSize.height / height)
        let fitted = CGSize(width: width * scale, height: height * scale)
        return CGRect(x: (viewSize.width - fitted.width) / 2,
                      y: (viewSize.height - fitted.height) / 2,
                      width: fitted.width,
                      height: fitted.height)
    }

    /// Normalised position inside the displayed picture (origin top-left) → normalised source-frame position.
    func sourcePoint(displayU: CGFloat, displayV: CGFloat) -> CGPoint {
        let u = mirrored ? 1 - displayU : displayU
        let v = displayV
        let x: CGFloat
        let y: CGFloat
        switch rotation {
        case 90:
            x = v
            y = 1 - u
        case 180:
            x = 1 - u
            y = 1 - v
        case 270:
            x = 1 - v
            y = u
        default:
            x = u
            y = v
        }
        return CGPoint(x: crop.minX + x * crop.width, y: crop.minY + y * crop.height)
    }
}

// MARK: - Renderer

/// Metal renderer for the monitor picture and the recorded signal.
///
/// Camera frames: Y'CbCr → signal → optional log transcode → baked look / grain → preview or 10-bit Y'CbCr output.
/// Bayer frames: develop → signal texture → preview, and optionally → 10-bit Y'CbCr output.
final class FrameRenderer {
    let device: MTLDevice

    /// Pixel format of the preview drawable.
    static let previewPixelFormat: MTLPixelFormat = .bgra8Unorm

    private let commandQueue: MTLCommandQueue
    private let previewPipeline: MTLRenderPipelineState
    private let transcodePipeline: MTLComputePipelineState
    private let developPipeline: MTLComputePipelineState
    private let encodePipeline: MTLComputePipelineState
    /// Used on the main thread only (preview).
    private let previewTextureCache: CVMetalTextureCache
    /// Used under `renderLock` only (record path).
    private let renderTextureCache: CVMetalTextureCache
    /// Bound to texture slots a pass does not use.
    private let placeholder2D: MTLTexture
    private let placeholder3D: MTLTexture
    private let writableTextureAttributes: CFDictionary

    // State shared between threads, guarded by `stateLock`.
    private let stateLock = NSLock()
    private var configuration = RenderConfiguration.passthrough
    private var tools = MonitorTools()
    private var rotationDegrees = 0
    private var mirrored = false
    private var bakeLUTTexture: MTLTexture?
    private var monitorLUTTexture: MTLTexture?
    private var cameraFrame: CVPixelBuffer?
    private var signalFrame: MTLTexture?
    private var signalCrop = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var showsSignal = false
    private var pictureSize = CGSize(width: 16, height: 9)
    private var frameSerial: UInt32 = 0
    private var generation: UInt64 = 0

    /// Serialises `setConfiguration` so LUT uploads can happen outside `stateLock`.
    private let configurationLock = NSLock()

    // Record path, guarded by `renderLock`.
    private let renderLock = NSLock()
    private var bayerStorage: MTLTexture?
    private var signalTextures: [MTLTexture] = []
    private var signalIndex = 0
    private var shadingMap: LensShadingMap?
    private var shadingStorage: MTLTexture?

    // Main thread only.
    private var lastDrawnGeneration = UInt64.max
    private var lastDrawableSize = CGSize.zero

    /// The compiled shaders. An Xcode build ships them precompiled in the default library; a SwiftPM build
    /// (xtool) cannot run Apple's Metal compiler, so it ships `Shaders.metal` as a resource and compiles it here.
    private static func makeShaderLibrary(device: MTLDevice) -> MTLLibrary? {
        if let library = device.makeDefaultLibrary(), library.functionNames.contains("previewVertex") {
            return library
        }
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "Shaders", withExtension: "metal"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        let options = MTLCompileOptions()
        options.languageVersion = .version3_0
        do {
            return try device.makeLibrary(source: source, options: options)
        } catch {
            NSLog("Argent: shader compilation failed: %@", String(describing: error))
            return nil
        }
    }

    /// nil when Metal is unavailable.
    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue(),
              let library = FrameRenderer.makeShaderLibrary(device: device),
              let vertexFunction = library.makeFunction(name: "previewVertex"),
              let fragmentFunction = library.makeFunction(name: "previewFragment"),
              let transcodeFunction = library.makeFunction(name: "transcodeYCbCr"),
              let developFunction = library.makeFunction(name: "developBayer"),
              let encodeFunction = library.makeFunction(name: "encodeSignal") else {
            return nil
        }

        let previewDescriptor = MTLRenderPipelineDescriptor()
        previewDescriptor.vertexFunction = vertexFunction
        previewDescriptor.fragmentFunction = fragmentFunction
        previewDescriptor.colorAttachments[0].pixelFormat = FrameRenderer.previewPixelFormat

        guard let previewPipeline = try? device.makeRenderPipelineState(descriptor: previewDescriptor),
              let transcodePipeline = try? device.makeComputePipelineState(function: transcodeFunction),
              let developPipeline = try? device.makeComputePipelineState(function: developFunction),
              let encodePipeline = try? device.makeComputePipelineState(function: encodeFunction) else {
            return nil
        }

        var previewCache: CVMetalTextureCache?
        var renderCache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &previewCache)
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &renderCache)

        guard let previewTextureCache = previewCache,
              let renderTextureCache = renderCache,
              let placeholder2D = FrameRenderer.makePlaceholder(device: device, volume: false),
              let placeholder3D = FrameRenderer.makePlaceholder(device: device, volume: true) else {
            return nil
        }

        let usage = MTLTextureUsage.shaderRead.rawValue | MTLTextureUsage.shaderWrite.rawValue
        let attributes: [String: Any] = [kCVMetalTextureUsage as String: NSNumber(value: usage)]

        self.device = device
        self.commandQueue = commandQueue
        self.previewPipeline = previewPipeline
        self.transcodePipeline = transcodePipeline
        self.developPipeline = developPipeline
        self.encodePipeline = encodePipeline
        self.previewTextureCache = previewTextureCache
        self.renderTextureCache = renderTextureCache
        self.placeholder2D = placeholder2D
        self.placeholder3D = placeholder3D
        self.writableTextureAttributes = attributes as CFDictionary
    }

    // MARK: Configuration

    func setConfiguration(_ configuration: RenderConfiguration) {
        configurationLock.lock()
        defer { configurationLock.unlock() }

        stateLock.lock()
        let previous = self.configuration
        var bakeTexture = bakeLUTTexture
        var monitorTexture = monitorLUTTexture
        stateLock.unlock()

        // LUT textures are rebuilt only when the LUT itself changed.
        if configuration.bakeLUT != previous.bakeLUT || (configuration.bakeLUT != nil && bakeTexture == nil) {
            bakeTexture = configuration.bakeLUT.flatMap { makeLUTTexture($0) }
        }
        if configuration.monitorLUT != previous.monitorLUT || (configuration.monitorLUT != nil && monitorTexture == nil) {
            monitorTexture = configuration.monitorLUT.flatMap { makeLUTTexture($0) }
        }

        stateLock.lock()
        self.configuration = configuration
        bakeLUTTexture = bakeTexture
        monitorLUTTexture = monitorTexture
        generation &+= 1
        stateLock.unlock()
    }

    func setTools(_ tools: MonitorTools) {
        stateLock.lock()
        self.tools = tools
        generation &+= 1
        stateLock.unlock()
    }

    /// Clockwise rotation (0/90/180/270) and horizontal mirroring applied when drawing the preview.
    /// The picture is rotated first, then mirrored left-to-right on screen.
    func setPreviewOrientation(rotationDegrees: Int, mirrored: Bool) {
        let wrapped = ((rotationDegrees % 360) + 360) % 360
        let snapped = ((wrapped + 45) / 90) % 4 * 90
        stateLock.lock()
        self.rotationDegrees = snapped
        self.mirrored = mirrored
        generation &+= 1
        stateLock.unlock()
    }

    // MARK: Output buffers

    /// 10-bit biplanar video-range format for a chroma layout: x420 / x422 / x444.
    static func outputPixelFormat(for chroma: ChromaSubsampling) -> OSType {
        switch chroma {
        case .s420: return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case .s422: return kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        case .s444: return kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        }
    }

    /// IOSurface-backed, Metal-compatible pool.
    func makeOutputPool(width: Int, height: Int, pixelFormat: OSType) -> CVPixelBufferPool? {
        guard width > 0, height > 0 else { return nil }
        let surfaceProperties: [String: Any] = [:]
        let bufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: pixelFormat),
            kCVPixelBufferWidthKey as String: NSNumber(value: width),
            kCVPixelBufferHeightKey as String: NSNumber(value: height),
            kCVPixelBufferIOSurfacePropertiesKey as String: surfaceProperties,
            kCVPixelBufferMetalCompatibilityKey as String: NSNumber(value: true)
        ]
        let poolAttributes: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: NSNumber(value: 3)
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault,
                                             poolAttributes as CFDictionary,
                                             bufferAttributes as CFDictionary,
                                             &pool)
        guard status == kCVReturnSuccess else { return nil }
        return pool
    }

    // MARK: Per frame

    /// Show a camera YCbCr frame (8- or 10-bit biplanar, video or full range) in the preview.
    func displayCameraFrame(_ pixelBuffer: CVPixelBuffer) {
        guard BiPlanarFormat(pixelFormat: CVPixelBufferGetPixelFormatType(pixelBuffer)) != nil else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        stateLock.lock()
        // While RAW-developed frames are on screen, camera frames are not shown (and not retained).
        if !showsSignal {
            cameraFrame = pixelBuffer
            pictureSize = size
            frameSerial &+= 1
            generation &+= 1
        }
        stateLock.unlock()
    }

    /// Apply the configured transcode / baked look / grain to a camera frame and return a new buffer from `pool`
    /// (synchronous). Returns nil on failure. The output carries the YCbCr-matrix attachment only; primaries and
    /// transfer function are the caller's to tag.
    func renderCameraFrame(_ pixelBuffer: CVPixelBuffer, into pool: CVPixelBufferPool) -> CVPixelBuffer? {
        guard let sourceFormat = BiPlanarFormat(pixelFormat: CVPixelBufferGetPixelFormatType(pixelBuffer)) else {
            return nil
        }

        renderLock.lock()
        defer { renderLock.unlock() }

        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &created) == kCVReturnSuccess,
              let output = created,
              let outputFormat = FrameRenderer.outputFormat(of: output),
              CVPixelBufferGetWidth(output) == CVPixelBufferGetWidth(pixelBuffer),
              CVPixelBufferGetHeight(output) == CVPixelBufferGetHeight(pixelBuffer) else {
            return nil
        }

        let snapshot = takeSnapshot(advancingFrame: true)

        guard let sourceLuma = planeTexture(pixelBuffer, plane: 0, format: sourceFormat.lumaPixelFormat,
                                            cache: renderTextureCache, writable: false),
              let sourceChroma = planeTexture(pixelBuffer, plane: 1, format: sourceFormat.chromaPixelFormat,
                                              cache: renderTextureCache, writable: false),
              let outputLuma = planeTexture(output, plane: 0, format: .r16Unorm,
                                            cache: renderTextureCache, writable: true),
              let outputChroma = planeTexture(output, plane: 1, format: .rg16Unorm,
                                              cache: renderTextureCache, writable: true),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        var uniforms = chainUniforms(snapshot, preview: false, transcodes: true)
        uniforms.srcRange = sourceFormat.sampleRange
        let sourceCoefficients = FrameRenderer.coefficients(YCbCrMatrix.of(pixelBuffer))
        uniforms.srcCoeffs = SIMD4<Float>(sourceCoefficients.x, sourceCoefficients.y, sourceCoefficients.z,
                                          uniforms.srcCoeffs.w)
        uniforms.srcSize = FrameRenderer.sizeVector(width: sourceLuma.texture.width, height: sourceLuma.texture.height)
        uniforms.subsampling = SIMD4<Int32>(Int32(sourceFormat.subsamplingX), Int32(sourceFormat.subsamplingY),
                                            Int32(outputFormat.subsamplingX), Int32(outputFormat.subsamplingY))

        encoder.setComputePipelineState(transcodePipeline)
        encoder.setTexture(sourceLuma.texture, index: 0)
        encoder.setTexture(sourceChroma.texture, index: 1)
        encoder.setTexture(outputLuma.texture, index: 2)
        encoder.setTexture(outputChroma.texture, index: 3)
        encoder.setTexture(snapshot.bakeLUT ?? placeholder3D, index: 4)
        encoder.setBytes(&uniforms, length: MemoryLayout<ChainUniforms>.stride, index: 0)
        dispatch(transcodePipeline, on: encoder,
                 width: outputChroma.texture.width, height: outputChroma.texture.height)
        encoder.endEncoding()

        keepAlive([sourceLuma.reference, sourceChroma.reference,
                   outputLuma.reference, outputChroma.reference,
                   pixelBuffer, output],
                  until: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        CVMetalTextureCacheFlush(renderTextureCache, 0)

        guard commandBuffer.status == .completed else { return nil }
        CVBufferSetAttachment(output, kCVImageBufferYCbCrMatrixKey,
                              snapshot.configuration.outputMatrix.attachmentValue, .shouldPropagate)
        return output
    }

    /// Develop a Bayer frame (16-bit single-plane, 14Bayer_* formats). Updates the preview with the developed signal
    /// and, when `pool` is non-nil, returns the encoded YCbCr frame (cropped/scaled per `parameters.crop` to the
    /// pool's dimensions). Synchronous.
    func renderRAWFrame(_ bayer: CVPixelBuffer, parameters: RawDevelopParameters,
                        into pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        renderLock.lock()
        defer { renderLock.unlock() }

        let width = CVPixelBufferGetWidth(bayer)
        let height = CVPixelBufferGetHeight(bayer)
        guard width >= 4, height >= 4, !CVPixelBufferIsPlanar(bayer) else { return nil }

        let developedWidth = parameters.halfResolution ? width / 2 : width
        let developedHeight = parameters.halfResolution ? height / 2 : height

        guard let rawTexture = bayerTexture(width: width, height: height),
              upload(bayer, to: rawTexture, width: width, height: height),
              let developed = nextSignalTexture(width: developedWidth, height: developedHeight),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let developEncoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        let shading = shadingTexture(for: parameters.shading)
        let crop = FrameRenderer.sanitized(parameters.crop)
        let snapshot = takeSnapshot(advancingFrame: true)

        // Pass 1: Bayer → signal.
        var raw = RawUniforms()
        let range = max(parameters.whiteLevel - parameters.blackLevel, 1)
        let saturation = parameters.saturation.isFinite ? min(max(parameters.saturation, 0.25), 1) : 1
        raw.levels = SIMD4<Float>(parameters.blackLevel, 1 / range, parameters.exposureGain, saturation)
        raw.whiteBalance = SIMD4<Float>(Float(parameters.whiteBalanceGains.x),
                                        Float(parameters.whiteBalanceGains.y),
                                        Float(parameters.whiteBalanceGains.z), 0)
        let cameraRows = FrameRenderer.rows(parameters.cameraToTarget)
        raw.matRow0 = cameraRows.0
        raw.matRow1 = cameraRows.1
        raw.matRow2 = cameraRows.2
        let red = parameters.pattern.redOffset
        raw.flags = SIMD4<Int32>(red.x, red.y, parameters.halfResolution ? 1 : 0, parameters.curve == nil ? 0 : 1)
        if let curve = parameters.curve {
            let vectors = FrameRenderer.curveVectors(curve)
            raw.curveA = vectors.0
            raw.curveB = vectors.1
            raw.curveC = vectors.2
            raw.flags2.x = curve.toe.rawValue
        }
        raw.flags2.y = shading == nil ? 0 : 1

        developEncoder.setComputePipelineState(developPipeline)
        developEncoder.setTexture(rawTexture, index: 0)
        developEncoder.setTexture(shading ?? placeholder2D, index: 1)
        developEncoder.setTexture(developed, index: 2)
        developEncoder.setBytes(&raw, length: MemoryLayout<RawUniforms>.stride, index: 0)
        dispatch(developPipeline, on: developEncoder, width: developedWidth, height: developedHeight)
        developEncoder.endEncoding()

        // Pass 2: signal → Y'CbCr output, when recording.
        var output: CVPixelBuffer?
        var resources: [Any] = [rawTexture, developed]
        if let pool {
            output = encode(developed, crop: crop, snapshot: snapshot, pool: pool,
                            commandBuffer: commandBuffer, resources: &resources)
        }

        keepAlive(resources, until: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        CVMetalTextureCacheFlush(renderTextureCache, 0)

        guard commandBuffer.status == .completed else { return nil }

        stateLock.lock()
        signalFrame = developed
        signalCrop = crop
        showsSignal = true
        cameraFrame = nil
        pictureSize = CGSize(width: CGFloat(developed.width) * crop.width,
                             height: CGFloat(developed.height) * crop.height)
        generation &+= 1
        stateLock.unlock()

        if let output {
            CVBufferSetAttachment(output, kCVImageBufferYCbCrMatrixKey,
                                  snapshot.configuration.outputMatrix.attachmentValue, .shouldPropagate)
        }
        return output
    }

    /// Stop showing RAW-developed frames; the preview goes back to camera frames.
    func endRAWPreview() {
        stateLock.lock()
        showsSignal = false
        signalFrame = nil
        generation &+= 1
        stateLock.unlock()

        // Release the large working textures unless a frame is still being developed.
        if renderLock.lock(before: Date(timeIntervalSinceNow: 0.25)) {
            signalTextures.removeAll()
            signalIndex = 0
            bayerStorage = nil
            renderLock.unlock()
        }
    }

    // MARK: Preview geometry

    /// Maps a point in the preview view (view coordinates, given the view's bounds size) to normalised sensor
    /// coordinates (0…1, origin top-left of the unrotated landscape sensor frame). Returns nil outside the picture.
    func devicePoint(forViewPoint point: CGPoint, viewSize: CGSize) -> CGPoint? {
        let geometry = currentGeometry()
        let rect = geometry.pictureRect(in: viewSize)
        guard rect.width > 0, rect.height > 0, rect.contains(point) else { return nil }
        let u = (point.x - rect.minX) / rect.width
        let v = (point.y - rect.minY) / rect.height
        let source = geometry.sourcePoint(displayU: u, displayV: v)
        return CGPoint(x: min(max(source.x, 0), 1), y: min(max(source.y, 0), 1))
    }

    /// Rectangle the picture occupies inside a view of the given size (aspect-fit, after rotation and de-squeeze).
    func pictureRect(inViewSize viewSize: CGSize) -> CGRect {
        currentGeometry().pictureRect(in: viewSize)
    }

    private func currentGeometry() -> PreviewGeometry {
        stateLock.lock()
        defer { stateLock.unlock() }
        return PreviewGeometry(pictureSize: pictureSize,
                               crop: showsSignal ? signalCrop : CGRect(x: 0, y: 0, width: 1, height: 1),
                               rotation: rotationDegrees,
                               mirrored: mirrored,
                               desqueeze: CGFloat(max(tools.desqueeze, 0.01)))
    }

    // MARK: Preview drawing

    /// Draws the latest frame. Called by the preview's MTKView delegate on the main thread.
    @MainActor
    func drawPreview(in view: MTKView) {
        stateLock.lock()
        let camera = cameraFrame
        let signal = showsSignal ? signalFrame : nil
        let crop = signalCrop
        let rotation = rotationDegrees
        let isMirrored = mirrored
        let currentGeneration = generation
        let snapshot = lockedSnapshot()
        stateLock.unlock()

        let drawableSize = view.drawableSize
        guard drawableSize.width >= 1, drawableSize.height >= 1 else { return }

        // Nothing new to show: keep the picture that is already on screen. Zebras animate, so they always redraw.
        if currentGeneration == lastDrawnGeneration, drawableSize == lastDrawableSize, !snapshot.tools.zebras {
            return
        }

        var uniforms = chainUniforms(snapshot, preview: true, transcodes: signal == nil)
        var lumaTexture = placeholder2D
        var chromaTexture = placeholder2D
        var signalTexture = placeholder2D
        var resources: [Any] = []
        var geometry = PreviewGeometry(pictureSize: .zero,
                                       crop: CGRect(x: 0, y: 0, width: 1, height: 1),
                                       rotation: rotation,
                                       mirrored: isMirrored,
                                       desqueeze: CGFloat(max(snapshot.tools.desqueeze, 0.01)))

        if let signal {
            signalTexture = signal
            resources.append(signal)
            uniforms.mode.x = 1
            uniforms.srcSize = FrameRenderer.sizeVector(width: signal.width, height: signal.height)
            geometry.crop = crop
            geometry.pictureSize = CGSize(width: CGFloat(signal.width) * crop.width,
                                          height: CGFloat(signal.height) * crop.height)
        } else if let camera, let format = BiPlanarFormat(pixelFormat: CVPixelBufferGetPixelFormatType(camera)) {
            CVMetalTextureCacheFlush(previewTextureCache, 0)
            guard let luma = planeTexture(camera, plane: 0, format: format.lumaPixelFormat,
                                          cache: previewTextureCache, writable: false),
                  let chroma = planeTexture(camera, plane: 1, format: format.chromaPixelFormat,
                                            cache: previewTextureCache, writable: false) else {
                return
            }
            lumaTexture = luma.texture
            chromaTexture = chroma.texture
            resources.append(luma.reference)
            resources.append(chroma.reference)
            resources.append(camera)
            uniforms.srcRange = format.sampleRange
            let sourceCoefficients = FrameRenderer.coefficients(YCbCrMatrix.of(camera))
            uniforms.srcCoeffs = SIMD4<Float>(sourceCoefficients.x, sourceCoefficients.y, sourceCoefficients.z,
                                              uniforms.srcCoeffs.w)
            uniforms.srcSize = FrameRenderer.sizeVector(width: luma.texture.width, height: luma.texture.height)
            geometry.pictureSize = CGSize(width: luma.texture.width, height: luma.texture.height)
        } else {
            return
        }

        uniforms.tools = SIMD4<Float>(snapshot.tools.zebraLevel,
                                      Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 60)),
                                      FrameRenderer.peakingThreshold,
                                      0)
        uniforms.toolFlags = SIMD4<Int32>(snapshot.tools.zebras ? 1 : 0,
                                          snapshot.tools.falseColor ? 1 : 0,
                                          snapshot.tools.focusPeaking ? 1 : 0,
                                          0)

        let vertices = FrameRenderer.quad(for: geometry, in: drawableSize)

        guard let passDescriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return
        }

        encoder.setRenderPipelineState(previewPipeline)
        encoder.setVertexBytes(vertices, length: MemoryLayout<SIMD4<Float>>.stride * vertices.count, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ChainUniforms>.stride, index: 0)
        encoder.setFragmentTexture(lumaTexture, index: 0)
        encoder.setFragmentTexture(chromaTexture, index: 1)
        encoder.setFragmentTexture(signalTexture, index: 2)
        encoder.setFragmentTexture(snapshot.bakeLUT ?? placeholder3D, index: 3)
        encoder.setFragmentTexture(snapshot.monitorLUT ?? placeholder3D, index: 4)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: vertices.count)
        encoder.endEncoding()

        keepAlive(resources, until: commandBuffer)
        commandBuffer.present(drawable)
        commandBuffer.commit()

        lastDrawnGeneration = currentGeneration
        lastDrawableSize = drawableSize
    }

    // MARK: Uniforms

    /// Sobel gradient of the source luma above which focus peaking lights up.
    private static let peakingThreshold: Float = 0.18

    /// Call with `stateLock` held.
    private func lockedSnapshot() -> RenderSnapshot {
        RenderSnapshot(configuration: configuration,
                       tools: tools,
                       bakeLUT: configuration.bakeLUT == nil ? nil : bakeLUTTexture,
                       monitorLUT: configuration.monitorLUT == nil ? nil : monitorLUTTexture,
                       seed: Int32(truncatingIfNeeded: frameSerial & 0x7FFF_FFFF))
    }

    private func takeSnapshot(advancingFrame: Bool) -> RenderSnapshot {
        stateLock.lock()
        defer { stateLock.unlock() }
        if advancingFrame {
            frameSerial &+= 1
        }
        return lockedSnapshot()
    }

    /// Uniforms common to the preview and the record path. Source-specific fields are filled in by the caller.
    private func chainUniforms(_ snapshot: RenderSnapshot, preview: Bool, transcodes: Bool) -> ChainUniforms {
        var uniforms = ChainUniforms()
        let configuration = snapshot.configuration

        uniforms.dstCoeffs = FrameRenderer.coefficients(configuration.outputMatrix)
        uniforms.srcCoeffs.w = Float(TransferFunction.hlgSceneScale)

        if transcodes, let transcode = configuration.transcode {
            let matrixRows = FrameRenderer.rows(transcode.matrix)
            uniforms.matRow0 = matrixRows.0
            uniforms.matRow1 = matrixRows.1
            uniforms.matRow2 = matrixRows.2
            let vectors = FrameRenderer.curveVectors(transcode.curve)
            uniforms.curveA = vectors.0
            uniforms.curveB = vectors.1
            uniforms.curveC = vectors.2
            uniforms.mode.y = transcode.decode.rawValue
            uniforms.mode.z = 1
            uniforms.mode.w = transcode.curve.toe.rawValue
        }

        // A baked look is already display-referred, so the monitor LUT is not applied on top of it.
        if let bake = snapshot.bakeLUT {
            uniforms.lutFlags.x = 1
            uniforms.lutSizes.x = Float(bake.width)
        } else if preview, snapshot.tools.viewAssist, let monitor = snapshot.monitorLUT {
            uniforms.lutFlags.y = 1
            uniforms.lutSizes.y = Float(monitor.width)
        }

        let grainOn = configuration.grainAmount > 0 && (preview || configuration.bakeGrain)
        uniforms.lutFlags.z = grainOn ? 1 : 0
        uniforms.lutFlags.w = snapshot.seed
        uniforms.grain = SIMD4<Float>(configuration.grainAmount, max(configuration.grainScale, 1), 0, 0)
        return uniforms
    }

    private static func coefficients(_ matrix: YCbCrMatrix) -> SIMD4<Float> {
        let k = matrix.coefficients
        return SIMD4<Float>(Float(k.kr), Float(1 - k.kr - k.kb), Float(k.kb), 0)
    }

    private static func rows(_ matrix: Mat3) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        let f = matrix.floats
        return (SIMD4<Float>(f[0], f[1], f[2], 0),
                SIMD4<Float>(f[3], f[4], f[5], 0),
                SIMD4<Float>(f[6], f[7], f[8], 0))
    }

    /// (cut, a, b, c), (d, e, f, r0), (q, 0, 0, 0)
    private static func curveVectors(_ curve: LogCurve) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        (SIMD4<Float>(Float(curve.cut), Float(curve.a), Float(curve.b), Float(curve.c)),
         SIMD4<Float>(Float(curve.d), Float(curve.e), Float(curve.f), Float(curve.r0)),
         SIMD4<Float>(Float(curve.q), 0, 0, 0))
    }

    private static func sizeVector(width: Int, height: Int) -> SIMD4<Float> {
        let w = Float(max(width, 1))
        let h = Float(max(height, 1))
        return SIMD4<Float>(w, h, 1 / w, 1 / h)
    }

    private static func sanitized(_ crop: CGRect) -> CGRect {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let clipped = crop.standardized.intersection(unit)
        if clipped.isNull || clipped.width < 0.001 || clipped.height < 0.001 {
            return unit
        }
        return clipped
    }

    /// Triangle-strip quad: xy = clip-space position, zw = source texture coordinate.
    private static func quad(for geometry: PreviewGeometry, in size: CGSize) -> [SIMD4<Float>] {
        let rect = geometry.pictureRect(in: size)
        let corners: [(u: CGFloat, v: CGFloat)] = [(0, 0), (1, 0), (0, 1), (1, 1)]
        return corners.map { corner in
            let x = rect.minX + corner.u * rect.width
            let y = rect.minY + corner.v * rect.height
            let source = geometry.sourcePoint(displayU: corner.u, displayV: corner.v)
            return SIMD4<Float>(Float(x / size.width * 2 - 1),
                                Float(1 - y / size.height * 2),
                                Float(source.x),
                                Float(source.y))
        }
    }

    // MARK: Record path

    /// The renderer writes 10-bit video-range biplanar buffers only.
    private static func outputFormat(of pixelBuffer: CVPixelBuffer) -> BiPlanarFormat? {
        guard let format = BiPlanarFormat(pixelFormat: CVPixelBufferGetPixelFormatType(pixelBuffer)),
              format.bitDepth == 10, !format.fullRange else {
            return nil
        }
        return format
    }

    /// Adds the signal → Y'CbCr pass to `commandBuffer`. Call with `renderLock` held.
    private func encode(_ developed: MTLTexture, crop: CGRect, snapshot: RenderSnapshot, pool: CVPixelBufferPool,
                        commandBuffer: MTLCommandBuffer, resources: inout [Any]) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &created) == kCVReturnSuccess,
              let output = created,
              let outputFormat = FrameRenderer.outputFormat(of: output),
              let outputLuma = planeTexture(output, plane: 0, format: .r16Unorm,
                                            cache: renderTextureCache, writable: true),
              let outputChroma = planeTexture(output, plane: 1, format: .rg16Unorm,
                                              cache: renderTextureCache, writable: true),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        var uniforms = chainUniforms(snapshot, preview: false, transcodes: false)
        uniforms.mode.x = 1
        uniforms.srcSize = FrameRenderer.sizeVector(width: developed.width, height: developed.height)
        uniforms.crop = SIMD4<Float>(Float(crop.minX), Float(crop.minY), Float(crop.width), Float(crop.height))
        uniforms.subsampling = SIMD4<Int32>(1, 1, Int32(outputFormat.subsamplingX), Int32(outputFormat.subsamplingY))

        encoder.setComputePipelineState(encodePipeline)
        encoder.setTexture(developed, index: 0)
        encoder.setTexture(outputLuma.texture, index: 1)
        encoder.setTexture(outputChroma.texture, index: 2)
        encoder.setTexture(snapshot.bakeLUT ?? placeholder3D, index: 3)
        encoder.setBytes(&uniforms, length: MemoryLayout<ChainUniforms>.stride, index: 0)
        dispatch(encodePipeline, on: encoder,
                 width: outputChroma.texture.width, height: outputChroma.texture.height)
        encoder.endEncoding()

        resources.append(outputLuma.reference)
        resources.append(outputChroma.reference)
        resources.append(output)
        return output
    }

    /// Holds `resources` until `commandBuffer` has completed. Deliberately not main-actor isolated:
    /// Metal calls the handler on its own thread.
    private func keepAlive(_ resources: [Any], until commandBuffer: MTLCommandBuffer) {
        let holder = ResourceHolder(resources)
        commandBuffer.addCompletedHandler { _ in
            withExtendedLifetime(holder) {}
        }
    }

    private func dispatch(_ pipeline: MTLComputePipelineState, on encoder: MTLComputeCommandEncoder,
                          width: Int, height: Int) {
        let groupWidth = max(pipeline.threadExecutionWidth, 1)
        let groupHeight = max(pipeline.maxTotalThreadsPerThreadgroup / groupWidth, 1)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1))
    }

    private func planeTexture(_ pixelBuffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat,
                              cache: CVMetalTextureCache, writable: Bool) -> PlaneTexture? {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) > plane else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, plane)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
        var reference: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault,
                                                               cache,
                                                               pixelBuffer,
                                                               writable ? writableTextureAttributes : nil,
                                                               format,
                                                               width,
                                                               height,
                                                               plane,
                                                               &reference)
        guard status == kCVReturnSuccess,
              let created = reference,
              let texture = CVMetalTextureGetTexture(created) else {
            return nil
        }
        return PlaneTexture(reference: created, texture: texture)
    }

    // MARK: RAW resources (call with `renderLock` held)

    private func bayerTexture(width: Int, height: Int) -> MTLTexture? {
        if let existing = bayerStorage, existing.width == width, existing.height == height {
            return existing
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Unorm,
                                                                  width: width,
                                                                  height: height,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)
        bayerStorage = texture
        return texture
    }

    /// Copies the Bayer samples into `texture`. The pixel buffer may not be IOSurface-backed, so this goes
    /// through the CPU.
    private func upload(_ bayer: CVPixelBuffer, to texture: MTLTexture, width: Int, height: Int) -> Bool {
        guard CVPixelBufferLockBaseAddress(bayer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(bayer, .readOnly) }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(bayer)
        guard let base = CVPixelBufferGetBaseAddress(bayer), bytesPerRow >= width * 2 else { return false }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height),
                        mipmapLevel: 0,
                        withBytes: base,
                        bytesPerRow: bytesPerRow)
        return true
    }

    /// Two signal textures are used in turn, so the preview can still be drawing one frame while the next develops.
    private func nextSignalTexture(width: Int, height: Int) -> MTLTexture? {
        guard width > 0, height > 0 else { return nil }
        if signalTextures.count != 2 || signalTextures[0].width != width || signalTextures[0].height != height {
            signalTextures.removeAll()
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                                      width: width,
                                                                      height: height,
                                                                      mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            for _ in 0..<2 {
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    signalTextures.removeAll()
                    return nil
                }
                signalTextures.append(texture)
            }
            signalIndex = 0
        }
        signalIndex = (signalIndex + 1) % signalTextures.count
        return signalTextures[signalIndex]
    }

    /// Lens-shading gains as a small rgba16Float texture (one channel per Bayer position). Rebuilt when the map changes.
    private func shadingTexture(for map: LensShadingMap?) -> MTLTexture? {
        guard let map else {
            shadingMap = nil
            shadingStorage = nil
            return nil
        }
        if let existing = shadingStorage, shadingMap == map {
            return existing
        }
        shadingMap = map
        shadingStorage = nil
        guard map.columns > 0, map.rows > 0, map.gains.count == map.columns * map.rows * 4 else { return nil }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                                  width: map.columns,
                                                                  height: map.rows,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let halves = FrameRenderer.halfFloats(map.gains)
        halves.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, map.columns, map.rows),
                                mipmapLevel: 0,
                                withBytes: base,
                                bytesPerRow: map.columns * 8)
            }
        }
        shadingStorage = texture
        return texture
    }

    // MARK: Textures

    /// LUT as an rgba16Float 3D texture: red along x, green along y, blue along z.
    private func makeLUTTexture(_ lut: LUT3D) -> MTLTexture? {
        let n = lut.size
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = n
        descriptor.height = n
        descriptor.depth = n
        descriptor.mipmapLevelCount = 1
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let halves = FrameRenderer.halfFloats(lut.rgbaFloats())
        halves.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress {
                texture.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n),
                                mipmapLevel: 0,
                                slice: 0,
                                withBytes: base,
                                bytesPerRow: n * 8,
                                bytesPerImage: n * n * 8)
            }
        }
        return texture
    }

    private static func makePlaceholder(device: MTLDevice, volume: Bool) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = volume ? .type3D : .type2D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = 1
        descriptor.height = 1
        descriptor.depth = 1
        descriptor.mipmapLevelCount = 1
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let pixel: [UInt16] = [0, 0, 0, 0x3C00]
        pixel.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            if volume {
                texture.replace(region: MTLRegionMake3D(0, 0, 0, 1, 1, 1),
                                mipmapLevel: 0,
                                slice: 0,
                                withBytes: base,
                                bytesPerRow: 8,
                                bytesPerImage: 8)
            } else {
                texture.replace(region: MTLRegionMake2D(0, 0, 1, 1),
                                mipmapLevel: 0,
                                withBytes: base,
                                bytesPerRow: 8)
            }
        }
        return texture
    }

    // MARK: Half floats

    /// IEEE 754 binary32 → binary16 bit patterns, round to nearest even.
    static func halfFloats(_ values: [Float]) -> [UInt16] {
        var out = [UInt16](repeating: 0, count: values.count)
        for index in values.indices {
            out[index] = halfFloatBits(values[index])
        }
        return out
    }

    static func halfFloatBits(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exponent = Int((bits >> 23) & 0xFF) - 127
        let mantissa = bits & 0x007F_FFFF

        if exponent == 128 {
            // Infinity or NaN.
            return sign | 0x7C00 | (mantissa == 0 ? 0 : 0x0200)
        }
        if exponent > 15 {
            // Too large for a half: infinity.
            return sign | 0x7C00
        }
        if exponent >= -14 {
            // Normal half. A rounding carry into the exponent is the correct result.
            var half = (UInt32(exponent + 15) << 10) | (mantissa >> 13)
            let remainder = mantissa & 0x1FFF
            if remainder > 0x1000 || (remainder == 0x1000 && (half & 1) == 1) {
                half += 1
            }
            return sign | UInt16(half)
        }
        if exponent >= -25 {
            // Subnormal half.
            let significand = mantissa | 0x0080_0000
            let shift = UInt32(-exponent - 1)
            var half = significand >> shift
            let remainder = significand & ((UInt32(1) << shift) - 1)
            let halfway = UInt32(1) << (shift - 1)
            if remainder > halfway || (remainder == halfway && (half & 1) == 1) {
                half += 1
            }
            return sign | UInt16(half)
        }
        // Zero, float subnormals and anything too small for a half.
        return sign
    }
}
