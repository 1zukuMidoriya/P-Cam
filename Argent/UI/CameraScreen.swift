import SwiftUI
import UIKit
import AVKit
import Combine

/// The camera: status lines, live picture with its overlays, manual controls and the shutter.
struct CameraScreen: View {
    let model: CameraModel

    @State private var panel: PresentedPanel?
    @State private var openParameter: ManualParameter?
    @State private var hold = DeviceHold.portrait
    @State private var shutterPresses = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content
        }
        .environment(\.argentDeviceHold, hold)
        .sheet(item: $panel) { item in
            sheet(for: item)
                // A view that is presenting a sheet cannot present an alert, so while a sheet is up it shows them.
                .modifier(CaptureAlert(model: model, isActive: true))
        }
        .modifier(CaptureAlert(model: model, isActive: panel == nil))
        .onAppear {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            if let current = DeviceHold(UIDevice.current.orientation) { hold = current }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            if let current = DeviceHold(UIDevice.current.orientation) { hold = current }
        }
        .onCameraCaptureEvent(isEnabled: model.cameraAuthorized == true) { event in
            // The volume buttons and the Action button act as the shutter.
            if event.phase == .ended { pressShutter() }
        }
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.9), trigger: shutterPresses)
        .sensoryFeedback(.selection, trigger: model.mode)
        .sensoryFeedback(.success, trigger: model.photoCount)
        .sensoryFeedback(trigger: model.recordingState) { old, new in
            if new == .recording { return .start }
            if new == .idle, old == .stopping || old == .recording { return .stop }
            return nil
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.cameraAuthorized {
        case .some(true):
            cameraLayout
        case .some(false):
            PermissionView()
        case .none:
            // Waiting for the permission prompt.
            Color.black
        }
    }

    private var cameraLayout: some View {
        VStack(spacing: 0) {
            StatusBarView(model: model,
                          onFormat: openSettings,
                          onStorage: { panel = .storage })
            PreviewStage(model: model,
                         openParameter: $openParameter,
                         onLooks: { panel = .looks },
                         onMonitor: { panel = .monitor },
                         onSettings: openSettings)
            BottomBar(model: model,
                      onShutter: pressShutter,
                      onThumbnail: { panel = .storage })
        }
    }

    private func pressShutter() {
        // Same rule as the on-screen button: a take can always be stopped, nothing else runs while the
        // camera is being reconfigured or is interrupted.
        guard !model.isReconfiguring, !model.isInterrupted || model.recordingState == .recording else { return }
        shutterPresses += 1
        model.shutterPressed()
    }

    private func openSettings() {
        panel = model.mode == .video ? .videoSettings : .photoSettings
    }

    private func sheet(for item: PresentedPanel) -> some View {
        Group {
            switch item {
            case .videoSettings: VideoSettingsSheet(model: model)
            case .photoSettings: PhotoSettingsSheet(model: model)
            case .looks: LooksSheet(model: model)
            case .monitor: MonitorSheet(model: model)
            case .storage: StorageSheet(model: model)
            }
        }
        .presentationDetents([.medium, .large])
        // At half height the camera stays live and usable, so a look or a tool can be judged on the picture.
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
    }
}

/// The sheets this screen can present.
private enum PresentedPanel: String, Identifiable {
    case videoSettings, photoSettings, looks, monitor, storage

    var id: String { rawValue }
}

/// Shows `model.alert`. Only the topmost presentation can present an alert, so the screen and its sheet each
/// carry one and only the active one is bound to the model.
private struct CaptureAlert: ViewModifier {
    let model: CameraModel
    let isActive: Bool
    /// Copy of the alert being shown, so its text stays put while the alert animates away.
    @State private var shown: CaptureError?

    /// The live alert first, so a new alert never appears with the previous one's text.
    private var current: CaptureError? { model.alert ?? shown }

    private var isPresented: Binding<Bool> {
        Binding(get: { isActive && model.alert != nil },
                set: { presented in
                    if !presented, isActive { model.alert = nil }
                })
    }

    func body(content: Content) -> some View {
        content
            .alert(current?.title ?? "", isPresented: isPresented, presenting: current) { _ in
                Button("OK", role: .cancel) {}
            } message: { error in
                Text(error.message)
            }
            .onChange(of: model.alert, initial: true) { _, alert in
                if let alert { shown = alert }
            }
    }
}

