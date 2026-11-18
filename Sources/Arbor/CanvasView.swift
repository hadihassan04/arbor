import AppKit
import ArborCore
import SwiftUI

/// The infinite canvas: dotted background, branch lines and floating panes.
/// Pan by dragging empty space or two-finger scrolling over empty space;
/// zoom by pinching, ⌘-scrolling, or ⌘+ / ⌘−.
struct CanvasView: View {
    let model: CanvasModel
    @Binding var viewSize: CGSize
    @ViewState private var dragStart: CGSize?
    @ViewState private var pinchStart: CGFloat?
    @ViewState private var monitor = EventMonitor()

    var body: some View {
        GeometryReader { geo in
            let frames = model.frames
            ZStack(alignment: .topLeading) {
                DotGrid(zoom: model.zoom, offset: model.offset)
                    .contentShape(Rectangle())
                    .gesture(panGesture)
                    .onTapGesture { model.active?.selection = [] }

                ZStack(alignment: .topLeading) {
                    BranchLines(connectors: model.connectors(frames: frames),
                                size: TreeLayout.bounds(frames).size)
                        .allowsHitTesting(false)
                    ForEach(model.graph.order, id: \.self) { id in
                        if let pane = model.panes[id], let f = frames[id] {
                            PaneView(model: model, pane: pane)
                                .frame(width: f.width, height: f.height)
                                .offset(x: f.minX, y: f.minY)
                                .animation(.smooth(duration: 0.25), value: f)
                        }
                    }
                }
                .scaleEffect(model.zoom, anchor: .topLeading)
                .offset(model.offset)
            }
            .clipped()
            .gesture(magnifyGesture)
            .onAppear {
                viewSize = geo.size
                monitor.install(model: model, frameInWindow: { geo.frame(in: .global) })
            }
            .onChange(of: geo.size) { _, s in viewSize = s }
            .onDisappear { monitor.remove() }
            .onChange(of: model.activePane) { _, id in
                if let id { withAnimation(.smooth) { model.reveal(id, in: geo.size) } }
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                if dragStart == nil { dragStart = model.offset }
                model.offset = CGSize(width: dragStart!.width + v.translation.width,
                                      height: dragStart!.height + v.translation.height)
            }
            .onEnded { _ in dragStart = nil }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if pinchStart == nil { pinchStart = model.zoom }
                model.setZoom(pinchStart! * v.magnification, around: v.startLocation)
            }
            .onEnded { _ in pinchStart = nil }
    }
}

/// Dots that scale and move with the canvas.
struct DotGrid: View {
    let zoom: CGFloat
    let offset: CGSize

    var body: some View {
        Canvas { ctx, size in
            var spacing: CGFloat = 24 * zoom
            while spacing < 12 { spacing *= 2 }
            let r = max(0.8, 1.1 * min(zoom, 1.5))
            let ox = offset.width.truncatingRemainder(dividingBy: spacing)
            let oy = offset.height.truncatingRemainder(dividingBy: spacing)
            var path = Path()
            var y = oy - spacing
            while y < size.height + spacing {
                var x = ox - spacing
                while x < size.width + spacing {
                    path.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                    x += spacing
                }
                y += spacing
            }
            ctx.fill(path, with: .color(.secondary.opacity(0.35)))
        }
    }
}

/// Curved connectors from a parent row to a child pane.
struct BranchLines: View {
    let connectors: [CanvasModel.Connector]
    let size: CGSize

    var body: some View {
        Canvas { ctx, _ in
            for c in connectors {
                var p = Path()
                p.move(to: c.from)
                let dx = max(40, (c.to.x - c.from.x) * 0.5)
                p.addCurve(to: c.to,
                           control1: CGPoint(x: c.from.x + dx, y: c.from.y),
                           control2: CGPoint(x: c.to.x - dx, y: c.to.y))
                ctx.stroke(p, with: .color(c.color), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
        }
        // Only as large as the panes' bounding box (layout starts at the origin).
        // An oversized Canvas allocates a huge backing store and stalls rendering.
        .frame(width: max(size.width, 1), height: max(size.height, 1), alignment: .topLeading)
    }
}

/// Routes scroll-wheel and ⌘-scroll over empty canvas space to pan/zoom.
/// Scrolling over a pane is left alone so the pane's list scrolls.
@MainActor
final class EventMonitor {
    private var token: Any?

    func install(model: CanvasModel, frameInWindow: @escaping @MainActor () -> CGRect) {
        remove()
        token = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { event in
            // Copy the Sendable bits out of the (non-Sendable) event before hopping isolation.
            guard let contentHeight = event.window?.contentView?.bounds.height else { return event }
            let s = ScrollInput(
                location: CGPoint(x: event.locationInWindow.x, y: contentHeight - event.locationInWindow.y),
                dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                precise: event.hasPreciseScrollingDeltas,
                command: event.modifierFlags.contains(.command)
            )
            let consumed = MainActor.assumeIsolated { Self.handle(s, model: model, canvas: frameInWindow()) }
            return consumed ? nil : event
        }
    }

    private struct ScrollInput: Sendable {
        let location: CGPoint // window content space, top-left origin
        let dx: CGFloat, dy: CGFloat
        let precise: Bool, command: Bool
    }

    /// Returns true when the scroll was used for canvas pan/zoom.
    private static func handle(_ s: ScrollInput, model: CanvasModel, canvas: CGRect) -> Bool {
        guard canvas.contains(s.location) else { return false }
        let p = CGPoint(x: s.location.x - canvas.minX, y: s.location.y - canvas.minY)
        if s.command {
            model.setZoom(model.zoom * (1 + s.dy * (s.precise ? 0.01 : 0.1)), around: p)
            return true
        }
        // Over a pane? Let the pane scroll its list.
        let canvasPoint = CGPoint(x: (p.x - model.offset.width) / model.zoom,
                                  y: (p.y - model.offset.height) / model.zoom)
        if model.frames.values.contains(where: { $0.contains(canvasPoint) }) { return false }
        let scale: CGFloat = s.precise ? 1 : 10
        model.offset.width += s.dx * scale
        model.offset.height += s.dy * scale
        return true
    }

    func remove() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}
