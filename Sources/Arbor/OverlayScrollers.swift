import AppKit
import SwiftUI

/// Placed inside a ScrollView's content: makes the enclosing NSScrollView use thin overlay
/// scroll bars that float over the rows, even with "Show scroll bars: Always", so they never
/// take width from the content. They fade in on hover/scroll via AppKit tracking without
/// triggering any SwiftUI re-renders.
struct OverlayScrollers: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) { view.apply() }

    final class ProbeView: NSView {
        private weak var trackedScroll: NSScrollView?
        private var trackingArea: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            // AppKit puts every scroll view back to the system style when that setting changes.
            NotificationCenter.default.addObserver(self, selector: #selector(styleChanged),
                                                   name: NSScroller.preferredScrollerStyleDidChangeNotification,
                                                   object: nil)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil, let area = trackingArea {
                trackedScroll?.removeTrackingArea(area)
                trackingArea = nil
                trackedScroll = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        override func mouseEntered(with event: NSEvent) {
            enclosingScrollView?.flashScrollers()
        }

        @objc private func styleChanged() { DispatchQueue.main.async { self.apply() } }

        func apply() {
            guard let scroll = enclosingScrollView else { return }
            if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
            if trackedScroll !== scroll {
                if let area = trackingArea { trackedScroll?.removeTrackingArea(area) }
                let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
                scroll.addTrackingArea(area)
                trackedScroll = scroll
                trackingArea = area
            }
        }
    }
}
