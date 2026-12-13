import SwiftUI

/// The camera parameters that have a chip and a dial.
enum ManualParameter: String, CaseIterable, Identifiable {
    case shutter, iso, ev, whiteBalance, focus

    var id: String { rawValue }
}

// MARK: - Chips

/// The row of parameter chips. Tapping one opens (or closes) its control above the row.
struct ManualChipRow: View {
    let model: CameraModel
    @Binding var open: ManualParameter?
    let namespace: Namespace.ID

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ManualParameter.allCases) { parameter in
                ManualChip(content: content(for: parameter),
                           isOpen: open == parameter,
                           action: { toggle(parameter) })
                    .glassEffectID(parameter.rawValue, in: namespace)
            }
        }
    }

    private func toggle(_ parameter: ManualParameter) {
        withAnimation(.snappy(duration: 0.28)) {
            open = open == parameter ? nil : parameter
        }
    }

    private func content(for parameter: ManualParameter) -> ManualChip.Content {
        switch parameter {
        case .shutter:
            let speed = CameraModel.shutterLabel(model.displayedShutter)
            let isVideo = model.mode == .video
            return ManualChip.Content(title: isVideo ? "ANGLE" : "SHUTTER",
                                      value: isVideo ? CameraModel.angleLabel(model.shutterAngle) : speed,
                                      detail: isVideo ? speed : nil,
                                      marker: model.exposureMode == .auto ? "A" : nil,
                                      isManual: model.exposureMode != .auto,
                                      isEnabled: model.limits.supportsManualExposure,
                                      spoken: isVideo ? "Shutter angle" : "Shutter speed")
        case .iso:
            return ManualChip.Content(title: "ISO",
                                      value: CameraModel.isoLabel(model.displayedISO),
                                      detail: nil,
                                      marker: model.exposureMode == .manual ? nil : "A",
                                      isManual: model.exposureMode == .manual,
                                      isEnabled: model.limits.supportsManualExposure,
                                      spoken: "ISO")
        case .ev:
            if model.exposureMode == .manual {
                // With shutter and ISO fixed there is nothing to bias; show the light meter instead.
                return ManualChip.Content(title: "METER",
                                          value: CameraReadout.stops(model.readout.exposureOffset),
                                          detail: nil,
                                          marker: nil,
                                          isManual: false,
                                          isEnabled: true,
                                          spoken: "Light meter")
            }
            return ManualChip.Content(title: "EV",
                                      value: CameraReadout.stops(model.bias),
                                      detail: nil,
                                      marker: nil,
                                      isManual: abs(model.bias) > 0.05,
                                      isEnabled: true,
                                      spoken: "Exposure compensation")
        case .whiteBalance:
            let tint = Int(model.displayedTint.rounded())
            let marker: String?
            switch model.whiteBalance {
            case .auto: marker = "A"
            case .locked: marker = "L"
            case .manual: marker = nil
            }
            return ManualChip.Content(title: "WB",
                                      value: CameraReadout.kelvin(model.displayedKelvin),
                                      detail: tint == 0 ? nil : "T " + CameraReadout.signed(tint),
                                      marker: marker,
                                      isManual: model.whiteBalance != .auto,
                                      isEnabled: true,
                                      spoken: "White balance")
        case .focus:
            let isManual = model.focusSetting == .manual
            return ManualChip.Content(title: "FOCUS",
                                      value: isManual ? CameraReadout.focus(model.lensPosition) : "AF",
                                      detail: isManual ? "MF" : nil,
                                      marker: isManual ? nil : "A",
                                      isManual: isManual,
                                      isEnabled: model.limits.supportsManualFocus,
                                      spoken: "Focus")
        }
    }
}

private struct ManualChip: View {
    struct Content {
        var title: String
        var value: String
        var detail: String?
        /// "A" for automatic, "L" for locked.
        var marker: String?
        var isManual: Bool
        var isEnabled: Bool
        var spoken: String
    }

