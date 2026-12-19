import SwiftUI

/// Icon buttons in pane headers: a 26 pt square hit target (the whole square is
/// clickable, not just the glyph) with a rounded highlight on hover and press,
/// so they read as buttons inside the draggable header.
struct PaneHeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PaneHeaderButtonBody(configuration: configuration)
    }
}

private struct PaneHeaderButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(hovering && isEnabled ? Color.primary : Color.secondary)
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.18 : hovering ? 0.1 : 0))
            )
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.93 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering = $0 }
            .animation(ArborMotion.micro, value: hovering)
            .animation(ArborMotion.micro, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PaneHeaderButtonStyle {
    static var paneHeader: PaneHeaderButtonStyle { PaneHeaderButtonStyle() }
}