// MARK: - Preview stage

/// The live picture with its overlays, and the floating controls along its lower edge.
/// The picture is fitted to the stage; the controls float over its lower edge.
private struct PreviewStage: View {
    let model: CameraModel
    @Binding var openParameter: ManualParameter?
    let onLooks: () -> Void
    let onMonitor: () -> Void
    let onSettings: () -> Void

    @Environment(\.argentDeviceHold) private var hold
    @Namespace private var glass
    /// Width divided by height of the picture as shown (portrait interface, so normally below 1).
    @State private var pictureAspect: CGFloat = 3.0 / 4.0
    @State private var pinchStartZoom: CGFloat?
    @State private var flashOpacity = 0.0

    var body: some View {
        GeometryReader { proxy in
            let stage = proxy.size
            let previewSize = CGSize(width: stage.width,
                                     height: min(stage.height, stage.width / max(pictureAspect, 0.2)))
            ZStack(alignment: .top) {
                preview(size: previewSize)
                    .frame(width: previewSize.width, height: previewSize.height)
                controls
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .frame(width: stage.width, height: stage.height, alignment: .top)
        }
        .task {
            await followPictureAspect()
        }
        .onChange(of: model.photoCount) { _, _ in
            flash()
        }
        .onChange(of: model.limits) { _, limits in
            closePanelIfUnsupported(limits)
        }
    }

    /// A control that the newly selected camera cannot offer should not stay open.
    private func closePanelIfUnsupported(_ limits: DeviceLimits) {
        switch openParameter {
        case .some(.shutter), .some(.iso):
            if !limits.supportsManualExposure { openParameter = nil }
        case .some(.focus):
            if !limits.supportsManualFocus { openParameter = nil }
        default:
            break
        }
    }

    // MARK: Picture

    private func preview(size: CGSize) -> some View {
        let rect = pictureFrame(in: size)
        return ZStack {
            CameraPreview(model: model)
            // Touches are taken here rather than by the Metal view underneath.
            Color.clear
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    model.focus(atViewPoint: tap.location, viewSize: size)
                })
                .simultaneousGesture(pinch)
                .accessibilityLabel("Viewfinder")
                .accessibilityHint("Double tap to focus at the centre")
            PreviewOverlayLayer(model: model, pictureRect: rect, hold: hold)
            Color.white
                .opacity(flashOpacity)
                .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
        }
    }

    /// Where the picture sits inside a preview view of the given size.
    private func pictureFrame(in size: CGSize) -> CGRect {
        if !model.usesSystemPreview {
            let rect = model.pictureRect(in: size)
            if rect.width > 1, rect.height > 1 { return rect }
        }
        // The system preview layer, or no frame has arrived yet: aspect-fit by the expected shape.
        return OverlayGeometry.fit(aspect: pictureAspect, in: CGRect(origin: .zero, size: size))
    }

    /// The renderer learns the picture's shape from the frames it is given, which the interface cannot observe,
    /// so the stage checks a few times a second and resizes the preview when the shape changes.
    private func followPictureAspect() async {
        while !Task.isCancelled {
            let aspect = currentPictureAspect()
            if abs(aspect - pictureAspect) > 0.002 {
                pictureAspect = aspect
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func currentPictureAspect() -> CGFloat {
        if model.usesSystemPreview {
            // The sensor stream is landscape; the portrait interface shows it turned.
            let width = CGFloat(model.streamHeight)
            let height = CGFloat(model.streamWidth)
            return width > 0 && height > 0 ? width / height : pictureAspect
        }
        let rect = model.pictureRect(in: CGSize(width: 1000, height: 1000))
        guard rect.width > 1, rect.height > 1 else { return pictureAspect }
        return rect.width / rect.height
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchStartZoom == nil {
                    pinchStartZoom = model.zoom
                    if model.zoomLocked {
                        model.showToast("Zoom stays at 1× while shooting RAW from the sensor.")
                    }
                }
                guard !model.zoomLocked, let start = pinchStartZoom else { return }
                model.setZoom(start * value.magnification)
            }
            .onEnded { _ in
                pinchStartZoom = nil
            }
    }

    private func flash() {
        flashOpacity = 0.5
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            withAnimation(.easeOut(duration: 0.25)) {
                flashOpacity = 0
            }
        }
    }

    // MARK: Floating controls

    private var controls: some View {
        GlassEffectContainer(spacing: 6) {
            VStack(spacing: 8) {
                if let toast = model.toast {
                    ToastBanner(text: toast)
                        .transition(.opacity)
                }
                if let parameter = openParameter {
                    ManualControlPanel(model: model, parameter: parameter)
                        .glassEffect(.regular, in: .rect(cornerRadius: 22))
                        .glassEffectID("panel", in: glass)
                } else {
                    LensRow(model: model)
                        .glassEffectID("lenses", in: glass)
                }
                ManualChipRow(model: model, open: $openParameter, namespace: glass)
                ToolRow(model: model, onLooks: onLooks, onMonitor: onMonitor, onSettings: onSettings)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .animation(.easeInOut(duration: 0.2), value: model.toast)
    }
}

// MARK: - Lenses

/// One button per lens on the side of the phone in use, and the zoom read-out.
private struct LensRow: View {
    let model: CameraModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(lenses) { lens in
                lensButton(lens)
            }
            zoomReadout
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
    }

    private var lenses: [LensDescriptor] {
        model.lenses.filter { $0.isFront == model.isFrontCamera }
    }

    private func lensButton(_ lens: LensDescriptor) -> some View {
        let isSelected = lens.id == model.lensID
        let canSwitch = model.recordingState == .idle
        return Button {
            model.selectLens(lens.id)
        } label: {
            Text(lens.label)
                .font(Theme.digits(isSelected ? 13 : 12))
                .foregroundStyle(isSelected ? Theme.amber : Color.white)
                .uprightGlyph()
                .frame(width: 40, height: 34)
                .background(Color.white.opacity(isSelected ? 0.16 : 0), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canSwitch && !isSelected)
        .opacity(canSwitch || isSelected ? 1 : 0.4)
        .accessibilityLabel("\(lens.label) lens")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Effective focal length (or the zoom factor when the focal length is unknown). Tap to return to 1×.
    private var zoomReadout: some View {
        Button {
            model.setZoom(1)
        } label: {
            HStack(spacing: 3) {
                if model.zoomLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 8, weight: .bold))
                }
                Text(zoomText)
                    .font(Theme.digits(11))
            }
            .foregroundStyle(model.zoom > 1.01 ? Theme.amber : Theme.secondary)
            .padding(.horizontal, 8)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.zoomLocked || model.zoom <= 1.01)
        .accessibilityLabel(model.zoomLocked ? "Zoom locked at 1 times" : "Zoom \(zoomText). Double tap to reset")
    }

    private var zoomText: String {
        let zoom = Double(model.zoom)
        if let focal = model.currentLens?.focalLength35, focal > 0 {
            return "\(Int((focal * zoom).rounded())) mm"
        }
        return String(format: "×%.1f", zoom)
    }
}

