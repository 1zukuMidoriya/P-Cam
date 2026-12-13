import SwiftUI

/// The shutter. A white disc in photo mode; a red disc that becomes a rounded square while recording.
struct ShutterButton: View {
    let mode: CaptureMode
    let recordingState: CameraModel.RecordingState
    var isEnabled = true
    let action: () -> Void

    private static let diameter: CGFloat = 76

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Color.white, lineWidth: 4)
                if isBusy {
                    ShutterSpinner()
                        .padding(-5)
                }
                ShutterCore(mode: mode, isRecording: showsStop)
            }
            .frame(width: ShutterButton.diameter, height: ShutterButton.diameter)
            .contentShape(Circle())
        }
        .buttonStyle(ShutterPressStyle())
        .disabled(!isEnabled || isBusy)
        .opacity(isEnabled ? 1 : 0.5)
        .animation(.snappy(duration: 0.25), value: recordingState)
        .animation(.snappy(duration: 0.25), value: mode)
        .accessibilityLabel(accessibilityText)
    }

    /// Waiting for the recorder to start or to finish writing.
    private var isBusy: Bool {
        recordingState == .starting || recordingState == .stopping
    }

    private var showsStop: Bool {
        mode == .video && recordingState != .idle
    }

    private var accessibilityText: String {
        if mode == .photo { return "Take photo" }
        return recordingState == .idle ? "Start recording" : "Stop recording"
    }
}

/// The filled centre of the shutter button.
private struct ShutterCore: View {
    let mode: CaptureMode
    let isRecording: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(mode == .photo ? Color.white : Theme.record)
            .frame(width: side, height: side)
    }

    private var side: CGFloat { isRecording ? 30 : 62 }
    private var cornerRadius: CGFloat { isRecording ? 7 : 31 }
}

/// A short arc circling the button while the recorder starts or stops.
private struct ShutterSpinner: View {
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.28)
            .stroke(Theme.amber, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
    }
}

private struct ShutterPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}
