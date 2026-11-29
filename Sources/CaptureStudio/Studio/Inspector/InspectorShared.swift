import SwiftUI
import AppKit

/// Curated font families (Core Text resolves by family name; unknown names
/// fall back to the system font).
let inspectorFontFamilies = [
    "Helvetica", "Helvetica Neue", "Arial", "Avenir Next",
    "Georgia", "Futura", "Menlo", "Times New Roman",
]

/// Common colors offered as one-tap swatches.
let inspectorBorderPresets = [
    "#FFFFFF", "#000000", "#FF3B30", "#FF9500",
    "#34C759", "#007AFF", "#AF52DE", "#8E8E93",
]

/// Shared section heading across all inspector panels (matches ZoomInspector).
@MainActor func inspectorHeading(_ title: String, _ systemImage: String) -> some View {
    Label(title, systemImage: systemImage)
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
}

/// Shared inline caption/explanation note across all inspector panels.
@MainActor func inspectorNote(_ text: String) -> some View {
    Text(text)
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
}

/// Shared empty-state prompt when a panel's prerequisites are not present.
@MainActor func inspectorEmptyState(_ text: String) -> some View {
    Text(text)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
}

/// Shared m:ss timestamp formatter for block headers.
func inspectorClock(_ t: Double) -> String {
    let s = Int(max(0, t).rounded(.down))
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// Shared labeled slider with an optional monospaced value readout.
@MainActor func inspectorSlider(_ title: String, readout: String? = nil,
                                value: Binding<Double>,
                                range: ClosedRange<Double>,
                                onEditingChanged: @escaping (Bool) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            if let readout {
                Text(readout)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        Slider(value: value, in: range, onEditingChanged: onEditingChanged)
    }
}

@MainActor func styleSlider(_ title: String, readout: String? = nil,
                            value: Binding<Double>,
                            range: ClosedRange<Double>, model: StudioModel) -> some View {
    inspectorSlider(title, readout: readout, value: value, range: range) { editing in
        if editing { model.beginStyleEdit() } else { model.endStyleEdit() }
    }
}

@MainActor func styleSliderText(_ title: String, readout: String? = nil,
                                value: Binding<Double>,
                                range: ClosedRange<Double>, model: StudioModel) -> some View {
    inspectorSlider(title, readout: readout, value: value, range: range) { editing in
        if !editing { model.commitTextEdit() }
    }
}

@MainActor func styleSliderSubtitle(_ title: String, readout: String? = nil,
                                    value: Binding<Double>,
                                    range: ClosedRange<Double>, model: StudioModel) -> some View {
    inspectorSlider(title, readout: readout, value: value, range: range) { editing in
        if !editing { model.commitSubtitleEdit() }
    }
}

@MainActor func volumeSlider(systemImage: String, help: String,
                  value: Binding<Double>,
                  range: ClosedRange<Double> = 0...1,
                  showPercent: Bool = false, fill: Bool = false, model: StudioModel) -> some View {
    HStack(spacing: 4) {
        Image(systemName: systemImage)
            .foregroundStyle(.secondary)
        Slider(value: value, in: range) { editing in
            if !editing { model.commitVolumeEdit() }
        }
        .frame(width: fill ? nil : 80)
        .controlSize(.small)
        .layoutPriority(1)
        if showPercent {
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
                .frame(width: 42, alignment: .trailing)
        }
    }
    .help(help)
}

/// Preset swatches + custom color picker shared across Text, Subtitles, Shape,
/// and Camera inspectors.
@MainActor func inspectorColorRow(_ title: String, hex: String,
                                  set: @escaping (String) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.caption).foregroundStyle(.secondary)
        FlowLayout(hSpacing: 6, vSpacing: 6) {
            ForEach(inspectorBorderPresets, id: \.self) { h in
                let selected = h.caseInsensitiveCompare(hex) == .orderedSame
                Circle()
                    .fill(Color(hexString: h))
                    .frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(.secondary.opacity(0.4), lineWidth: 0.5))
                    .overlay(Circle().strokeBorder(Color.accentColor,
                                                   lineWidth: selected ? 2.5 : 0).padding(-2))
                    .onTapGesture { set(h) }
            }
            ColorPicker("", selection: Binding(
                get: { Color(hexString: hex) },
                set: { set($0.hexString()) }
            ), supportsOpacity: false)
            .labelsHidden()
        }
    }
}

extension Color {
    /// Parses "#RRGGBB" (or "RRGGBB"); falls back to white.
    init(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0xFFFFFF
        self.init(.sRGB,
                  red: Double((v >> 16) & 0xFF) / 255,
                  green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255)
    }

    func hexString() -> String {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? .white
        let r = min(max(Int((ns.redComponent * 255).rounded()), 0), 255)
        let g = min(max(Int((ns.greenComponent * 255).rounded()), 0), 255)
        let b = min(max(Int((ns.blueComponent * 255).rounded()), 0), 255)
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
