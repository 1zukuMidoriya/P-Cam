import SwiftUI

/// Where photos and clips are saved, how much room is left, and what this iPhone can do.
struct StorageSheet: View {
    let model: CameraModel

    init(model: CameraModel) {
        self.model = model
    }

    var body: some View {
        SheetScaffold("Storage") {
            Form {
                StorageDestinationSection(model: model)
                StorageSpaceSection(model: model)
                if let clip = model.lastClip {
                    StorageLastClipSection(clip: clip)
                }
                StorageDeviceSection(model: model)
            }
        }
    }
}

// MARK: Destination

private struct StorageDestinationSection: View {
    let model: CameraModel

    private var locked: Bool { model.recordingState != .idle }

    private func detail(_ drive: ExternalDrive) -> String {
        // The system reports a negative size when it cannot read the drive's capacity.
        var text = drive.freeBytes > 0 && drive.totalBytes > 0
            ? "\(CameraModel.bytesLabel(drive.freeBytes)) free of \(CameraModel.bytesLabel(drive.totalBytes))"
            : "Free space unknown"
        if !drive.isRecommendedForCapture {
            text += " · may be too slow for recording"
        }
        return text
    }

    private var footer: String {
        var lines: [String] = []
        if model.externalDrives.isEmpty {
            lines.append("A connected external drive appears here on iPhones that can record to one.")
        }
        if model.video.engine == .proResRAW {
            lines.append("ProRes RAW needs an external drive.")
        }
        lines.append("Anything Photos can't take, such as a CinemaDNG sequence, is kept in Argent's folder in the Files app.")
        return lines.joined(separator: "\n")
    }

    var body: some View {
        Section {
            SheetChoiceRow(title: "Photos",
                           subtitle: "Your photo library.",
                           isSelected: model.destination == .photoLibrary,
                           action: { model.selectDestination(.photoLibrary) },
                           accessory: { Image(systemName: "photo.on.rectangle").foregroundStyle(.secondary) })
            SheetChoiceRow(title: "Files",
                           subtitle: "Argent's folder in the Files app.",
                           isSelected: model.destination == .appDocuments,
                           action: { model.selectDestination(.appDocuments) },
                           accessory: { Image(systemName: "folder").foregroundStyle(.secondary) })
            ForEach(model.externalDrives) { drive in
                SheetChoiceRow(title: drive.name,
                               subtitle: detail(drive),
                               isSelected: model.destination == .external(drive.id),
                               action: { model.selectDestination(.external(drive.id)) },
                               accessory: { Image(systemName: "externaldrive").foregroundStyle(.secondary) })
            }
            if locked {
                SheetNotice(text: "The destination can't change while recording.", symbol: "lock.fill")
            }
        } header: {
            Text("Save To")
        } footer: {
            Text(footer)
        }
        .disabled(locked)
    }
}

// MARK: Space

private struct StorageSpaceSection: View {
    let model: CameraModel

    private var free: String {
        guard let bytes = model.freeBytes else { return "—" }
        return CameraModel.bytesLabel(bytes)
    }

    private var remaining: String {
        guard let seconds = model.remainingRecordingTime else { return "—" }
        return SheetFormat.longDuration(seconds)
    }

    var body: some View {
        Section {
            LabeledContent("Free Space") {
                Text(free).monospacedDigit()
            }
            if model.mode == .video {
                LabeledContent("Data Rate") {
                    Text("≈ " + SheetFormat.dataRate(model.videoBitrate)).monospacedDigit()
                }
                LabeledContent("Storage Used") {
                    Text(SheetFormat.perMinute(model.videoBitrate)).monospacedDigit()
                }
                LabeledContent("Recording Time Left") {
                    Text(remaining).monospacedDigit()
                }
            }
        } header: {
            Text("Space on \(model.destination.label)")
        } footer: {
            if model.mode == .video {
                Text("Estimated for \(model.video.codec.label) at the current resolution and frame rate.")
            }
        }
    }
}

