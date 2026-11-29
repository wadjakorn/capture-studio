import SwiftUI

/// Single source of truth for the small "Soon" pill used on disabled
/// placeholder controls (e.g. StudioAppBar).
@MainActor func soonBadge(_ note: String = "Soon") -> some View {
    Text(note)
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 5).padding(.vertical, 1)
        .background(Capsule().fill(.quaternary))
        .foregroundStyle(.secondary)
}

private struct ComingSoonModifier: ViewModifier {
    let note: String
    func body(content: Content) -> some View {
        HStack(spacing: 6) {
            content
            soonBadge(note)
        }
        .disabled(true)
        .opacity(0.55)
        .help("Coming soon — not yet available")
    }
}

extension View {
    /// Render a control as a deliberate, disabled placeholder with a "Soon" tag.
    func comingSoon(_ note: String = "Soon") -> some View {
        modifier(ComingSoonModifier(note: note))
    }
}

/// THE standard inspector toggle row. All inspector toggles must use this so
/// every tab shares one layout: icon, then a label that WRAPS (never
/// truncates), then a fixed-width switch pinned to the right edge. This is
/// what keeps long labels — "Position on canvas", "Auto-wrap lines" — from
/// squeezing or misaligning the switch. Do not hand-roll a raw `Toggle` in
/// an inspector panel; add a case here instead if the layout ever needs to
/// change.
@MainActor func inspectorToggleRow(_ title: String, systemImage: String? = nil,
                                    isOn: Binding<Bool>) -> some View {
    HStack(alignment: .center, spacing: 8) {
        if let systemImage {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 20)
        }
        Text(title)
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 8)
        Toggle("", isOn: isOn)
            .labelsHidden()
            .toggleStyle(.switch)
    }
    .frame(maxWidth: .infinity)
}