    let content: Content
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                HStack(spacing: 3) {
                    Text(content.title)
                        .font(Theme.caps(8.5))
                        .tracking(0.6)
                        .foregroundStyle(Theme.secondary)
                    if let marker = content.marker {
                        Text(marker)
                            .font(Theme.caps(7.5))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 0.5)
                            .background(Theme.secondary, in: .rect(cornerRadius: 3))
                    }
                }
                Text(content.value)
                    .font(Theme.digits(15))
                    .foregroundStyle(content.isManual ? Theme.amber : Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(content.detail ?? " ")
                    .font(Theme.digits(9, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(isOpen ? Glass.regular.tint(Theme.amber.opacity(0.3)).interactive() : Glass.regular.interactive(),
                     in: .rect(cornerRadius: 16))
        .disabled(!content.isEnabled)
        .opacity(content.isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.spoken)
        .accessibilityValue(spokenValue)
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
    }

    private var spokenValue: String {
        var parts = [content.value]
        if let detail = content.detail { parts.append(detail) }
        if content.marker == "A" { parts.append("automatic") }
        if content.marker == "L" { parts.append("locked") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Panels

/// The control for one parameter, shown above the chips.
struct ManualControlPanel: View {
    let model: CameraModel
    let parameter: ManualParameter

    var body: some View {
        VStack(spacing: 8) {
            switch parameter {
            case .shutter: ShutterPanel(model: model)
            case .iso: ISOPanel(model: model)
            case .ev: ExposureBiasPanel(model: model)
            case .whiteBalance: WhiteBalancePanel(model: model)
            case .focus: FocusPanel(model: model)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }
}

/// AUTO / S / M.
private struct ExposureModePicker: View {
    let model: CameraModel

    var body: some View {
        let manual = model.limits.supportsManualExposure
        SegmentedChoice(options: ExposureMode.allCases.map { mode in
                            SegmentedChoice<ExposureMode>.Option(value: mode, label: mode.label, isEnabled: manual || mode == .auto)
                        },
                        selection: model.exposureMode,
                        onSelect: { model.setExposureMode($0) })
            .accessibilityLabel("Exposure mode")
    }
}

private struct ShutterPanel: View {
    let model: CameraModel

    var body: some View {
        let isVideo = model.mode == .video
        let speed = CameraModel.shutterLabel(model.displayedShutter)
        PanelHeader(title: isVideo ? "SHUTTER ANGLE" : "SHUTTER",
                    value: isVideo ? CameraModel.angleLabel(model.shutterAngle) : speed,
                    detail: isVideo ? speed : (model.exposureMode == .auto ? "auto" : nil)) {
            ExposureModePicker(model: model)
        }
        if isVideo {
            angleRuler
        } else {
            speedRuler
        }
    }

    /// Shutter angles the current frame rate and camera can produce.
    private var angles: [Double] {
        let rate = model.video.frameRate
        guard rate > 0 else { return [] }
        let limits = model.limits
        return CameraModel.shutterAngles.filter { angle in
            let seconds = angle / (360.0 * rate)
            return seconds >= limits.minShutter * 0.999 && seconds <= limits.maxShutter * 1.001
        }
    }

    @ViewBuilder
    private var angleRuler: some View {
        let values = angles
        if values.count > 1 {
            RulerDial(title: "Shutter angle",
                      count: values.count,
                      position: Double(CameraReadout.nearestIndex(of: model.shutterAngle, in: values)),
                      spacing: 50,
                      isEnabled: model.limits.supportsManualExposure,
                      isMajor: { _ in true },
                      label: { CameraModel.angleLabel(values[$0]) },
                      onChange: { model.setShutterAngle(values[$0]) })
        }
    }

    @ViewBuilder
    private var speedRuler: some View {
        let values = model.availableShutterSpeeds
        if values.count > 1 {
            RulerDial(title: "Shutter speed",
                      count: values.count,
                      position: Double(CameraReadout.nearestIndex(of: model.displayedShutter, in: values)),
                      spacing: 50,
                      isEnabled: model.limits.supportsManualExposure,
                      isMajor: { _ in true },
                      label: { CameraModel.shutterLabel(values[$0]) },
                      onChange: { model.setShutter(values[$0]) })
        }
    }
}

private struct ISOPanel: View {
    let model: CameraModel

    var body: some View {
        PanelHeader(title: "ISO",
                    value: CameraModel.isoLabel(model.displayedISO),
                    detail: model.exposureMode == .manual ? nil : "auto") {
            ExposureModePicker(model: model)
        }
        let values = model.availableISOStops
        if values.count > 1 {
            RulerDial(title: "ISO",
                      count: values.count,
                      position: Double(CameraReadout.nearestIndex(of: Double(model.displayedISO),
                                                                  in: values.map { Double($0) })),
                      spacing: 44,
                      isEnabled: model.limits.supportsManualExposure,
                      isMajor: { _ in true },
                      label: { CameraModel.isoLabel(values[$0]) },
                      onChange: { model.setISO(values[$0]) })
        }
    }
}

private struct ExposureBiasPanel: View {
    let model: CameraModel

    var body: some View {
        let isManual = model.exposureMode == .manual
        PanelHeader(title: "EXPOSURE COMPENSATION",
                    value: CameraReadout.stops(model.bias) + " EV",
                    detail: isManual ? "meter " + CameraReadout.stops(model.readout.exposureOffset) : nil) {
            Button("RESET") {
                model.setBias(0)
            }
            .font(Theme.caps(10))
            .tracking(0.5)
            .foregroundStyle(abs(model.bias) > 0.05 ? Theme.amber : Theme.faint)
            .buttonStyle(.plain)
            .disabled(abs(model.bias) <= 0.05)
        }
        // Thirds of a stop across the camera's range.
        let low = Int((model.limits.minBias * 3).rounded(.up))
        let high = Int((model.limits.maxBias * 3).rounded(.down))
        if high > low {
            RulerDial(title: "Exposure compensation",
                      count: high - low + 1,
                      position: Double(model.bias * 3) - Double(low),
                      spacing: 22,
                      isEnabled: true,
                      isMajor: { ($0 + low) % 3 == 0 },
                      label: { index in
                          let thirds = index + low
                          return thirds % 3 == 0 ? CameraReadout.signed(thirds / 3) : nil
                      },
                      onChange: { model.setBias(Float($0 + low) / 3) })
        }
        if isManual {
            Text("Compensation applies in AUTO and S. In M the meter shows how far you are from its reading.")
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WhiteBalancePanel: View {
    let model: CameraModel

    private static let kelvinLow = 2000
    private static let kelvinStep = 100
    private static let kelvinCount = 101
    private static let tintLow = -150
    private static let tintStep = 5
    private static let tintCount = 61

    var body: some View {
        let manual = model.limits.supportsManualWhiteBalance
        let tint = Int(model.displayedTint.rounded())
        PanelHeader(title: "WHITE BALANCE",
                    value: CameraReadout.kelvin(model.displayedKelvin),
                    detail: "tint " + CameraReadout.signed(tint)) {
            SegmentedChoice(options: [
                                SegmentedChoice<WhiteBalanceSetting>.Option(value: WhiteBalanceSetting.auto, label: "AUTO", isEnabled: true),
                                SegmentedChoice<WhiteBalanceSetting>.Option(value: WhiteBalanceSetting.locked, label: "LOCK", isEnabled: true),
                                SegmentedChoice<WhiteBalanceSetting>.Option(value: WhiteBalanceSetting.manual, label: "MANUAL", isEnabled: manual)
                            ],
                            selection: model.whiteBalance,
                            onSelect: { model.setWhiteBalance($0) })
                .accessibilityLabel("White balance mode")
        }
        RulerDial(title: "Colour temperature",
                  count: WhiteBalancePanel.kelvinCount,
                  position: kelvinPosition,
                  spacing: 10,
                  isEnabled: manual,
                  isMajor: { $0 % 5 == 0 },
                  label: { $0 % 5 == 0 ? String(WhiteBalancePanel.kelvinLow + $0 * WhiteBalancePanel.kelvinStep) : nil },
                  onChange: { setKelvin(Float(WhiteBalancePanel.kelvinLow + $0 * WhiteBalancePanel.kelvinStep)) })
        RulerDial(title: "Tint",
                  count: WhiteBalancePanel.tintCount,
                  position: tintPosition,
                  spacing: 10,
                  isEnabled: manual,
                  isMajor: { $0 % 10 == 0 },
                  label: { $0 % 10 == 0 ? CameraReadout.signed(WhiteBalancePanel.tintLow + $0 * WhiteBalancePanel.tintStep) : nil },
                  onChange: { setTint(Float(WhiteBalancePanel.tintLow + $0 * WhiteBalancePanel.tintStep)) })
        presets
            .disabled(!manual)
            .opacity(manual ? 1 : 0.35)
    }

    private var kelvinPosition: Double {
        let raw = (Double(model.displayedKelvin) - Double(WhiteBalancePanel.kelvinLow)) / Double(WhiteBalancePanel.kelvinStep)
        return min(max(raw, 0), Double(WhiteBalancePanel.kelvinCount - 1))
    }

    private var tintPosition: Double {
        let raw = (Double(model.displayedTint) - Double(WhiteBalancePanel.tintLow)) / Double(WhiteBalancePanel.tintStep)
        return min(max(raw, 0), Double(WhiteBalancePanel.tintCount - 1))
    }

    /// Taking over from automatic starts from what the camera had chosen for the other axis.
    private func setKelvin(_ kelvin: Float) {
        if model.whiteBalance == .manual {
            model.setWhiteBalance(.manual, kelvin: kelvin)
        } else {
            model.setWhiteBalance(.manual, kelvin: kelvin, tint: model.readout.tint)
        }
    }

    private func setTint(_ tint: Float) {
        if model.whiteBalance == .manual {
            model.setWhiteBalance(.manual, tint: tint)
        } else {
            model.setWhiteBalance(.manual, kelvin: model.readout.kelvin, tint: tint)
        }
    }

    private var presets: some View {
        HStack(spacing: 6) {
            ForEach(WhiteBalancePreset.all) { preset in
                Button {
                    model.setWhiteBalance(.manual, kelvin: preset.kelvin, tint: 0)
                } label: {
                    Image(systemName: preset.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isSelected(preset) ? Theme.amber : Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(Color.white.opacity(isSelected(preset) ? 0.18 : 0.08), in: .rect(cornerRadius: 9))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(preset.label), \(Int(preset.kelvin)) kelvin")
            }
        }
    }

    private func isSelected(_ preset: WhiteBalancePreset) -> Bool {
        model.whiteBalance == .manual && abs(model.kelvin - preset.kelvin) < 50 && abs(model.tint) < 2.5
    }
}

private struct FocusPanel: View {
    let model: CameraModel

    var body: some View {
        let manual = model.limits.supportsManualFocus
        let isManual = model.focusSetting == .manual
        let position = isManual ? model.lensPosition : model.readout.lensPosition
        PanelHeader(title: "FOCUS",
                    value: isManual ? CameraReadout.focus(position) : "AF",
                    detail: isManual ? "manual" : (model.readout.isAdjustingFocus ? "focusing…" : nil)) {
            HStack(spacing: 8) {
                peakingButton
                SegmentedChoice(options: [
                                    SegmentedChoice<FocusSetting>.Option(value: FocusSetting.auto, label: "AF", isEnabled: true),
                                    SegmentedChoice<FocusSetting>.Option(value: FocusSetting.manual, label: "MF", isEnabled: manual)
                                ],
                                selection: model.focusSetting,
                                onSelect: { model.setFocusSetting($0) })
                    .accessibilityLabel("Focus mode")
            }
        }
        RulerDial(title: "Focus distance",
                  count: 101,
                  position: Double(min(max(position, 0), 1)) * 100,
                  spacing: 8,
                  isEnabled: manual,
                  isMajor: { $0 % 10 == 0 },
                  label: { index in
                      if index == 0 { return "NEAR" }
                      if index == 100 { return "∞" }
                      return index % 10 == 0 ? String(format: "%.1f", Double(index) / 100) : nil
                  },
                  onChange: { model.setLensPosition(Float($0) / 100) })
    }

    /// Focus peaking is most useful while pulling focus by hand, so its switch lives here too.
    private var peakingButton: some View {
        let isOn = model.tools.focusPeaking
        return Button {
            model.tools.focusPeaking.toggle()
        } label: {
            Text("PEAK")
                .font(Theme.caps(10))
                .tracking(0.5)
                .foregroundStyle(isOn ? Color.black : Color.white)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(isOn ? Theme.amber : Color.white.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Focus peaking")
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

// MARK: - Shared pieces

/// Title and large read-out on the left, mode controls on the right.
private struct PanelHeader<Trailing: View>: View {
    let title: String
    let value: String
    let detail: String?
    let trailing: Trailing

    init(title: String, value: String, detail: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.value = value
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(Theme.caps(9))
                    .tracking(0.8)
                    .foregroundStyle(Theme.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(value)
                        .font(Theme.digits(24))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let detail {
                        Text(detail)
                            .font(Theme.digits(11, weight: .medium))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

/// A compact segmented control.
struct SegmentedChoice<Value: Hashable>: View {
    struct Option {
        let value: Value
        let label: String
        var isEnabled = true
    }

    let options: [Option]
    let selection: Value
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                segment(options[index])
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.1), in: Capsule())
    }

    private func segment(_ option: Option) -> some View {
        let isSelected = option.value == selection
        return Button {
            onSelect(option.value)
        } label: {
            Text(option.label)
                .font(Theme.caps(10))
                .tracking(0.5)
                .foregroundStyle(isSelected ? Color.black : Color.white)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(isSelected ? Theme.amber : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!option.isEnabled)
        .opacity(option.isEnabled ? 1 : 0.35)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A horizontal ruler scrubbed by dragging: the scale slides under a fixed pointer and clicks at each step.
/// Positions are step indices `0 ..< count`; the caller maps them to real values.
struct RulerDial: View {
    /// Spoken name for accessibility.
    let title: String
    let count: Int
    /// Where the pointer is, in steps. May fall between steps when the camera reports an in-between value.
    let position: Double
    /// Points between neighbouring steps.
    var spacing: CGFloat = 12
    var isEnabled = true
    let isMajor: (Int) -> Bool
    /// Text under a tick, or nil for none.
    let label: (Int) -> String?
    let onChange: (Int) -> Void

    @State private var dragOrigin: Double?
    @State private var livePosition: Double?
    @State private var lastIndex: Int?
    @State private var detents = 0

    var body: some View {
        let shown = livePosition ?? position
        let count = self.count
        let spacing = self.spacing
        let isMajor = self.isMajor
        let label = self.label
        Canvas { context, size in
            guard count > 0, spacing > 0 else { return }
            let centre = size.width / 2
            let reach = Double(centre / spacing) + 1
            let first = max(0, Int((shown - reach).rounded(.down)))
            let last = min(count - 1, Int((shown + reach).rounded(.up)))
            guard first <= last else { return }
            for index in first...last {
                let x = centre + CGFloat(Double(index) - shown) * spacing
                let major = isMajor(index)
                let tick = CGRect(x: x - 0.75, y: 6, width: 1.5, height: major ? 14 : 7)
                context.fill(Path(roundedRect: tick, cornerRadius: 0.75),
                             with: .color(.white.opacity(major ? 0.9 : 0.4)))
                if let text = label(index) {
                    context.draw(Text(text)
                                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                                    .foregroundStyle(Color.white.opacity(0.75)),
                                 at: CGPoint(x: x, y: 33),
                                 anchor: .center)
                }
            }
        }
        .frame(height: 44)
        .mask { RulerDial.edgeFade }
        .overlay(alignment: .top) {
            Capsule()
                .fill(Theme.amber)
                .frame(width: 2.5, height: 24)
        }
        .contentShape(Rectangle())
        .gesture(scrub)
        .sensoryFeedback(.selection, trigger: detents)
        .opacity(isEnabled ? 1 : 0.35)
        .allowsHitTesting(isEnabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(label(currentIndex) ?? String(currentIndex))
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            switch direction {
            case .increment: step(by: 1)
            case .decrement: step(by: -1)
            @unknown default: break
            }
        }
    }

    private static var edgeFade: LinearGradient {
        LinearGradient(stops: [
            Gradient.Stop(color: .clear, location: 0),
            Gradient.Stop(color: .black, location: 0.18),
            Gradient.Stop(color: .black, location: 0.82),
            Gradient.Stop(color: .clear, location: 1)
        ], startPoint: .leading, endPoint: .trailing)
    }

    private var currentIndex: Int {
        min(max(Int(position.rounded()), 0), max(count - 1, 0))
    }

    private func step(by delta: Int) {
        let next = min(max(currentIndex + delta, 0), max(count - 1, 0))
        if next != currentIndex {
            onChange(next)
        }
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { gesture in
                guard count > 0, spacing > 0 else { return }
                let origin: Double
                if let dragOrigin {
                    origin = dragOrigin
                } else {
                    origin = position
                    dragOrigin = position
                    lastIndex = currentIndex
                }
                // Dragging left brings higher values under the pointer.
                let raw = origin - Double(gesture.translation.width / spacing)
                let clamped = min(max(raw, 0), Double(count - 1))
                livePosition = clamped
                let index = Int(clamped.rounded())
                if index != lastIndex {
                    lastIndex = index
                    detents += 1
                    onChange(index)
                }
            }
            .onEnded { _ in
                dragOrigin = nil
                livePosition = nil
                lastIndex = nil
            }
    }
}