// MARK: Last clip

private struct StorageLastClipSection: View {
    let clip: ClipSummary

    var body: some View {
        Section {
            LabeledContent("Name") {
                Text(clip.fileName)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent("Length") {
                Text(CameraModel.durationLabel(clip.duration)).monospacedDigit()
            }
            LabeledContent("Frames") {
                Text("\(clip.frames)").monospacedDigit()
            }
            LabeledContent("Dropped Frames") {
                Text("\(clip.droppedFrames)")
                    .monospacedDigit()
                    .foregroundStyle(clip.droppedFrames > 0 ? SheetStyle.accent : Color.secondary)
            }
            if let rate = clip.measuredFrameRate {
                LabeledContent("Delivered Frame Rate") {
                    Text(String(format: "%.2f fps", rate)).monospacedDigit()
                }
            }
            LabeledContent("Saved To") {
                Text(clip.destination.label)
            }
        } header: {
            Text("Last Clip")
        }
    }
}

// MARK: This iPhone

private struct StorageDeviceSection: View {
    let model: CameraModel

    private func hasNative(_ encoding: ColorEncoding) -> Bool {
        if model.encodings.contains(where: { $0.encoding == encoding && $0.authenticity == .native }) {
            return true
        }
        switch encoding {
        case .appleLog: return model.formats.contains { $0.supportsAppleLog }
        case .appleLog2: return model.formats.contains { $0.supportsAppleLog2 }
        default: return false
        }
    }

    private func logStatus(_ encoding: ColorEncoding) -> String {
        if hasNative(encoding) { return "Native" }
        if model.engines.contains(.sensorRAW) { return "From the sensor" }
        return "Not available"
    }

    private var photoRAW: String {
        let modes = model.photoCapabilities.rawModes
        switch (modes.contains(.bayer), modes.contains(.proRAW)) {
        case (true, true): return "RAW and ProRAW"
        case (true, false): return "RAW"
        case (false, true): return "ProRAW"
        case (false, false): return "Not available"
        }
    }

    private var lens: String {
        guard let lens = model.currentLens else { return "—" }
        var text = lens.label
        if let focal = lens.focalLength35 {
            text += String(format: " · %.0f mm", focal)
        }
        text += String(format: " · ƒ/%.1f", lens.aperture)
        return text
    }

    private var temperature: String {
        switch model.thermalState {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Too hot"
        @unknown default: return "—"
        }
    }

    private var temperatureColor: Color {
        switch model.thermalState {
        case .serious, .critical: return SheetStyle.accent
        default: return .secondary
        }
    }

    var body: some View {
        Section {
            LabeledContent("Camera") {
                Text(lens).monospacedDigit()
            }
            LabeledContent("Video Engines") {
                Text(model.engines.map(\.label).joined(separator: ", "))
            }
            LabeledContent("Apple Log") {
                Text(logStatus(.appleLog))
            }
            LabeledContent("Apple Log 2") {
                Text(logStatus(.appleLog2))
            }
            LabeledContent("ProRes RAW") {
                Text(model.engines.contains(.proResRAW) ? "Available" : "Not available")
            }
            LabeledContent("Photo RAW") {
                Text(photoRAW)
            }
            LabeledContent("External Recording") {
                Text(model.externalDrives.isEmpty ? "No drive connected" : "Drive connected")
            }
            LabeledContent("Temperature") {
                Text(temperature).foregroundStyle(temperatureColor)
            }
            LabeledContent("Battery") {
                Text("\(Int((model.batteryLevel * 100).rounded()))%").monospacedDigit()
            }
        } header: {
            Text("This iPhone")
        } footer: {
            Text("Shown for the selected camera and engine; other lenses and engines can differ. "
                 + "\"From the sensor\" means the Sensor RAW engine builds that log profile from raw sensor data.")
        }
    }
}
