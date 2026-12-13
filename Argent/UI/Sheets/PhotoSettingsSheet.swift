import SwiftUI
import CoreMedia

/// What the shutter writes: RAW, the processed file and its bit depth, how it is developed, and the frame.
struct PhotoSettingsSheet: View {
    @Bindable var model: CameraModel

    init(model: CameraModel) {
        _model = Bindable(wrappedValue: model)
    }

    private var writesProcessedFile: Bool { model.photoFormat != .none }

    var body: some View {
        SheetScaffold("Photo", isBusy: model.isReconfiguring) {
            Form {
                PhotoSummarySection(model: model)
                PhotoRAWSection(model: model)
                PhotoFormatSection(model: model)
                if writesProcessedFile {
                    PhotoProcessingSection(model: model)
                }
                PhotoFrameSection(model: model)
                PhotoFlashSection(model: model)
            }
        }
    }
}

// MARK: Summary

private struct PhotoSummarySection: View {
    let model: CameraModel

    /// Single-exposure RAW reads the whole sensor, so it cannot be taken zoomed.
    private var zoomFixed: Bool {
        model.photoRAW == .bayer || (model.photoProcessing == .natural && model.photoFormat != .none)
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.photoSummary.isEmpty ? "—" : model.photoSummary)
                    .font(.headline)
                    .monospacedDigit()
                Text("\(model.photoResolutionLabel) · \(model.photoAspect.label) · \(model.look.name)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.vertical, 2)
            if zoomFixed {
                SheetNotice(text: "Zoom is fixed at 1×. RAW and Natural photos use one full-sensor exposure, "
                                + "which the camera only delivers unzoomed. Switch lenses to change the view.",
                            symbol: "lock.fill")
            }
        }
    }
}

// MARK: RAW

private struct PhotoRAWSection: View {
    @Bindable var model: CameraModel

    private var selection: Binding<PhotoRAWMode> {
        Binding(get: { model.photoRAW }, set: { model.selectPhotoRAW($0) })
    }

    private var hasBayer: Bool { model.photoCapabilities.rawModes.contains(.bayer) }
    private var hasProRAW: Bool { model.photoCapabilities.rawModes.contains(.proRAW) }

    private var footer: String {
        var lines: [String] = []
        if hasBayer {
            lines.append("RAW: one untouched sensor exposure in a DNG, with no Apple processing.")
        }
        if hasProRAW {
            lines.append("ProRAW: Apple's multi-frame fusion saved as a linear DNG.")
        } else if hasBayer {
            lines.append("ProRAW is not available on this iPhone or lens.")
        }
        if !hasBayer && !hasProRAW {
            lines.append("This camera does not offer RAW capture.")
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        Section {
            Picker("RAW", selection: selection) {
                ForEach(model.photoCapabilities.rawModes) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.photoCapabilities.rawModes.count < 2)
            if model.photoCapabilities.supportsJPEGXLCompressedRAW, model.photoRAW != .off {
                Toggle("Compress RAW with JPEG XL", isOn: $model.compressRAWWithJPEGXL)
            }
        } header: {
            Text("RAW")
        } footer: {
            Text(footer)
        }
    }
}

// MARK: Processed file

private struct PhotoFormatSection: View {
    @Bindable var model: CameraModel

    /// "None" (RAW only) is offered only when a RAW file is being written.
    private var formats: [PhotoProcessedFormat] {
        model.photoCapabilities.processedFormats.filter { $0 != .none || model.photoRAW != .off }
    }

    private var format: Binding<PhotoProcessedFormat> {
        Binding(get: { model.photoFormat }, set: { model.selectPhotoFormat($0) })
    }

    private var bitDepth: Binding<Int> {
        Binding(get: { model.photoBitDepth }, set: { model.selectPhotoBitDepth($0) })
    }

    private var isLossy: Bool {
        switch model.photoFormat {
        case .heif, .jpeg, .jpegXL: return true
        case .none, .tiff: return false
        }
    }

    private var footer: String {
        switch model.photoFormat {
        case .none: return "Only the RAW file is saved."
        case .heif: return "HEIF: small files, up to 10-bit."
        case .jpeg: return "JPEG: opens everywhere, always 8-bit."
        case .jpegXL: return "JPEG XL: better quality per byte, up to 16-bit. Not every app can open it yet."
        case .tiff: return "TIFF: lossless and large, up to 16-bit."
        }
    }

