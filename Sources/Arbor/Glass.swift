import AppKit
import Observation
import SwiftUI

// MARK: - Window Chrome State

/// Per-window presentation state shared via SwiftUI environment so the sidebar,
/// canvas ground, dots and status bar harmonize cleanly between windowed glass
/// mode and full-screen mode.
@MainActor @Observable
final class WindowChromeState {
    var isFullScreen = false
}

// MARK: - Motion Language

/// Shared timing and spring presets so micro-interactions across Arbor feel cohesive.
enum ArborMotion {
    /// Tactile button press, hover washes, active pane focus rings.
    static let micro = Animation.easeOut(duration: 0.14)
    /// In-place mode switches: List ↔ Icons, filter bar reveal, toolbar controls.
    static let viewSwitch = Animation.easeOut(duration: 0.2)
    /// Floating surfaces and pane insertion/removal on the canvas.
    static let surface = Animation.spring(duration: 0.26, bounce: 0.06)
    /// Discrete canvas camera moves (Fit to Window, zoom step buttons, Arrange).
    static let camera = Animation.smooth(duration: 0.22)

    /// Returns `animation`, or a gentle fade / nil when Reduce Motion is enabled.
    static func resolve(_ animation: Animation, reduceMotion: Bool, allowFade: Bool = true) -> Animation? {
        if !reduceMotion { return animation }
        return allowFade ? .easeOut(duration: 0.14) : nil
    }
}

/// Liquid Glass adapter (docs/LIQUID_GLASS.md). The package still targets macOS 15, so every
/// glass use goes through here: macOS 26+ gets real glass, older systems get the previous
/// opaque card with a hairline border and shadow.
extension View {
    /// A floating card surface: overlays, popovers, banners. Not for content such as panes.
    func arborFloatingCard(cornerRadius: CGFloat = 12, shadow: Double = 0.2) -> some View {
        modifier(FloatingCard(cornerRadius: cornerRadius, shadow: shadow))
    }

    /// A floating capsule pill surface (HUDs, compact floating controls).
    func arborFloatingCapsule(shadow: Double = 0.18) -> some View {
        modifier(FloatingCapsule(shadow: shadow))
    }
}

private struct FloatingCapsule: ViewModifier {
    let shadow: Double

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
                .overlay(Capsule().strokeBorder(.separator))
                .shadow(color: .black.opacity(shadow), radius: 10, y: 4)
        }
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

// MARK: - Surface Palette & Canvas Ground

extension View {
    /// Hides any opaque toolbar strip or top edge blur box so toolbar items and title
    /// float cleanly over the frosted canvas in both windowed and full-screen modes.
    @ViewBuilder
    func arborSeamlessToolbar() -> some View {
        if #available(macOS 26, *) {
            toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .scrollEdgeEffectHidden(true, for: .top)
        } else {
            toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
    }

    /// The canvas ground. On macOS 26+ it is a frosted, behind-window blur over a see-through
    /// window in both windowed and full-screen modes, so the canvas, floating toolbar and panes
    /// share the same airy glass look. Earlier systems keep the flat `arborCanvas` colour.
    @ViewBuilder
    func arborCanvasGround() -> some View {
        if #available(macOS 26, *) {
            background { CanvasGlass().ignoresSafeArea(.container, edges: .top) }
        } else {
            background { Color(nsColor: .arborCanvas).ignoresSafeArea(.container, edges: .top) }
        }
    }
}

/// Window-wide frosted canvas ground used by `.containerBackground(for: .window)` and
/// the detail canvas so the titlebar, full-screen toolbar and canvas share one seamless surface.
struct ArborWindowGround: View {
    var body: some View {
        if #available(macOS 26, *) {
            CanvasGlass()
        } else {
            Color(nsColor: .arborCanvas)
        }
    }
}

/// Frosted chrome ground for full-screen sidebar and status bar: uses the exact same
/// `CanvasGlass` material as the canvas with a whisper-subtle veil so the distinction
/// between sidebar and canvas stays gentle and unified.
struct FrostedChromeGround: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if #available(macOS 26, *) {
                CanvasGlass()
                Color.black.opacity(colorScheme == .dark ? 0.06 : 0.02)
            } else {
                Color(nsColor: .arborCanvas)
                Color.black.opacity(colorScheme == .dark ? 0.06 : 0.025)
            }
        }
    }
}

@available(macOS 26, *)
struct CanvasGlass: NSViewRepresentable {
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
