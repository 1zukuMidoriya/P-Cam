import SwiftUI

/// On-screen aids: exposure and focus tools, how the picture is viewed, composition guides and scopes.
/// None of them is ever recorded.
struct MonitorSheet: View {
    @Bindable var model: CameraModel

    init(model: CameraModel) {
        _model = Bindable(wrappedValue: model)
    }

    var body: some View {
        SheetScaffold("Monitor") {
            Form {
                if model.usesSystemPreview {
                    Section {
                        SheetNotice(text: "ProRes RAW shows the system preview, so zebras, false colour, focus peaking, "
                                        + "view assist, de-squeeze and scopes are unavailable in this mode.")
                    }
                }
                MonitorExposureSection(model: model)
                MonitorFocusSection(model: model)
                MonitorViewSection(model: model)
                MonitorCompositionSection(model: model)
                MonitorScopesSection(model: model)
            }
        }
    }
}

// MARK: Exposure

private struct MonitorExposureSection: View {
    @Bindable var model: CameraModel

    private var zebraLevel: Binding<Double> {
        Binding(get: { Double(model.tools.zebraLevel) },
                set: { model.tools.zebraLevel = Float($0) })
    }

    var body: some View {
        Section {
            Toggle("Zebras", isOn: $model.tools.zebras)
            if model.tools.zebras {
                SheetSteppedSlider(title: "Zebra Level", value: zebraLevel, range: 0.5...1.0, step: 0.01,
                                   neutral: -1,
                                   label: { "\(Int(($0 * 100).rounded()))%" })
            }
            Toggle("False Colour", isOn: $model.tools.falseColor)
            if model.tools.falseColor {
                MonitorFalseColourLegend()
            }
        } header: {
            Text("Exposure")
        } footer: {
            Text("Zebras stripe everything at or above the level, measured on the monitor picture. "
                 + "False colour repaints the picture by brightness so exposure can be read at a glance.")
        }
        .disabled(model.usesSystemPreview)
    }
}

/// The bands the preview shader paints, in the same colours.
private struct MonitorFalseColourLegend: View {
    private struct Band: Identifiable {
        let id: Int
        let color: Color
        let range: String
        let meaning: String
    }

    private let bands: [Band] = [
        Band(id: 0, color: Color(red: 1.0, green: 0.05, blue: 0.05), range: "99–100%", meaning: "Clipped"),
        Band(id: 1, color: Color(red: 1.0, green: 0.95, blue: 0.15), range: "93–99%", meaning: "Near clipping"),
        Band(id: 2, color: Color(red: 1.0, green: 0.55, blue: 0.70), range: "52–58%", meaning: "Light skin"),
        Band(id: 3, color: Color(red: 0.15, green: 0.80, blue: 0.20), range: "35–45%", meaning: "Middle grey"),
        Band(id: 4, color: Color(red: 0.05, green: 0.25, blue: 0.95), range: "2–10%", meaning: "Underexposed"),
        Band(id: 5, color: Color(red: 0.45, green: 0.0, blue: 0.60), range: "0–2%", meaning: "Crushed black")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(bands) { band in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(band.color)
                        .frame(width: 22, height: 12)
                    Text(band.meaning)
                        .font(.footnote)
                    Spacer()
                    Text(band.range)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Text("Everything else stays grey.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Focus

private struct MonitorFocusSection: View {
    @Bindable var model: CameraModel

    var body: some View {
        Section {
            Toggle("Focus Peaking", isOn: $model.tools.focusPeaking)
        } header: {
            Text("Focus")
        } footer: {
            Text("Outlines sharp edges: red where detail is in focus, green where it is sharpest.")
        }
        .disabled(model.usesSystemPreview)
    }
}

// MARK: View

private struct MonitorViewSection: View {
    @Bindable var model: CameraModel

    private let squeezeFactors: [Float] = [1, 1.33, 1.5, 1.8, 2]

    /// Snaps to the listed factor nearest the stored one so the picker always has a matching tag.
    private var desqueeze: Binding<Float> {
        Binding(get: {
            let current = model.tools.desqueeze
            return squeezeFactors.min { abs($0 - current) < abs($1 - current) } ?? 1
        }, set: { model.tools.desqueeze = $0 })
    }

    private func label(_ factor: Float) -> String {
        factor == 1 ? "Off" : String(format: "%g×", Double(factor))
    }

    var body: some View {
        Section {
            Toggle("View Assist", isOn: $model.tools.viewAssist)
            Picker("Anamorphic De-squeeze", selection: desqueeze) {
                ForEach(squeezeFactors, id: \.self) { factor in
                    Text(label(factor)).tag(factor)
                }
            }
            .pickerStyle(.menu)
            .monospacedDigit()
        } header: {
            Text("View")
        } footer: {
            Text("View Assist shows log through a normal-contrast conversion with your look on top. Turn it off to "
                 + "see the flat signal exactly as recorded. De-squeeze stretches the preview for anamorphic lenses; "
                 + "the recording is left squeezed.")
        }
        .disabled(model.usesSystemPreview)
    }
}

// MARK: Composition

private struct MonitorCompositionSection: View {
    @Bindable var model: CameraModel

    var body: some View {
        Section {
            Toggle("Grid", isOn: $model.showGrid)
            Picker("Frame Guide", selection: $model.frameGuide) {
                ForEach(FrameGuide.allCases) { guide in
                    Text(guide.label).tag(guide)
                }
            }
            .pickerStyle(.menu)
            .monospacedDigit()
        } header: {
            Text("Composition")
        } footer: {
            Text("Frame guides mark another aspect ratio inside the picture, handy when shooting open gate for a "
                 + "later crop.")
        }
    }
}

// MARK: Scopes

private struct MonitorScopesSection: View {
    @Bindable var model: CameraModel

    var body: some View {
        Section {
            Toggle("Histogram", isOn: $model.showHistogram)
                .disabled(model.usesSystemPreview)
            Toggle("Waveform", isOn: $model.showWaveform)
                .disabled(model.usesSystemPreview)
            Toggle("Audio Meters", isOn: $model.showAudioMeters)
        } header: {
            Text("Scopes")
        } footer: {
            Text("The histogram shows how much of the picture sits at each brightness. The waveform shows the same "
                 + "from left to right across the frame.")
        }
    }
}
