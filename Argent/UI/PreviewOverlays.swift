import SwiftUI
import CoreGraphics

/// Everything drawn on top of the live picture. None of it takes touches.
/// `pictureRect` is where the picture sits inside the preview view, in the preview view's coordinates.
struct PreviewOverlayLayer: View {
    let model: CameraModel
    let pictureRect: CGRect
    let hold: DeviceHold

    var body: some View {
        ZStack {
            CompositionGuides(pictureRect: pictureRect,
                              photoCrop: photoCropRect,
                              frameGuide: frameGuideRect,
                              showGrid: model.showGrid)
            PictureCorners(model: model)
                .padding(8)
                .frame(width: max(pictureRect.width, 1), height: max(pictureRect.height, 1))
                .position(x: pictureRect.midX, y: pictureRect.midY)
            if let point = model.focusPoint {
                FocusReticle()
                    .position(point)
                    .id("\(Int(point.x))-\(Int(point.y))")
                    .transition(.opacity)
            }
            if model.isInterrupted {
                InterruptionBanner(reason: model.interruptionReason)
                    .position(x: pictureRect.midX, y: pictureRect.midY)
            }
            if model.isReconfiguring {
                ReconfiguringCover()
                    .frame(width: max(pictureRect.width, 1), height: max(pictureRect.height, 1))
                    .position(x: pictureRect.midX, y: pictureRect.midY)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.focusPoint)
        .animation(.easeInOut(duration: 0.2), value: model.isReconfiguring)
        .allowsHitTesting(false)
    }

    /// The area a photo keeps after its aspect crop, or nil when it keeps the whole picture.
    /// The crop's long side follows the picture's long side, as in the saved file.
    private var photoCropRect: CGRect? {
        guard model.mode == .photo, pictureRect.width > 1, pictureRect.height > 1 else { return nil }
        let ratio = CGFloat(model.photoAspect.ratio)
        let viewRatio = pictureRect.height >= pictureRect.width ? 1 / ratio : ratio
        let rect = OverlayGeometry.fit(aspect: viewRatio, in: pictureRect)
        if abs(rect.width - pictureRect.width) < 1.5, abs(rect.height - pictureRect.height) < 1.5 {
            return nil
        }
        return rect
    }

    /// The frame guide, oriented to the way the phone is held: a 2.39:1 guide is wide for the viewer
    /// whether the phone is upright or on its side.
    private var frameGuideRect: CGRect? {
        guard let ratio = model.frameGuide.ratio, pictureRect.width > 1, pictureRect.height > 1 else { return nil }
        let bounds = photoCropRect ?? pictureRect
        let viewRatio = hold.isLandscape ? 1 / CGFloat(ratio) : CGFloat(ratio)
        return OverlayGeometry.fit(aspect: viewRatio, in: bounds)
    }
}

enum OverlayGeometry {
    /// The largest rectangle of the given width-to-height ratio centred inside `rect`.
    static func fit(aspect: CGFloat, in rect: CGRect) -> CGRect {
        guard aspect > 0, rect.width > 0, rect.height > 0 else { return rect }
        var width = rect.width
        var height = width / aspect
        if height > rect.height {
            height = rect.height
            width = height * aspect
        }
        return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }
}

// MARK: Composition guides

/// Photo crop mask, frame guide and rule-of-thirds grid.
private struct CompositionGuides: View {
    let pictureRect: CGRect
    let photoCrop: CGRect?
    let frameGuide: CGRect?
    let showGrid: Bool

    var body: some View {
        Canvas { context, _ in
            var active = pictureRect
            if let crop = photoCrop {
                CompositionGuides.dim(outside: crop, within: active, opacity: 0.72, in: &context)
                context.stroke(Path(crop), with: .color(.white.opacity(0.55)), lineWidth: 1)
                active = crop
            }
            if let guide = frameGuide {
                CompositionGuides.dim(outside: guide, within: active, opacity: 0.5, in: &context)
                context.stroke(Path(guide), with: .color(.white.opacity(0.9)), lineWidth: 1)
                active = guide
            }
            if showGrid, active.width > 1, active.height > 1 {
                var lines = Path()
                for step in 1...2 {
                    let x = active.minX + active.width * CGFloat(step) / 3
                    let y = active.minY + active.height * CGFloat(step) / 3
                    lines.move(to: CGPoint(x: x, y: active.minY))
                    lines.addLine(to: CGPoint(x: x, y: active.maxY))
                    lines.move(to: CGPoint(x: active.minX, y: y))
                    lines.addLine(to: CGPoint(x: active.maxX, y: y))
                }
                context.stroke(lines, with: .color(.black.opacity(0.25)), lineWidth: 1.5)
                context.stroke(lines, with: .color(.white.opacity(0.5)), lineWidth: 0.5)
            }
        }
    }

