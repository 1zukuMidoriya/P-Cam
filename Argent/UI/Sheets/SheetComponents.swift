import SwiftUI

// Building blocks shared by the settings sheets.

enum SheetStyle {
    /// Amber accent for selected and manual states.
    static let accent = Color(red: 1.0, green: 0.70, blue: 0.16)
}

/// Navigation chrome every settings sheet shares: an inline title, a Done button and a spinner while the
/// camera is being reconfigured.
struct SheetScaffold<Content: View>: View {
    private let title: String
    private let isBusy: Bool
    private let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    init(_ title: String, isBusy: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.isBusy = isBusy
        self.content = content
    }

    var body: some View {
        NavigationStack {
            content()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if isBusy {
                        ToolbarItem(placement: .topBarLeading) {
                            ProgressView()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            dismiss()
                        }
                    }
                }
        }
        .tint(SheetStyle.accent)
    }
}

/// A tappable row with a title, an optional explanation, an optional trailing accessory and a checkmark
/// when it is the current choice.
struct SheetChoiceRow<Accessory: View>: View {
    private let title: String
    private let subtitle: String?
    private let isSelected: Bool
    private let action: () -> Void
    private let accessory: () -> Accessory
    @Environment(\.isEnabled) private var isEnabled

    init(title: String,
         subtitle: String? = nil,
         isSelected: Bool,
         action: @escaping () -> Void,
         @ViewBuilder accessory: @escaping () -> Accessory) {
        self.title = title
        self.subtitle = subtitle
        self.isSelected = isSelected
        self.action = action
        self.accessory = accessory
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .foregroundStyle(isSelected ? SheetStyle.accent : Color.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                accessory()
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(SheetStyle.accent)
                    .opacity(isSelected ? 1 : 0)
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension SheetChoiceRow where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, isSelected: Bool, action: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, isSelected: isSelected, action: action) {
            EmptyView()
        }
    }
}

/// A small capsule label, e.g. "NATIVE" or "OPEN GATE".
struct SheetTag: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .monospaced()
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.16), in: Capsule())
    }
}

/// A labelled slider that snaps to steps and shows its value; the value turns amber away from neutral.
struct SheetSteppedSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var neutral: Double = 0
    let label: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(label(value))
                    .monospacedDigit()
                    .foregroundStyle(abs(value - neutral) < step / 2 ? Color.secondary : SheetStyle.accent)
            }
            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(label(value))
        }
        .padding(.vertical, 2)
    }
}

/// An inline note with an icon, for states the user should notice (locked settings, missing permission).
struct SheetNotice: View {
    let text: String
    var symbol: String = "info.circle"
    var color: Color = SheetStyle.accent

    var body: some View {
        Label {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(color)
        }
    }
}

/// Number formatting used across the sheets.
enum SheetFormat {
    /// "884 Mb/s", "1.3 Gb/s", or "—" when unknown.
    static func dataRate(_ megabitsPerSecond: Double) -> String {
        guard megabitsPerSecond > 0 else { return "—" }
        if megabitsPerSecond >= 1000 {
            return String(format: "%.1f Gb/s", megabitsPerSecond / 1000)
        }
        return String(format: megabitsPerSecond >= 100 ? "%.0f Mb/s" : "%.1f Mb/s", megabitsPerSecond)
    }

    /// Storage used by one minute at the given data rate, e.g. "6.6 GB/min".
    static func perMinute(_ megabitsPerSecond: Double) -> String {
        guard megabitsPerSecond > 0 else { return "—" }
        let bytes = megabitsPerSecond * 1_000_000 / 8 * 60
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) + "/min"
    }

    /// "2 h 14 min", "14 min", "45 s".
    static func longDuration(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0))
        let hours = total / 3600
        let minutes = (total / 60) % 60
        if hours > 0 { return "\(hours) h \(minutes) min" }
        if minutes > 0 { return "\(minutes) min" }
        return "\(total) s"
    }

    /// "+2", "−1.5", "0" with a true minus sign.
    static func signed(_ value: Double) -> String {
        let whole = value == value.rounded()
        let body = whole ? String(Int(abs(value))) : String(format: "%.1f", abs(value))
        if value > 0 { return "+" + body }
        if value < 0 { return "−" + body }
        return "0"
    }

    /// Exposure compensation in thirds of a stop: "+⅔ EV", "−1⅓ EV", "0 EV".
    static func thirds(_ count: Int) -> String {
        guard count != 0 else { return "0 EV" }
        let magnitude = abs(count)
        let whole = magnitude / 3
        let fraction = ["", "⅓", "⅔"][magnitude % 3]
        let body = whole > 0 ? "\(whole)\(fraction)" : fraction
        return (count > 0 ? "+" : "−") + body + " EV"
    }
}
