import AppKit
import SwiftUI

/// Placed inside a ScrollView's content: makes the enclosing NSScrollView use thin overlay
/// scroll bars that float over the rows, even with "Show scroll bars: Always", so they never
/// take width from the content. They fade in while scrolling and when `flash` turns true
/// (the pointer entered the pane), and fade out on their own.
struct OverlayScrollers: NSViewRepresentable {
    var flash: Bool

    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.apply()
        if flash, !context.coordinator.flashed { view.enclosingScrollView?.flashScrollers() }
        context.coordinator.flashed = flash
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var flashed = false }

    final class ProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            // AppKit puts every scroll view back to the system style when that setting changes.
            NotificationCenter.default.addObserver(self, selector: #selector(styleChanged),
                                                   name: NSScroller.preferredScrollerStyleDidChangeNotification,
                                                   object: nil)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        @objc private func styleChanged() { DispatchQueue.main.async { self.apply() } }

        func apply() {
            guard let scroll = enclosingScrollView, scroll.scrollerStyle != .overlay else { return }
            scroll.scrollerStyle = .overlay
        }
    }
}
