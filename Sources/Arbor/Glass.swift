import AppKit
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

// MARK: - Canvas ground

extension View {
    /// The canvas ground. On macOS 26+ it is a frosted, behind-window blur over a see-through window,
    /// so the desktop shows through softly behind the dots, lines and (opaque) panes. Earlier
    /// systems keep the flat `arborCanvas` colour.
    @ViewBuilder
    func arborCanvasGround() -> some View {
        if #available(macOS 26, *) {
            background { CanvasGlass().ignoresSafeArea() }
        } else {
            background(Color(nsColor: .arborCanvas))
        }
    }
}

@available(macOS 26, *)
private struct CanvasGlass: NSViewRepresentable {
    /// `NSGlassEffectView` only refracts content inside the window, so over a see-through
    /// window it shows the sharp wallpaper. A behind-window material gives the frosted blur.
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active   // keep the blur when the window is inactive
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