    var body: some View {
        Section {
            Picker("Format", selection: format) {
                ForEach(formats) { format in
                    Text(format == .none ? "RAW only" : format.label).tag(format)
                }
            }
            .pickerStyle(.segmented)
            if model.photoFormat.bitDepths.count > 1 {
                Picker("Bit Depth", selection: bitDepth) {
                    ForEach(model.photoFormat.bitDepths, id: \.self) { depth in
                        Text("\(depth)-bit").tag(depth)
                    }
                }
                .pickerStyle(.segmented)
            } else if let depth = model.photoFormat.bitDepths.first {
                LabeledContent("Bit Depth") {
                    Text("\(depth)-bit").monospacedDigit()
                }
            }
            if isLossy {
                PhotoQualityRow(quality: $model.photoQuality)
            }
        } header: {
            Text("Processed File")
        } footer: {
            Text(footer)
        }
    }
}

private struct PhotoQualityRow: View {
    @Binding var quality: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Quality")
                Spacer()
                Text("\(Int((quality * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $quality, in: 0.5...1.0, step: 0.01)
                .accessibilityLabel("Quality")
        }
        .padding(.vertical, 2)
    }
}

// MARK: Processing

private struct PhotoProcessingSection: View {
    let model: CameraModel

    var body: some View {
        Section {
            ForEach(PhotoProcessing.allCases) { processing in
                SheetChoiceRow(title: processing.label,
                               subtitle: processing.detail,
                               isSelected: model.photoProcessing == processing) {
                    model.selectPhotoProcessing(processing)
                }
            }
        } header: {
            Text("Processing")
        } footer: {
            Text("Your film recipe is applied on top of either. Sharpness, noise reduction and clarity from the recipe apply to photos.")
        }
    }
}

// MARK: Frame

private struct PhotoFrameSection: View {
    @Bindable var model: CameraModel

    private var options: [CMVideoDimensions] { model.photoCapabilities.maxDimensionOptions }

    /// nil stands for the largest size, which is the last option.
    private var resolution: Binding<Int?> {
        Binding(get: {
            if let index = model.photoResolutionIndex, index < options.count - 1 { return index }
            return nil
        }, set: { model.photoResolutionIndex = $0 })
    }

    private func label(_ dimensions: CMVideoDimensions) -> String {
        "\(dimensions.megapixelLabel) · \(dimensions.width)×\(dimensions.height)"
    }

    var body: some View {
        Section {
            Picker("Aspect", selection: $model.photoAspect) {
                ForEach(PhotoAspect.allCases) { aspect in
                    Text(aspect.label).tag(aspect)
                }
            }
            .pickerStyle(.segmented)
            if options.count > 1 {
                Picker("Resolution", selection: resolution) {
                    ForEach(Array(options.indices.dropLast()), id: \.self) { index in
                        Text(label(options[index])).tag(Int?.some(index))
                    }
                    if let largest = options.last {
                        Text(label(largest)).tag(Int?.none)
                    }
                }
                .pickerStyle(.menu)
                .monospacedDigit()
            } else {
                LabeledContent("Resolution") {
                    Text(model.photoResolutionLabel).monospacedDigit()
                }
            }
        } header: {
            Text("Frame")
        } footer: {
            Text("The aspect crops the processed photo. RAW files keep the full sensor area.")
        }
    }
}

// MARK: Flash

private struct PhotoFlashSection: View {
    @Bindable var model: CameraModel

    private func label(_ setting: FlashSetting) -> String {
        switch setting {
        case .off: return "Off"
        case .auto: return "Auto"
        case .on: return "On"
        }
    }

    var body: some View {
        Section {
            if model.photoCapabilities.supportsFlash {
                Picker("Flash", selection: $model.flash) {
                    ForEach(FlashSetting.allCases) { setting in
                        Text(label(setting)).tag(setting)
                    }
                }
                .pickerStyle(.segmented)
            } else {
                LabeledContent("Flash") {
                    Text("Not available on this camera")
                }
            }
        } header: {
            Text("Flash")
        }
    }
}
