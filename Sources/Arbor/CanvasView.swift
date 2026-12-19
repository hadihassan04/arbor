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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var dragStart: CGSize?
    @ViewState private var pinchStart: CGFloat?
    @ViewState private var monitor = EventMonitor()
    @ViewState private var canvasProbe = ScreenRectProbe()

    var body: some View {
        GeometryReader { geo in
            let frames = model.frames
            let topInset = geo.safeAreaInsets.top
            let visualOffset = CGSize(width: model.offset.width, height: model.offset.height + topInset)
            Color.clear
                .background(ScreenRectReader(probe: canvasProbe))
                .overlay(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        CanvasBackground(
                            model: model,
                            frames: frames,
                            zoom: model.zoom,
                            offset: visualOffset
                        )
                        .contentShape(Rectangle())
                        .gesture(panGesture)
                        .onTapGesture {
                            model.active?.selection = []
                            if TrailManager.shared.isPopoverPresented {
                                TrailManager.shared.dismissPopover()
                            }
                        }

                        PaneLayer(
                            model: model,
                            frames: frames,
                            order: model.graph.order,
                            reduceMotion: reduceMotion
                        )
                        .equatable()
                        .scaleEffect(model.zoom, anchor: .topLeading)
                        .offset(visualOffset)
                    }
                    .frame(width: geo.size.width, height: geo.size.height + topInset, alignment: .topLeading)
                    .clipped()
                    .offset(y: -topInset)
                }
                .gesture(magnifyGesture)
                .onAppear {
                    viewSize = geo.size
                    monitor.install(model: model, probe: canvasProbe)
                }
                .onChange(of: geo.size) { _, s in viewSize = s }
                .onDisappear { monitor.remove() }
                .onChange(of: model.activePane) { _, id in
                    if let id {
                        withAnimation(ArborMotion.resolve(ArborMotion.camera, reduceMotion: reduceMotion, allowFade: false)) {
                            model.reveal(id, in: geo.size)
                        }
                    }
                }
                .onChange(of: model.revealRequest) { _, id in
                    guard let id else { return }
                    model.revealRequest = nil
                    // Wait one layout pass so the new pane has a frame.
                    DispatchQueue.main.async {
                        withAnimation(ArborMotion.resolve(ArborMotion.camera, reduceMotion: reduceMotion, allowFade: false)) {
                            model.reveal(id, in: geo.size)
                        }
                    }
                }
        }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                if dragStart == nil { dragStart = model.offset }
                let start = dragStart!
                model.offset = CGSize(width: start.width + v.translation.width,
                                      height: start.height + v.translation.height)
            }
            .onEnded { _ in dragStart = nil }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if pinchStart == nil { pinchStart = model.zoom }
                let start = pinchStart!
                model.setZoom(start * v.magnification, around: v.startLocation)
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
    let reduceMotion: Bool

    nonisolated static func == (a: PaneLayer, b: PaneLayer) -> Bool {
        a.model === b.model && a.frames == b.frames && a.order == b.order && a.reduceMotion == b.reduceMotion
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(order, id: \.self) { id in
                if let f = frames[id] {
                    if let pane = model.panes[id] {
                        place(PaneView(model: model, pane: pane), id: id, frame: f)
                    } else if let preview = model.previews[id] {
                        place(PreviewPaneView(model: model, preview: preview), id: id, frame: f)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(ArborMotion.resolve(ArborMotion.surface, reduceMotion: reduceMotion), value: order)
    }

    private func place(_ node: some View, id: PaneID, frame f: CGRect) -> some View {
        let transition: AnyTransition = reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .scale(scale: 0.96, anchor: .leading).combined(with: .opacity),
                removal: .scale(scale: 0.97, anchor: .leading).combined(with: .opacity)
            )
        let frameAnimation = model.draggingPane == nil
            ? ArborMotion.resolve(.smooth(duration: 0.24), reduceMotion: reduceMotion, allowFade: false)
            : nil
        return node
            .frame(width: f.width, height: f.height)
            .paneResizeHandles(model: model, id: id)
            .transition(transition)
            .offset(x: f.minX, y: f.minY)
            .animation(frameAnimation, value: f)
            .zIndex(id == model.activePane ? 1 : 0)
    }
}

/// Dots and branch lines, drawn in screen space at viewport size.
/// Reads `model.connectors(frames:)` inside its own body so scrolling a pane's list
/// only redraws this background canvas, not `CanvasView` or `PaneLayer`.
struct CanvasBackground: View {
    let model: CanvasModel
    let frames: [PaneID: CGRect]
    let zoom: CGFloat
    let offset: CGSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let connectors = model.connectors(frames: frames)
        let isDark = colorScheme == .dark
        Canvas { ctx, size in
            drawDots(&ctx, size, isDark: isDark)
            drawLines(&ctx, connectors: connectors)
        }
    }

    private func drawDots(_ ctx: inout GraphicsContext, _ size: CGSize, isDark: Bool) {
        var spacing: CGFloat = 24 * zoom
        while spacing < 14 { spacing *= 2 }
        let r = max(0.8, 1.1 * min(zoom, 1.5))
        // One dot per tile, repeated by the GPU instead of tens of thousands of paths.
        let tile = DotTile.image(spacing: spacing, radius: r, isDark: isDark)
        let origin = CGPoint(x: offset.width.truncatingRemainder(dividingBy: spacing) - spacing / 2,
                             y: offset.height.truncatingRemainder(dividingBy: spacing) - spacing / 2)
        ctx.fill(Path(CGRect(origin: .zero, size: size)),
                 with: .tiledImage(tile, origin: origin, sourceRect: CGRect(x: 0, y: 0, width: 1, height: 1), scale: 1))
    }

    private func drawLines(_ ctx: inout GraphicsContext, connectors: [CanvasModel.Connector]) {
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

/// Caches the small dot tile images by (spacing, radius, colorScheme, subtle), rounded to avoid churn.
@MainActor
enum DotTile {
    private static var cache: [Int: Image] = [:]

    static func image(spacing: CGFloat, radius: CGFloat, isDark: Bool, subtle: Bool = false) -> Image {
        let key = (Int((spacing * 4).rounded()) << 10)
            | (Int((radius * 10).rounded()) << 2)
            | (isDark ? 2 : 0)
            | (subtle ? 1 : 0)
        if let img = cache[key] { return img }
        let s = max(2, spacing)
        let alpha: CGFloat = isDark ? (subtle ? 0.14 : 0.19) : 0.17
        let dotColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha)
        let ns = NSImage(size: NSSize(width: s, height: s), flipped: false) { rect in
            dotColor.setFill()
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

    func install(model: CanvasModel, probe: ScreenRectProbe) {
        remove()
        token = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak model, weak probe] event in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let model, let view = probe?.view, let win = view.window,
                      event.window === win, let contentHeight = win.contentView?.bounds.height else { return false }
                let rectInWin = view.convert(view.bounds, to: nil)
                // Flip AppKit bottom-left window coordinates to SwiftUI top-left coordinates.
                let canvas = CGRect(x: rectInWin.minX, y: contentHeight - rectInWin.maxY,
                                    width: rectInWin.width, height: rectInWin.height)
                let loc = CGPoint(x: event.locationInWindow.x, y: contentHeight - event.locationInWindow.y)
                return Self.handle(
                    location: loc, dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                    precise: event.hasPreciseScrollingDeltas,
                    command: event.modifierFlags.contains(.command),
                    model: model, canvas: canvas)
            }
            return consumed ? nil : event
        }
    }

    /// Returns true when the scroll was used for canvas pan/zoom.
    private static func handle(location: CGPoint, dx: CGFloat, dy: CGFloat, precise: Bool, command: Bool,
                               model: CanvasModel, canvas: CGRect) -> Bool {
        guard canvas.contains(location) else { return false }
        let p = CGPoint(x: location.x - canvas.minX, y: location.y - canvas.minY)
        if command {
            model.setZoom(model.zoom * (1 + dy * (precise ? 0.01 : 0.1)), around: p)
            return true
        }
        // Over a pane? Let the pane scroll its list.
        let canvasPoint = CGPoint(x: (p.x - model.offset.width) / model.zoom,
                                  y: (p.y - model.offset.height) / model.zoom)
        if model.frames.values.contains(where: { $0.contains(canvasPoint) }) { return false }
        let scale: CGFloat = precise ? 1 : 10
        model.offset.width += dx * scale
        model.offset.height += dy * scale
        return true
    }

    func remove() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}