    private static func dim(outside inner: CGRect, within outer: CGRect, opacity: Double,
                            in context: inout GraphicsContext) {
        var path = Path(outer)
        path.addRect(inner)
        context.fill(path, with: .color(.black.opacity(opacity)), style: FillStyle(eoFill: true))
    }
}

// MARK: Corner panels

/// Scopes and audio meters in the top-left corner of the picture; look and signal badges in the top-right.
private struct PictureCorners: View {
    let model: CameraModel

    var body: some View {
        ZStack {
            leftColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            rightColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }

    private var showsScopes: Bool {
        // The system preview (ProRes RAW) gives the app no frames to measure.
        !model.usesSystemPreview && (model.showHistogram || model.showWaveform)
    }

    private var showsMeters: Bool {
        model.mode == .video && model.showAudioMeters && model.video.recordsAudio && model.microphoneAuthorized
    }

    @ViewBuilder
    private var leftColumn: some View {
        if showsScopes || showsMeters {
            // The scopes and meters read `model.scopes` / `model.audioLevels` in their own bodies: those change
            // several times a second, and only these small views should redraw for them.
            VStack(alignment: .leading, spacing: 6) {
                if showsScopes, model.showHistogram {
                    HistogramView(model: model)
                        .frame(width: 120, height: 44)
                }
                if showsScopes, model.showWaveform {
                    WaveformView(model: model)
                        .frame(width: 120, height: 64)
                }
                if showsMeters {
                    AudioMeterView(model: model)
                        .frame(width: 120)
                }
            }
            .padding(7)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
        }
    }

    private var rightColumn: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if model.look != .none {
                OverlayBadge(symbol: "camera.filters",
                             text: lookText,
                             tint: Theme.amber)
            }
            if model.mode == .video, model.video.encoding.isLog, let authenticity = model.authenticity {
                OverlayBadge(symbol: authenticity == .synthetic ? "exclamationmark.triangle" : "checkmark.seal",
                             text: "\(model.video.encoding.shortName) · \(authenticity.label)",
                             tint: authenticity == .synthetic ? Theme.amber : Color.white)
                    .accessibilityLabel("\(model.video.encoding.displayName). \(authenticity.explanation)")
            }
            if model.mode == .video, model.video.encoding.isLog, !model.tools.viewAssist {
                OverlayBadge(symbol: nil, text: "LOG VIEW", tint: Color.white)
            }
            if model.mode == .video, model.video.recordsAudio, !model.microphoneAuthorized {
                OverlayBadge(symbol: "mic.slash", text: "NO MIC ACCESS", tint: Theme.amber)
            }
        }
    }

    private var lookText: String {
        let name = model.look.name.uppercased()
        if model.mode == .video, model.bakeLook { return name + " · BAKED" }
        return name
    }
}

private struct OverlayBadge: View {
    let symbol: String?
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .bold))
            }
            Text(text)
                .font(Theme.caps(9.5))
                .tracking(0.4)
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Theme.scrim, in: Capsule())
    }
}

// MARK: Scopes

/// Luma histogram with clipping markers at either end.
private struct HistogramView: View {
    let model: CameraModel

    var body: some View {
        let scopes = model.scopes
        let bins = scopes.histogram
        let clippedHigh = scopes.clippedHigh
        let clippedLow = scopes.clippedLow
        Canvas { context, size in
            // Stop marks at quarter levels.
            var marks = Path()
            for quarter in 1...3 {
                let x = size.width * CGFloat(quarter) / 4
                marks.move(to: CGPoint(x: x, y: 0))
                marks.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(marks, with: .color(.white.opacity(0.14)), lineWidth: 0.5)

            if bins.count > 1 {
                var shape = Path()
                shape.move(to: CGPoint(x: 0, y: size.height))
                for (index, bin) in bins.enumerated() {
                    let x = size.width * CGFloat(index) / CGFloat(bins.count - 1)
                    // Square root keeps the shadows and highlights readable next to a tall peak.
                    let level = CGFloat(min(max(bin, 0), 1).squareRoot())
                    shape.addLine(to: CGPoint(x: x, y: size.height * (1 - level)))
                }
                shape.addLine(to: CGPoint(x: size.width, y: size.height))
                shape.closeSubpath()
                context.fill(shape, with: .color(.white.opacity(0.85)))
            }
            if clippedHigh > 0.002 {
                let bar = CGRect(x: size.width - 3, y: 0, width: 3, height: size.height)
                context.fill(Path(bar), with: .color(Theme.record))
            }
            if clippedLow > 0.02 {
                let bar = CGRect(x: 0, y: 0, width: 2, height: size.height)
                context.fill(Path(bar), with: .color(Theme.record.opacity(0.7)))
            }
        }
        .accessibilityLabel("Histogram")
        .accessibilityValue(clippedHigh > 0.002 ? "Highlights clipping" : "No highlight clipping")
    }
}

/// Luma waveform. Columns run along the sensor's long side.
private struct WaveformView: View {
    let model: CameraModel

