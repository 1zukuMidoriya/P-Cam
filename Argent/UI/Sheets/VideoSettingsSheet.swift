import SwiftUI

/// Everything about how video is recorded: engine, framing, frame rate, colour, codec, stabilisation and sound.
/// Changes apply to the camera immediately.
struct VideoSettingsSheet: View {
    let model: CameraModel

    init(model: CameraModel) {
        self.model = model
    }

    private var locked: Bool { model.recordingState != .idle }

    var body: some View {
        SheetScaffold("Video", isBusy: model.isReconfiguring) {
            Form {
                VideoSummarySection(model: model, locked: locked)
                VideoEngineSection(model: model, locked: locked)
                VideoFormatSection(model: model, locked: locked)
                VideoFrameRateSection(model: model, locked: locked)
                VideoColourSection(model: model, locked: locked)
                VideoCodecSection(model: model, locked: locked)
                VideoStabilisationSection(model: model, locked: locked)
                VideoAudioSection(model: model, locked: locked)
                VideoLookSection(model: model, locked: locked)
            }
        }
    }
}

// MARK: Summary

private struct VideoSummarySection: View {
    let model: CameraModel
    let locked: Bool

    private var headline: String {
        let format = model.currentFormat?.label ?? "\(model.recordWidth)×\(model.recordHeight)"
        return "\(format) · \(FrameRates.label(model.video.frameRate)) fps"
    }

    private var detail: String {
        var parts = [model.video.encoding.displayName, model.video.codec.label]
        if model.recordWidth > 0, model.recordHeight > 0 {
            parts.append("\(model.recordWidth)×\(model.recordHeight)")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline)
                    .font(.headline)
                    .monospacedDigit()
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.vertical, 2)
            if locked {
                SheetNotice(text: "Video settings are locked while recording.", symbol: "lock.fill")
            }
        }
    }
}

// MARK: Engine

private struct VideoEngineSection: View {
    let model: CameraModel
    let locked: Bool

    private func explanation(_ engine: VideoEngine) -> String {
        switch engine {
        case .native:
            return "Apple's image pipeline. Autofocus, stabilisation and high frame rates."
        case .sensorRAW:
            return "Log and CinemaDNG straight from the sensor, on every iPhone. Lower frame rates, 1× only; "
                + "focus and white balance lock while recording."
        case .proResRAW:
            return "Bayer sensor data in Apple ProRes RAW. Needs an external drive."
        }
    }

    var body: some View {
        Section {
            ForEach(model.engines) { engine in
                SheetChoiceRow(title: engine.label,
                               subtitle: explanation(engine),
                               isSelected: model.video.engine == engine) {
                    model.selectEngine(engine)
                }
            }
        } header: {
            Text("Engine")
        } footer: {
            Text("The engine decides where the picture comes from. Only engines this iPhone and lens support are listed.")
        }
        .disabled(locked)
    }
}

// MARK: Resolution and framing

private struct VideoFormatSection: View {
    let model: CameraModel
    let locked: Bool

    var body: some View {
        Section {
            ForEach(model.formats) { format in
                SheetChoiceRow(title: format.label,
                               subtitle: "\(format.dimensionsLabel) · \(format.aspectLabel)",
                               isSelected: model.video.formatID == format.id,
                               action: { model.selectFormat(format.id) },
                               accessory: {
                                   if format.isOpenGate {
                                       SheetTag(text: "OPEN GATE", color: SheetStyle.accent)
                                   }
                               })
            }
        } header: {
            Text("Resolution & Framing")
        } footer: {
            Text("Open gate records the full 4:3 sensor area, leaving room to reframe for any aspect ratio later.")
        }
        .disabled(locked)
    }
}

// MARK: Frame rate

private struct VideoFrameRateSection: View {
    let model: CameraModel
    let locked: Bool

    private var rates: [Double] {
        let current = model.video.frameRate
        if model.frameRates.contains(current) { return model.frameRates }
        return (model.frameRates + [current]).sorted()
    }

    private var selection: Binding<Double> {
        Binding(get: { model.video.frameRate }, set: { model.selectFrameRate($0) })
    }

    private var footer: String {
        if model.video.engine == .sensorRAW {
            return "Sensor RAW pulls full sensor frames one at a time. The rate this iPhone really sustains is "
                + "measured while recording and shown on screen; frames it can't deliver are left out, never faked."
        }
        return "Manual shutter keeps its angle when the frame rate changes."
    }

    var body: some View {
        Section {
            Picker("Frame Rate", selection: selection) {
                ForEach(rates, id: \.self) { rate in
                    Text("\(FrameRates.label(rate)) fps").tag(rate)
                }
            }
            .pickerStyle(.menu)
            .monospacedDigit()
        } footer: {
            Text(footer)
        }
        .disabled(locked)
    }
}

// MARK: Colour

private struct VideoColourSection: View {
    let model: CameraModel
    let locked: Bool

    private func tagColor(_ authenticity: LogAuthenticity) -> Color {
        switch authenticity {
        case .native: return .green
        case .transcoded: return .mint
        case .sensorRAW: return .cyan
        case .synthetic: return .secondary
        }
    }

