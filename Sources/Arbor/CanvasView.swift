import AppKit
import ArborCore
import SwiftUI

/// The infinite canvas: dotted background, branch lines and floating panes.
/// Pan by dragging empty space or two-finger scrolling over empty space;
/// zoom by pinching, ⌘-scrolling, or ⌘+ / ⌘−.
///
/// Performance notes: the background (dots + branch lines) is one viewport-sized
/// Canvas drawn in screen space, so its cost doesn't grow with zoom or graph size.
/// Panes live in an `Equatable` layer that is only re-evaluated when the layout
/// changes, and is merely transformed (scale + offset) while zooming/panning.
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
                CanvasBackground(
                    zoom: model.zoom,
                    offset: model.offset,
                    connectors: model.connectors(frames: frames)
                )
                .contentShape(Rectangle())
                .gesture(panGesture)
                .onTapGesture { model.active?.selection = [] }

                PaneLayer(model: model, frames: frames, order: model.graph.order)
                    .equatable()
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
            .onChange(of: model.revealRequest) { _, id in
                guard let id else { return }
                model.revealRequest = nil
                // Wait one layout pass so the new pane has a frame.
                DispatchQueue.main.async { withAnimation(.smooth) { model.reveal(id, in: geo.size) } }
            }
        }
        .arborCanvasGround()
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

/// All panes, positioned in canvas coordinates. Equatable so zoom/pan changes
/// in the parent don't re-run this body; only layout changes do.
struct PaneLayer: View, Equatable {
    let model: CanvasModel
    let frames: [PaneID: CGRect]
    let order: [PaneID]

    nonisolated static func == (a: PaneLayer, b: PaneLayer) -> Bool {
        a.model === b.model && a.frames == b.frames && a.order == b.order
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(order, id: \.self) { id in
                if let f = frames[id] {
                    if let pane = model.panes[id] {
                        PaneView(model: model, pane: pane)
                            .frame(width: f.width, height: f.height)
                            .paneResizeHandles(model: model, id: id)
                            .offset(x: f.minX, y: f.minY)
                            .animation(model.draggingPane == nil ? .smooth(duration: 0.25) : nil, value: f)
                            .zIndex(id == model.activePane ? 1 : 0)
                    } else if let preview = model.previews[id] {
                        PreviewPaneView(model: model, preview: preview)
                            .frame(width: f.width, height: f.height)
                            .paneResizeHandles(model: model, id: id)
                            .offset(x: f.minX, y: f.minY)
                            .animation(model.draggingPane == nil ? .smooth(duration: 0.25) : nil, value: f)
                            .zIndex(id == model.activePane ? 1 : 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Dots and branch lines, drawn in screen space at viewport size.
struct CanvasBackground: View {
    let zoom: CGFloat
    let offset: CGSize
    let connectors: [CanvasModel.Connector]

    var body: some View {
        Canvas { ctx, size in
            drawDots(&ctx, size)
            drawLines(&ctx)
        }
    }

    private func drawDots(_ ctx: inout GraphicsContext, _ size: CGSize) {
        var spacing: CGFloat = 24 * zoom
        while spacing < 14 { spacing *= 2 }
        let r = max(0.8, 1.1 * min(zoom, 1.5))
        // One dot per tile, repeated by the GPU instead of tens of thousands of paths.
        let tile = DotTile.image(spacing: spacing, radius: r)
        let origin = CGPoint(x: offset.width.truncatingRemainder(dividingBy: spacing) - spacing / 2,
                             y: offset.height.truncatingRemainder(dividingBy: spacing) - spacing / 2)
        ctx.fill(Path(CGRect(origin: .zero, size: size)),
                 with: .tiledImage(tile, origin: origin, sourceRect: CGRect(x: 0, y: 0, width: 1, height: 1), scale: 1))
    }

    private func drawLines(_ ctx: inout GraphicsContext) {
        guard Metrics.showBranchLines else { return }
        let width = max(1.0, Metrics.lineWidth * min(zoom, 1.6))
        for c in connectors {
            let a = CGPoint(x: c.from.x * zoom + offset.width, y: c.from.y * zoom + offset.height)
            let b = CGPoint(x: c.to.x * zoom + offset.width, y: c.to.y * zoom + offset.height)
            var p = Path()
            p.move(to: a)
            let dx = max(40 * zoom, (b.x - a.x) * 0.5)
            p.addCurve(to: b, control1: CGPoint(x: a.x + dx, y: a.y), control2: CGPoint(x: b.x - dx, y: b.y))
            ctx.stroke(p, with: .color(c.color), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
    }
}

extension NSColor {
    /// Canvas ground: near-white with a slight cool tint in light mode (brand
    /// "Canvas" #F7F8FA), the system under-page colour in dark mode.
    static let arborCanvas = NSColor(name: "ArborCanvas") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .underPageBackgroundColor
            : NSColor(srgbRed: 0xF7 / 255, green: 0xF8 / 255, blue: 0xFA / 255, alpha: 1)
    }
}

/// Caches the small dot tile images by (spacing, radius), rounded to avoid churn.
@MainActor
enum DotTile {
    private static var cache: [Int: Image] = [:]

    static func image(spacing: CGFloat, radius: CGFloat) -> Image {
        let key = Int((spacing * 4).rounded()) << 8 | Int((radius * 10).rounded())
        if let img = cache[key] { return img }
        let s = max(2, spacing)
        let ns = NSImage(size: NSSize(width: s, height: s), flipped: false) { rect in
            NSColor.secondaryLabelColor.withAlphaComponent(0.35).setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.midX - radius, y: rect.midY - radius,
                                        width: radius * 2, height: radius * 2)).fill()
            return true
        }
        let img = Image(nsImage: ns)
        if cache.count > 64 { cache.removeAll() }
        cache[key] = img
        return img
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
