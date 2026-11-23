import SwiftUI

/// Liquid Glass adapter (docs/LIQUID_GLASS.md). The package still targets macOS 15, so every
/// glass use goes through here: macOS 26+ gets real glass, older systems get the previous
/// opaque card with a hairline border and shadow.
extension View {
    /// A floating card surface: overlays, popovers, banners. Not for content such as panes.
    func arborFloatingCard(cornerRadius: CGFloat = 12, shadow: Double = 0.2) -> some View {
        modifier(FloatingCard(cornerRadius: cornerRadius, shadow: shadow))
    }
}

private struct FloatingCard: ViewModifier {
    let cornerRadius: CGFloat
    let shadow: Double

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            // Glass supplies its own depth, so no manual border or shadow.
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(.separator))
                .shadow(color: .black.opacity(shadow), radius: 8, y: 3)
        }
    }
}