    var body: some View {
        Section {
            ForEach(model.encodings) { option in
                let selected = model.video.encoding == option.encoding
                SheetChoiceRow(title: option.encoding.displayName,
                               subtitle: selected ? option.authenticity.explanation : nil,
                               isSelected: selected,
                               action: { model.selectEncoding(option.encoding) },
                               accessory: {
                                   SheetTag(text: option.authenticity.label, color: tagColor(option.authenticity))
                               })
            }
        } header: {
            Text("Colour")
        } footer: {
            Text("""
                 NATIVE: encoded by the iPhone's own image pipeline.
                 EXACT: transcoded — a mathematically exact re-encode of Apple Log scene data.
                 SENSOR: sensor-derived — built by Argent from raw sensor data.
                 SYNTH: synthetic — estimated from a tone-mapped picture; it has the curve but is not scene-accurate.
                 Picking a profile that would be synthetic moves to the Sensor RAW engine when it is available, \
                 unless you chose Native yourself.
                 """)
        }
        .disabled(locked)
    }
}

// MARK: Codec

private struct VideoCodecSection: View {
    let model: CameraModel
    let locked: Bool

    private func rate(_ codec: VideoCodec) -> Double {
        guard model.recordWidth > 0, model.recordHeight > 0 else { return 0 }
        return CodecSupport.megabitsPerSecond(codec, width: model.recordWidth, height: model.recordHeight,
                                              frameRate: model.video.frameRate)
    }

    private func detail(_ codec: VideoCodec) -> String {
        if codec == .cinemaDNG { return "One DNG per frame, plus WAV sound" }
        if codec.isProResRAW { return "Bayer RAW" }
        switch codec.chroma {
        case .s420: return "4:2:0 colour · smallest files"
        case .s422: return "4:2:2 colour"
        case .s444: return "4:4:4 colour"
        }
    }

    private var remaining: String {
        guard let seconds = model.remainingRecordingTime else { return "—" }
        return SheetFormat.longDuration(seconds)
    }

    var body: some View {
        Section {
            ForEach(model.codecs) { codec in
                SheetChoiceRow(title: codec.label,
                               subtitle: detail(codec),
                               isSelected: model.video.codec == codec,
                               action: { model.selectCodec(codec) },
                               accessory: {
                                   Text("≈ " + SheetFormat.dataRate(rate(codec)))
                                       .font(.footnote)
                                       .monospacedDigit()
                                       .foregroundStyle(.secondary)
                               })
            }
            .disabled(locked)
            LabeledContent("Storage Used") {
                Text(SheetFormat.perMinute(model.videoBitrate)).monospacedDigit()
            }
            LabeledContent("Time Remaining on \(model.destination.label)") {
                Text(remaining).monospacedDigit()
            }
        } header: {
            Text("Codec")
        } footer: {
            Text("Data rates are estimates for this resolution and frame rate. Only codecs this iPhone can encode are listed.")
        }
    }
}

// MARK: Stabilisation

private struct VideoStabilisationSection: View {
    let model: CameraModel
    let locked: Bool

    private var modes: [StabilizationMode] {
        let current = model.video.stabilization
        return model.stabilizationModes.contains(current) ? model.stabilizationModes : model.stabilizationModes + [current]
    }

    private var selection: Binding<StabilizationMode> {
        Binding(get: { model.video.stabilization }, set: { model.selectStabilization($0) })
    }

    private var available: Bool { model.stabilizationModes.contains { $0 != .off } }

    var body: some View {
        Section {
            Picker("Stabilisation", selection: selection) {
                ForEach(modes) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .disabled(locked || !available)
        } footer: {
            Text(available
                 ? "Stronger modes crop the picture slightly and add a short delay to the preview."
                 : "Not available with this engine, lens or format.")
        }
    }
}

// MARK: Audio

private struct VideoAudioSection: View {
    let model: CameraModel
    let locked: Bool

    private var recordsAudio: Binding<Bool> {
        Binding(get: { model.video.recordsAudio }, set: { model.setRecordsAudio($0) })
    }

    private var format: Binding<AudioFormat> {
        Binding(get: { model.video.audioFormat }, set: { model.selectAudioFormat($0) })
    }

    var body: some View {
        Section {
            Toggle("Record Sound", isOn: recordsAudio)
                .disabled(locked)
            Picker("Format", selection: format) {
                ForEach(AudioFormat.allCases) { format in
                    Text(format.label).tag(format)
                }
            }
            .pickerStyle(.segmented)
            .disabled(locked || !model.video.recordsAudio)
            if !model.microphoneAuthorized {
                SheetNotice(text: "Microphone access is off, so clips record without sound. You can allow it in Settings.",
                            symbol: "mic.slash.fill")
            }
        } header: {
            Text("Audio")
        } footer: {
            Text("PCM is uncompressed 24-bit sound for editing. AAC keeps files smaller.")
        }
    }
}

// MARK: Look

private struct VideoLookSection: View {
    let model: CameraModel
    let locked: Bool

    private var bake: Binding<Bool> {
        Binding(get: { model.bakeLook }, set: { model.setBakeLook($0) })
    }

    private var footer: String {
        if model.video.codec.isRAW {
            return "RAW recordings are never baked: the look is only shown on the monitor."
        }
        return "Off: the look is only shown on the monitor and the file is recorded clean, so log stays log. "
            + "On: the look is burned into the recording."
    }

    var body: some View {
        Section {
            LabeledContent("Current Look") {
                Text(model.look.name)
            }
            Toggle("Bake Look into Video", isOn: bake)
                .disabled(locked || model.video.codec.isRAW)
        } header: {
            Text("Look")
        } footer: {
            Text(footer)
        }
    }
}