// MARK: - Tools

/// Looks, monitoring tools, the photo / video switch, flash or torch, and settings.
private struct ToolRow: View {
    let model: CameraModel
    let onLooks: () -> Void
    let onMonitor: () -> Void
    let onSettings: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            GlassIconButton(symbol: "camera.filters",
                            label: "Looks and film recipes",
                            isActive: model.look != .none,
                            action: onLooks)
            GlassIconButton(symbol: "viewfinder",
                            label: "Monitoring tools",
                            isActive: monitorIsActive,
                            action: onMonitor)
            Spacer(minLength: 0)
            ModeSwitch(model: model)
            Spacer(minLength: 0)
            lightButton
            GlassIconButton(symbol: "slider.horizontal.3",
                            label: model.mode == .video ? "Video settings" : "Photo settings",
                            action: onSettings)
        }
    }

    private var monitorIsActive: Bool {
        let tools = model.tools
        return tools.zebras || tools.falseColor || tools.focusPeaking || model.frameGuide != .none || model.showGrid
    }

    @ViewBuilder
    private var lightButton: some View {
        if model.mode == .photo {
            GlassIconButton(symbol: model.flash.symbol,
                            label: "Flash \(model.flash.rawValue)",
                            isActive: model.flash != .off,
                            isEnabled: model.photoCapabilities.supportsFlash,
                            action: cycleFlash)
        } else {
            GlassIconButton(symbol: model.torch ? "flashlight.on.fill" : "flashlight.off.fill",
                            label: model.torch ? "Torch on" : "Torch off",
                            isActive: model.torch,
                            isEnabled: model.limits.hasTorch,
                            action: { model.setTorch(!model.torch) })
        }
    }

    private func cycleFlash() {
        switch model.flash {
        case .off: model.flash = .auto
        case .auto: model.flash = .on
        case .on: model.flash = .off
        }
    }
}