    var body: some View {
        let scopes = model.scopes
        ZStack {
            if let image = WaveformView.image(from: scopes) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .colorMultiply(Color(red: 0.72, green: 1.0, blue: 0.78))
            }
            Canvas { context, size in
                var lines = Path()
                for quarter in 0...4 {
                    let y = (size.height - 1) * CGFloat(quarter) / 4 + 0.5
                    lines.move(to: CGPoint(x: 0, y: y))
                    lines.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(lines, with: .color(.white.opacity(0.16)), lineWidth: 0.5)
            }
        }
        .accessibilityLabel("Waveform")
    }

    /// Greyscale picture of the waveform density (row 0 is the brightest level).
    private static func image(from scopes: ScopeData) -> CGImage? {
        let columns = scopes.waveformColumns
        let rows = scopes.waveformRows
        guard columns > 0, rows > 0, scopes.waveform.count >= columns * rows else { return nil }
        var bytes = [UInt8](repeating: 0, count: columns * rows)
        for index in 0..<(columns * rows) {
            let value = min(max(scopes.waveform[index], 0), 1)
            bytes[index] = UInt8((value * 255).rounded())
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: columns,
                       height: rows,
                       bitsPerComponent: 8,
                       bitsPerPixel: 8,
                       bytesPerRow: columns,
                       space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider,
                       decode: nil,
                       shouldInterpolate: true,
                       intent: .defaultIntent)
    }
}

/// Stereo peak meters, −60…0 dBFS.
private struct AudioMeterView: View {
    let model: CameraModel

    var body: some View {
        let levels = model.audioLevels
        VStack(spacing: 3) {
            bar("L", levels.left)
            bar("R", levels.right)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Audio level")
        .accessibilityValue("\(Int(max(levels.left, levels.right).rounded())) decibels")
    }

    private func bar(_ channel: String, _ decibels: Float) -> some View {
        let fraction = CGFloat(min(max((decibels + 60) / 60, 0), 1))
        let color: Color = decibels > -3 ? Theme.record : (decibels > -12 ? Theme.amber : Color.white)
        return HStack(spacing: 4) {
            Text(channel)
                .font(Theme.caps(8))
                .foregroundStyle(Theme.secondary)
                .frame(width: 8)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.18))
                    Capsule()
                        .fill(color)
                        .frame(width: proxy.size.width * fraction)
                    // −12 dBFS reference mark.
                    Rectangle()
                        .fill(Color.white.opacity(0.5))
                        .frame(width: 1)
                        .offset(x: proxy.size.width * 0.8)
                }
            }
            .frame(height: 4)
            .animation(.linear(duration: 0.12), value: decibels)
        }
    }
}

// MARK: Focus, interruption, reconfiguring

/// The square that marks a tap-to-focus point.
private struct FocusReticle: View {
    @State private var settled = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(Theme.amber, lineWidth: 1.5)
            Circle()
                .fill(Theme.amber)
                .frame(width: 3, height: 3)
        }
        .frame(width: 70, height: 70)
        .scaleEffect(settled ? 1 : 1.4)
        .opacity(settled ? 1 : 0.3)
        .onAppear {
            withAnimation(.spring(duration: 0.3)) {
                settled = true
            }
        }
    }
}

private struct InterruptionBanner: View {
    let reason: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "pause.circle")
                .font(.system(size: 26, weight: .regular))
            Text("Camera paused")
                .font(.callout.weight(.semibold))
            if let reason, !reason.isEmpty {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: 260)
        .background(Color.black.opacity(0.65), in: .rect(cornerRadius: 16))
    }
}

private struct ReconfiguringCover: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.4)
            ProgressView()
                .tint(.white)
                .controlSize(.large)
        }
    }
}

/// The short status line that appears above the controls.
struct ToastBanner: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.black.opacity(0.62), in: .rect(cornerRadius: 14))
            .accessibilityAddTraits(.updatesFrequently)
    }
}
