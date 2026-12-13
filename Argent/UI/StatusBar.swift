import SwiftUI
import UIKit

/// The two status lines above the picture: recording state and system read-outs, then the format summary.
struct StatusBarView: View {
    let model: CameraModel
    let onFormat: () -> Void
    let onStorage: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                RecordingIndicator(model: model)
                Spacer(minLength: 4)
                StatusWarnings(model: model)
                StorageReadout(model: model, action: onStorage)
                BatteryReadout(level: model.batteryLevel)
            }
            .frame(height: 22)
            FormatSummaryButton(model: model, action: onFormat)
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }
}

// MARK: Recording

/// REC dot and running timecode while recording; "STBY" in video mode otherwise.
private struct RecordingIndicator: View {
    let model: CameraModel

    var body: some View {
        if model.isRecording {
            HStack(spacing: 6) {
                BlinkingDot()
                Text(model.timecode)
                    .font(Theme.mono(15))
                    .foregroundStyle(.white)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recording")
            .accessibilityValue(CameraModel.durationLabel(model.recordingDuration))
        } else if model.mode == .video {
            Text(model.recordingState == .starting ? "REC…" : "STBY")
                .font(Theme.caps(11))
                .tracking(1)
                .foregroundStyle(Theme.secondary)
        }
    }
}

private struct BlinkingDot: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let lit = Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            Circle()
                .fill(Theme.record)
                .frame(width: 9, height: 9)
                .opacity(lit ? 1 : 0.35)
        }
    }
}

// MARK: Warnings

/// Dropped frames, the delivered frame rate of the Sensor RAW engine, and heat.
private struct StatusWarnings: View {
    let model: CameraModel

    var body: some View {
        HStack(spacing: 8) {
            if model.droppedFrames > 0, model.recordingState != .idle {
                Text("DROP \(model.droppedFrames)")
                    .font(Theme.digits(10, weight: .bold))
                    .foregroundStyle(Theme.record)
                    .accessibilityLabel("\(model.droppedFrames) dropped frames")
            }
            if let rate = model.measuredFrameRate, model.recordingState != .idle {
                Text(String(format: "%.1f fps", rate))
                    .font(Theme.digits(10, weight: .bold))
                    .foregroundStyle(rate < model.video.frameRate * 0.97 ? Theme.amber : Theme.secondary)
                    .accessibilityLabel(String(format: "Delivering %.1f frames per second", rate))
            }
            if model.thermalState == .serious || model.thermalState == .critical {
                Image(systemName: "thermometer.high")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.thermalState == .critical ? Theme.record : Theme.amber)
                    .accessibilityLabel(model.thermalState == .critical ? "iPhone is very hot" : "iPhone is hot")
            }
        }
    }
}

// MARK: Storage

/// Where captures go and how much room is left. Opens the storage sheet.
private struct StorageReadout: View {
    let model: CameraModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(text)
                    .font(Theme.digits(11))
            }
            .foregroundStyle(isLow ? Theme.amber : Color.white)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Storage: \(model.destination.label), \(text) left")
    }

    private var symbol: String {
        switch model.destination {
        case .photoLibrary: return "photo.on.rectangle"
        case .appDocuments: return "folder"
        case .external: return "externaldrive"
        }
    }

    private var text: String {
        if model.mode == .video, let seconds = model.remainingRecordingTime {
            return CameraReadout.remaining(seconds)
        }
        if let free = model.freeBytes {
            return CameraModel.bytesLabel(free)
        }
        return model.destination.label
    }

    private var isLow: Bool {
        if model.mode == .video, let seconds = model.remainingRecordingTime {
            return seconds < 120
        }
        if let free = model.freeBytes {
            return free < 1_000_000_000
        }
        return false
    }
}

// MARK: Battery

private struct BatteryReadout: View {
    let level: Float

    var body: some View {
        HStack(spacing: 3) {
            Text("\(percent)%")
                .font(Theme.digits(11))
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
        }
        .foregroundStyle(percent <= 10 ? Theme.amber : Color.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery \(percent) percent")
    }

    private var percent: Int {
        Int((min(max(level, 0), 1) * 100).rounded())
    }

    private var symbol: String {
        switch percent {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}

// MARK: Format summary

/// One-line summary of what will be recorded. Opens the settings sheet for the current mode.
private struct FormatSummaryButton: View {
    let model: CameraModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if model.mode == .video, model.video.engine != .native {
                    EngineBadge(text: model.video.engine.label.uppercased())
                }
                ViewThatFits(in: .horizontal) {
                    summaryText(full)
                    summaryText(compact)
                        .minimumScaleFactor(0.7)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 2)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .accessibilityLabel("Format: \(full). Opens \(model.mode == .video ? "video" : "photo") settings")
    }

    private func summaryText(_ text: String) -> some View {
        Text(text)
            .font(Theme.digits(12))
            .foregroundStyle(.white)
            .lineLimit(1)
    }

    private var resolution: String {
        if let format = model.currentFormat { return format.label }
        if model.recordWidth > 0, model.recordHeight > 0 {
            return "\(model.recordWidth)×\(model.recordHeight)"
        }
        return "—"
    }

    private var full: String {
        if model.mode == .photo {
            return "\(model.photoSummary) · \(model.photoResolutionLabel)"
        }
        return [resolution,
                FrameRates.label(model.video.frameRate) + " fps",
                model.video.encoding.displayName,
                model.video.codec.label].joined(separator: " · ")
    }

    private var compact: String {
        if model.mode == .photo {
            return "\(model.photoSummary) · \(model.photoResolutionLabel)"
        }
        return [resolution,
                FrameRates.label(model.video.frameRate),
                model.video.encoding.shortName,
                model.video.codec.shortLabel].joined(separator: " · ")
    }
}

private struct EngineBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.caps(8.5))
            .tracking(0.5)
            .foregroundStyle(.black)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Theme.amber, in: .rect(cornerRadius: 4))
    }
}