/// PHOTO | VIDEO.
private struct ModeSwitch: View {
    let model: CameraModel
    @Namespace private var highlight

    var body: some View {
        let isLocked = model.recordingState != .idle
        HStack(spacing: 0) {
            ForEach(CaptureMode.allCases) { mode in
                segment(mode)
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .animation(.snappy(duration: 0.25), value: model.mode)
        .disabled(isLocked)
        .opacity(isLocked ? 0.45 : 1)
    }

    private func segment(_ mode: CaptureMode) -> some View {
        let isSelected = model.mode == mode
        return Button {
            model.selectMode(mode)
        } label: {
            Text(mode.label)
                .font(Theme.caps(11))
                .tracking(0.8)
                .foregroundStyle(isSelected ? Theme.amber : Color.white.opacity(0.75))
                .frame(width: 62, height: 34)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(Color.white.opacity(0.16))
                            .matchedGeometryEffect(id: "selection", in: highlight)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode == .photo ? "Photo mode" : "Video mode")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Bottom bar

/// Last capture, the shutter, and the front / back switch.
private struct BottomBar: View {
    let model: CameraModel
    let onShutter: () -> Void
    let onThumbnail: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            LastCaptureButton(model: model, action: onThumbnail)
                .frame(maxWidth: .infinity, alignment: .leading)
            ShutterButton(mode: model.mode,
                          recordingState: model.recordingState,
                          isEnabled: !model.isReconfiguring
                              && (!model.isInterrupted || model.recordingState == .recording),
                          action: onShutter)
            flipButton
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 28)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var canFlip: Bool {
        model.recordingState == .idle && model.lenses.contains { $0.isFront != model.isFrontCamera }
    }

    private var flipButton: some View {
        Button {
            model.flipCamera()
        } label: {
            Image(systemName: "camera.rotate")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white)
                .uprightGlyph()
                .frame(width: 50, height: 50)
                .background(Color.white.opacity(0.12), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canFlip)
        .opacity(canFlip ? 1 : 0.4)
        .accessibilityLabel(model.isFrontCamera ? "Switch to back camera" : "Switch to front camera")
    }
}

/// Thumbnail of the last photo (or the last clip's length). Opens the storage sheet, which says where it went.
private struct LastCaptureButton: View {
    let model: CameraModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white.opacity(0.1))
                picture
                if model.photosInFlight > 0 {
                    Color.black.opacity(0.35)
                    ProgressView()
                        .tint(.white)
                }
            }
            .frame(width: 50, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
            }
            .uprightGlyph()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var picture: some View {
        if model.mode == .video, let clip = model.lastClip {
            VStack(spacing: 2) {
                Image(systemName: "film")
                    .font(.system(size: 14, weight: .medium))
                Text(CameraModel.durationLabel(clip.duration))
                    .font(Theme.digits(10))
            }
            .foregroundStyle(.white)
        } else if let image = model.lastThumbnail {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFill()
                .frame(width: 50, height: 50)
        } else {
            Image(systemName: model.mode == .photo ? "photo" : "film")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Theme.faint)
        }
    }

    private var accessibilityText: String {
        if model.photosInFlight > 0 { return "Saving photo" }
        if model.mode == .video, let clip = model.lastClip {
            return "Last clip, \(CameraModel.durationLabel(clip.duration)). Opens storage"
        }
        return model.lastThumbnail == nil ? "No captures yet. Opens storage" : "Last photo. Opens storage"
    }
}
