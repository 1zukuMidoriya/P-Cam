import SwiftUI
import UIKit

/// Colours and type shared by the camera interface.
enum Theme {
    /// Marks values the user has taken manual control of, and active tools.
    static let amber = Color(red: 1.0, green: 0.71, blue: 0.24)
    /// Recording and clipping warnings only.
    static let record = Color(red: 1.0, green: 0.23, blue: 0.19)
    static let secondary = Color.white.opacity(0.62)
    static let faint = Color.white.opacity(0.3)
    /// Dark backing for read-outs that sit directly on the picture.
    static let scrim = Color.black.opacity(0.5)

    /// Small capital labels ("ISO", "SHUTTER").
    static func caps(_ size: CGFloat = 9) -> Font {
        .system(size: size, weight: .bold)
    }

    /// Read-outs whose digits must not jitter as they change.
    static func digits(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    /// Fully monospaced type for timecode.
    static func mono(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// How the phone is physically held. The interface itself stays portrait; glyphs and frame guides follow the hold.
enum DeviceHold: Equatable {
    case portrait
    /// Top of the phone to the user's left.
    case landscapeLeft
    /// Top of the phone to the user's right.
    case landscapeRight

    /// nil for face-up, face-down, upside-down and unknown, where the last hold should be kept.
    init?(_ orientation: UIDeviceOrientation) {
        switch orientation {
        case .portrait: self = .portrait
        case .landscapeLeft: self = .landscapeLeft
        case .landscapeRight: self = .landscapeRight
        default: return nil
        }
    }

    var isLandscape: Bool { self != .portrait }

    /// Rotation that keeps a glyph upright for the viewer.
    var glyphAngle: Angle {
        switch self {
        case .portrait: return .zero
        case .landscapeLeft: return .degrees(90)
        case .landscapeRight: return .degrees(-90)
        }
    }
}

private struct DeviceHoldKey: EnvironmentKey {
    static let defaultValue = DeviceHold.portrait
}

extension EnvironmentValues {
    var argentDeviceHold: DeviceHold {
        get { self[DeviceHoldKey.self] }
        set { self[DeviceHoldKey.self] = newValue }
    }
}

private struct UprightGlyphModifier: ViewModifier {
    @Environment(\.argentDeviceHold) private var hold

    func body(content: Content) -> some View {
        content
            .rotationEffect(hold.glyphAngle)
            .animation(.snappy(duration: 0.3), value: hold)
    }
}

extension View {
    /// Keeps an icon or short label upright for the viewer when the phone is turned on its side.
    func uprightGlyph() -> some View {
        modifier(UprightGlyphModifier())
    }
}

/// A round Liquid Glass button with a single symbol.
struct GlassIconButton: View {
    let symbol: String
    let label: String
    var isActive = false
    var isEnabled = true
    var size: CGFloat = 42
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .medium))
                .foregroundStyle(isActive ? Theme.amber : Color.white)
                .uprightGlyph()
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(Glass.regular.interactive(), in: .circle)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }
}

/// Text formatting for camera read-outs.
enum CameraReadout {
    /// "+0.7", "−1.3", "0.0".
    static func stops(_ value: Float) -> String {
        if abs(value) < 0.05 { return "0.0" }
        let magnitude = String(format: "%.1f", abs(value))
        return (value > 0 ? "+" : "−") + magnitude
    }

    /// "5600K", rounded to the nearest 10 K.
    static func kelvin(_ value: Float) -> String {
        "\(Int((value / 10).rounded()) * 10)K"
    }

    /// "+12", "−5", "0".
    static func signed(_ value: Int) -> String {
        if value == 0 { return "0" }
        return (value > 0 ? "+" : "−") + String(abs(value))
    }

    /// Lens position 0 (nearest) … 1 (farthest).
    static func focus(_ position: Float) -> String {
        position >= 0.995 ? "∞" : String(format: "%.2f", position)
    }

    /// "1 h 12 m", "42 min", "58 s".
    static func remaining(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0))
        if total >= 3600 {
            return "\(total / 3600) h \((total / 60) % 60) m"
        }
        if total >= 60 {
            return "\(total / 60) min"
        }
        return "\(total) s"
    }

    /// Index of the entry closest to `value`, compared in stops (log scale).
    static func nearestIndex(of value: Double, in values: [Double]) -> Int {
        guard !values.isEmpty, value > 0 else { return 0 }
        var best = 0
        var bestDistance = Double.infinity
        for (index, candidate) in values.enumerated() where candidate > 0 {
            let distance = abs(log2(candidate / value))
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        return best
    }
}
