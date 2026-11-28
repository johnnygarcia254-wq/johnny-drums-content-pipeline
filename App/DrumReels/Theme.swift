import SwiftUI

/// Drum Reels look (owner choice, 2026-11-27): black and bone base, red accent for controls and
/// processed audio, purple only for the original audio, green only for verified/reliable status.
enum Theme {
    static let ground = Color(hex: 0x0C0B0D)
    static let panel = Color(hex: 0x141117)
    static let surface = Color(hex: 0x1B1720)
    static let line = Color(hex: 0x241F29)
    static let outline = Color(hex: 0x332C3A)
    static let bone = Color(hex: 0xECE9E3)
    static let muted = Color(hex: 0xBCB8B1)
    static let red = Color(hex: 0xB3262E)
    static let redBright = Color(hex: 0xE5484D)
    static let purple = Color(hex: 0xB79AE0)
    static let purpleFill = Color(hex: 0x6B3FA0)
    static let ok = Color(hex: 0x8FD6A8)
    static let okText = Color(hex: 0x0F2A18)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Solid red button (primary action).
struct FilledButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .foregroundStyle(Color.white)
            .background(Theme.red.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 12))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Outlined button (secondary action).
struct OutlineButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.bone)
            .background(RoundedRectangle(cornerRadius: 12).fill(configuration.isPressed ? Theme.surface : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.outline, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Row of sub-tab pills at the top of a tool panel. The selected pill is solid red.
struct SubTabBar<Item: Identifiable & Hashable & RawRepresentable>: View where Item.RawValue == String {
    let items: [Item]
    @Binding var selection: Item

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    let isOn = item == selection
                    Button { selection = item } label: {
                        Text(item.rawValue)
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .foregroundStyle(isOn ? Color.white : Theme.muted)
                            .background(isOn ? Theme.red : Color.clear, in: Capsule())
                            .overlay(Capsule().stroke(isOn ? Theme.red : Theme.outline, lineWidth: 1))
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 2)
        }
    }
}

/// Label, red slider and value, one line.
struct SliderRow: View {
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let format: String

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 84, alignment: .leading)
            Slider(value: $value, in: range)
                .tint(Theme.redBright)
                .accessibilityLabel(label)
            Text(String(format: format, value))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.muted)
                .frame(width: 66, alignment: .trailing)
        }
        .frame(minHeight: 44)
    }
}

/// Label, red slider on a logarithmic frequency scale, and the value in Hz or kHz.
struct FrequencyRow: View {
    let label: String
    @Binding var hertz: Float
    let range: ClosedRange<Float>

    var body: some View {
        let logValue = Binding<Float>(get: { log10(max(hertz, 1)) }, set: { hertz = pow(10, $0) })
        HStack(spacing: 10) {
            Text(label)
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 84, alignment: .leading)
            Slider(value: logValue, in: log10(range.lowerBound)...log10(range.upperBound))
                .tint(Theme.redBright)
                .accessibilityLabel(label)
                .accessibilityValue(text)
            Text(text)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.muted)
                .frame(width: 66, alignment: .trailing)
        }
        .frame(minHeight: 44)
    }

    private var text: String {
        hertz >= 1000 ? String(format: "%.1f kHz", hertz / 1000) : String(format: "%.0f Hz", hertz)
    }
}

/// Label and red switch.
struct ToggleRow: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(label, isOn: $isOn)
            .font(.subheadline)
            .tint(Theme.red)
            .frame(minHeight: 44)
    }
}

// 2026-11-27 — Claude (Claude Code), owner-approved: new file for the chosen interface look
// (CapCut-style layout, black/bone, red accent, purple = original audio, green = reliable).
// 2026-11-28 — Claude (Claude Code), owner-approved: FrequencyRow (log-scale Hz slider) for detection filters.
