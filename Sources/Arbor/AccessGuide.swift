import AppKit
import QuartzCore
import SwiftUI

/// Guided Full Disk Access grant. macOS has no API to request it, so Arbor opens the
/// Full Disk Access list in System Settings and docks a small panel beside that window
/// holding Arbor's icon, which the user drags into the list. Arbor's icon first flies
/// from where the user clicked into the panel, then a ghost copy keeps acting out the
/// drag (panel → list) until the user does it.
@MainActor @Observable
final class AccessGuide {
    static let shared = AccessGuide()

    enum Phase { case waiting, dragging, dropped, granted }

    private(set) var isActive = false
    private(set) var phase: Phase = .waiting
    /// False while the opening flight is still carrying the icon into the panel.
    private(set) var iconLanded = true
    /// Which side of the panel the System Settings window is on.
    private(set) var listSide: Edge = .leading

    @ObservationIgnored let slot = ScreenRectProbe()
    @ObservationIgnored private var panel: SidecarPanel?
    @ObservationIgnored private var hosting: NSHostingView<AccessGuideSidecar>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pendingSource: NSRect?
    @ObservationIgnored private var startedAt: CFTimeInterval = 0
    @ObservationIgnored private var lastGrantCheck: CFTimeInterval = 0
    @ObservationIgnored private var lastDemo: CFTimeInterval = 0
    @ObservationIgnored private var hasAppeared = false
    @ObservationIgnored private var flights = 0
    @ObservationIgnored private var settingsFrame: NSRect?
    @ObservationIgnored private var settingsStableSince: CFTimeInterval = 0
    @ObservationIgnored private var panelStableSince: CFTimeInterval = 0
    @ObservationIgnored private var awaySince: CFTimeInterval?
    @ObservationIgnored private var size = NSSize(width: 440, height: 170)

    private static let settingsID = "com.apple.systempreferences"
    private static let margin: CGFloat = 20   // transparent edge around the card, for its shadow
    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// `-AccessGuidePreview YES` shows the guide at launch even with access already
    /// granted, to try it out; grant detection is off in that mode.
    @ObservationIgnored private let preview = UserDefaults.standard.bool(forKey: "AccessGuidePreview")

    private init() {}

    func previewIfRequested() {
        guard preview else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            let source = NSApp.windows.first { $0.isVisible && $0.canBecomeMain }.map { w in
                NSRect(x: w.frame.midX - 40, y: w.frame.midY - 40, width: 80, height: 80)
            }
            self.start(from: source)
        }
    }

    /// Opens System Settings at Full Disk Access and starts the guide. `source` is the
    /// screen rect the icon flies out of (the clicked icon or button).
    func start(from source: NSRect? = nil) {
        FullDiskAccess.openSettings()
        guard !isActive else { return }
        isActive = true
        phase = .waiting
        iconLanded = true
        hasAppeared = false
        pendingSource = source
        startedAt = CACurrentMediaTime()
        lastDemo = startedAt
        makePanel()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { AccessGuide.shared.tick() }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        isActive = false
        guard let panel else { return }
        self.panel = nil; hosting = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }

    func relaunch() { FullDiskAccess.relaunch() }

    // MARK: Drag callbacks from the icon

    func dragBegan() {
        phase = .dragging
    }

    func dragEnded(accepted: Bool) {
        guard phase == .dragging else { return }
        phase = accepted ? .dropped : .waiting
        lastDemo = CACurrentMediaTime()
    }

    // MARK: Tracking

    private func tick() {
        guard let panel else { return }
        let now = CACurrentMediaTime()

        if now - lastGrantCheck > 0.5 {
            lastGrantCheck = now
            if !preview, phase != .granted, FullDiskAccess.isGranted { didGrant(); return }
        }
        guard phase != .granted else { return }

        let settingsApp = NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsID).first
        let frame = settingsApp.flatMap { Self.mainWindowFrame(pid: $0.processIdentifier) }
        if frame != settingsFrame { settingsFrame = frame; settingsStableSince = now }

        if !hasAppeared {
            // Settings animates and resizes while it opens on the pane: wait until it holds still.
            if let frame, now - settingsStableSince > 0.3 { appear(beside: frame) }
            else if now - startedAt > 5 { appear(beside: frame) }
            return
        }
        // Settings quit: nothing left to drag into.
        if settingsApp == nil { stop(); return }
        // Never move the panel under a flight or the user's drag.
        guard flights == 0, phase != .dragging else { return }

        guard let frame, !userLeftSettings(now) else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        let target = placement(beside: frame, keepingSide: true)
        if panel.frame.origin != target.origin {
            panel.setFrameOrigin(target.origin)
            panelStableSince = now
        }
        if !panel.isVisible { panel.alphaValue = 1; panel.orderFrontRegardless(); panelStableSince = now }

        if phase == .waiting, !Self.reduceMotion, now - lastDemo > 3.6, now - panelStableSince > 0.8 {
            lastDemo = now
            demonstrateDrag(into: frame)
        }
    }

    /// True once another regular app (Arbor included) has been in front for a moment.
    /// System prompts, such as the password sheet after a drop, don't count.
    private func userLeftSettings(_ now: CFTimeInterval) -> Bool {
        let front = NSWorkspace.shared.frontmostApplication
        let away = front.map { $0.bundleIdentifier != Self.settingsID && $0.activationPolicy == .regular } ?? false
        guard away else { awaySince = nil; return false }
        if awaySince == nil { awaySince = now }
        return now - (awaySince ?? now) > 0.25
    }

    private func didGrant() {
        withAnimation(.spring(duration: 0.45, bounce: 0.35)) { phase = .granted }
        AccessGate.shared.refresh()
        if let panel, !panel.isVisible { panel.alphaValue = 1; panel.orderFrontRegardless() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self, self.phase == .granted else { return }
            self.stop()
            NSApp.activate()
        }
    }

    /// The System Settings window, from the window list (bounds need no extra permission).
    private static func mainWindowFrame(pid: pid_t) -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        var best: CGRect?
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict),
                  r.width > 300, r.height > 200 else { continue }
            if best.map({ r.width * r.height > $0.width * $0.height }) ?? true { best = r }
        }
        guard let r = best, let primary = NSScreen.screens.first else { return nil }
        // Window-list coordinates start at the top-left of the primary display.
        return NSRect(x: r.minX, y: primary.frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// Beside the Settings window, lined up with its top edge (Settings keeps its top-left
    /// corner when it resizes between panes), on the right if it fits, else the left, else
    /// below. Once chosen, the side sticks while it still fits, so the panel never flips.
    private func placement(beside win: NSRect, keepingSide: Bool) -> NSRect {
        let m = Self.margin, gap: CGFloat = 12
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: win.midX, y: win.midY)) } ?? NSScreen.main
        let vis = screen?.visibleFrame ?? win.insetBy(dx: -4000, dy: -4000)
        let y = min(max(win.maxY - size.height + m - 52, vis.minY - m), vis.maxY + m - size.height)

        func frame(_ side: Edge) -> NSRect? {
            switch side {
            case .leading:   // panel on the right, list to its left
                let x = win.maxX + gap - m
                return x + size.width <= vis.maxX + m ? NSRect(x: x, y: y, width: size.width, height: size.height) : nil
            case .trailing:  // panel on the left
                let x = win.minX - gap - size.width + m
                return x >= vis.minX - m ? NSRect(x: x, y: y, width: size.width, height: size.height) : nil
            default:         // below, or over the window's bottom edge when nothing else fits
                let x = min(max(win.midX - size.width / 2, vis.minX - m), vis.maxX + m - size.width)
                let below = win.minY - gap - size.height + m
                return NSRect(x: x, y: below >= vis.minY - m ? below : win.minY + 16 - m, width: size.width, height: size.height)
            }
        }
        if keepingSide, let f = frame(listSide) { return f }
        for side in [Edge.leading, .trailing, .top] {
            if let f = frame(side) {
                if listSide != side { listSide = side }
                return f
            }
        }
        return frame(.top)!
    }

    // MARK: Panel

    private func makePanel() {
        let host = NSHostingView(rootView: AccessGuideSidecar())
        host.sizingOptions = []
        // Measured once: the card keeps the same size in every phase, so the panel never resizes.
        size = host.fittingSize
        let p = SidecarPanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isMovable = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.alphaValue = 0
        panel = p
        hosting = host
    }

    private func appear(beside win: NSRect?) {
        guard let panel else { return }
        hasAppeared = true
        let frame: NSRect
        if let win {
            frame = placement(beside: win, keepingSide: false)
        } else {
            let vis = NSScreen.main?.visibleFrame ?? .zero
            frame = NSRect(x: vis.midX - size.width / 2, y: vis.minY + vis.height * 0.25, width: size.width, height: size.height)
        }
        panel.setFrame(frame, display: false)
        panelStableSince = CACurrentMediaTime()
        panel.orderFrontRegardless()
        panel.contentView?.layoutSubtreeIfNeeded()

        let source = pendingSource
        pendingSource = nil
        // Let SwiftUI lay out the slot before measuring where the icon lands.
        DispatchQueue.main.async { [self] in
            guard let source, !Self.reduceMotion, let dest = slot.screenRect, dest.width > 0 else {
                fadeIn(panel, delay: 0)
                return
            }
            iconLanded = false
            fadeIn(panel, delay: 0.25)
            flights += 1
            IconFlight.run(from: source, to: dest, duration: 0.85) { [self] in
                withAnimation(.spring(duration: 0.3, bounce: 0.3)) { iconLanded = true }
                flights -= 1
                lastDemo = CACurrentMediaTime() - 2.4   // first demo soon after landing
            }
        }
    }

    private func fadeIn(_ panel: NSPanel, delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.3
                panel.animator().alphaValue = 1
            }
        }
    }

    /// A ghost of the icon, with a grabbing hand, slides from the panel into the list and fades.
    private func demonstrateDrag(into win: NSRect) {
        guard let from = slot.screenRect, from.width > 0 else { return }
        // The app list sits in the content area to the right of the Settings sidebar.
        let sidebar = min(230, win.width * 0.3)
        let to = NSRect(x: win.minX + sidebar + (win.width - sidebar) / 2 - from.width / 2,
                        y: win.minY + win.height * 0.42 - from.height / 2,
                        width: from.width, height: from.height)
        flights += 1
        IconFlight.run(from: from, to: to, duration: 1.25, ghost: true) { [self] in flights -= 1 }
    }
}

private final class SidecarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Flight

/// Animates Arbor's icon across the screen along an arc in a click-through overlay window.
@MainActor
enum IconFlight {
    static func run(from: NSRect, to: NSRect, duration: CFTimeInterval, ghost: Bool = false,
                    completion: @escaping @MainActor () -> Void) {
        let area = from.union(to).insetBy(dx: -160, dy: -160)
        let w = NSPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let root = NSView(frame: NSRect(origin: .zero, size: area.size))
        root.wantsLayer = true
        w.contentView = root

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = w.backingScaleFactor
        let size = to.size
        let icon = CALayer()
        icon.bounds = CGRect(origin: .zero, size: size)
        icon.contents = NSApp.applicationIconImage.layerContents(forContentsScale: scale)
        icon.contentsScale = scale
        icon.contentsGravity = .resizeAspect
        icon.shadowColor = NSColor.black.cgColor
        icon.shadowOpacity = ghost ? 0.18 : 0.35
        icon.shadowRadius = ghost ? 8 : 14
        icon.shadowOffset = CGSize(width: 0, height: -6)

        let p0 = CGPoint(x: from.midX - area.minX, y: from.midY - area.minY)
        let p1 = CGPoint(x: to.midX - area.minX, y: to.midY - area.minY)
        let lift = min(140, max(50, hypot(p1.x - p0.x, p1.y - p0.y) * 0.3))
        let control = CGPoint(x: (p0.x + p1.x) / 2, y: max(p0.y, p1.y) + lift)
        let path = CGMutablePath()
        path.move(to: p0)
        path.addQuadCurve(to: p1, control: control)

        let mover = CALayer()   // carries the icon and, for the ghost, the hand cursor
        mover.bounds = icon.bounds
        mover.position = p1
        icon.position = CGPoint(x: size.width / 2, y: size.height / 2)
        mover.addSublayer(icon)
        root.layer?.addSublayer(mover)

        let ease = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.2, 1)
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = path
        move.timingFunction = ease

        let animations: [CAAnimation]
        if ghost {
            let hand = NSCursor.closedHand.image
            let handLayer = CALayer()
            handLayer.bounds = CGRect(origin: .zero, size: hand.size)
            handLayer.contents = hand.layerContents(forContentsScale: scale)
            handLayer.contentsScale = scale
            handLayer.position = CGPoint(x: size.width * 0.55, y: size.height * 0.45)
            mover.addSublayer(handLayer)

            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 0.75, 0.75, 0]
            fade.keyTimes = [0, 0.15, 0.75, 1]
            let shrink = CAKeyframeAnimation(keyPath: "transform.scale")
            shrink.values = [1, 1.06, 0.9]
            shrink.keyTimes = [0, 0.2, 1]
            // Pause on the panel (grab), travel, then let go over the list.
            move.keyTimes = [0, 1]
            move.beginTime = 0.18 * duration
            move.duration = 0.62 * duration
            move.fillMode = .both
            animations = [move, fade, shrink]
        } else {
            let grow = CAKeyframeAnimation(keyPath: "transform.scale")
            let start = max(0.3, from.width / max(1, size.width))
            grow.values = [start, start * 1.18, 1.1, 1]
            grow.keyTimes = [0, 0.18, 0.8, 1]
            grow.timingFunctions = [ease, ease, CAMediaTimingFunction(name: .easeOut)]
            animations = [move, grow]
        }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        if ghost { mover.opacity = 0 }
        mover.add(group, forKey: "flight")
        CATransaction.commit()

        w.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            completion()
            // One frame later, so the landed icon in the panel is drawn before the ghost goes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { w.orderOut(nil) }
        }
    }
}

// MARK: - Sidecar view

struct AccessGuideSidecar: View {
    private let guide = AccessGuide.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                DraggableAppIcon()
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                }
                .animation(.easeInOut(duration: 0.2), value: guide.phase)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                status
                Spacer()
                if guide.phase == .dropped {
                    Button("Reopen Arbor") { guide.relaunch() }
                        .help("macOS turns on Full Disk Access for Arbor the next time it opens")
                }
                if guide.phase != .granted {
                    Button("Close") { guide.stop() }
                }
            }
            .controlSize(.small)
        }
        .padding(18)
        .frame(width: 400)
        .arborFloatingCard(cornerRadius: 18)
        .padding(20)   // AccessGuide.margin
    }

    private var listDirection: String {
        switch guide.listSide {
        case .leading: "to the left"
        case .trailing: "to the right"
        default: "above"
        }
    }

    private var title: String {
        switch guide.phase {
        case .waiting: "Drag this icon into the list"
        case .dragging: "Drop it on the list"
        case .dropped: "Turn on the switch next to Arbor"
        case .granted: "Arbor has Full Disk Access"
        }
    }

    private var detail: String {
        switch guide.phase {
        case .waiting: "Drag Arbor’s icon onto the list of apps \(listDirection)."
        case .dragging: "Let go anywhere over the list of apps."
        case .dropped: "If macOS asks you to quit and reopen Arbor, click Quit & Reopen."
        case .granted: "Arbor can now open and search every folder."
        }
    }

    @ViewBuilder private var status: some View {
        if guide.phase == .granted {
            Label("Done", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.callout.weight(.medium))
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Waiting for access…").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// Arbor's icon in the sidecar: drags the app bundle, pulses to invite a drag and nudges
/// toward the list.
private struct DraggableAppIcon: View {
    private let guide = AccessGuide.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var inviting: Bool { guide.phase == .waiting && guide.iconLanded && !reduceMotion }

    var body: some View {
        ZStack {
            // Where the icon goes back to while it is being dragged.
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .foregroundStyle(.tertiary)
                .opacity(guide.phase == .dragging ? 1 : 0)

            if inviting { PulseRing() }

            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 64, height: 64)
                .background(ScreenRectReader(probe: guide.slot))
                .opacity(guide.iconLanded && guide.phase != .dragging ? 1 : 0)
                .scaleEffect(hovering && guide.phase != .granted ? 1.08 : 1)
                .overlay(alignment: .bottomTrailing) {
                    if guide.phase == .granted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 24, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .green)
                            .background(Circle().fill(.white).padding(3))
                            .offset(x: 6, y: 6)
                            .transition(.scale(scale: 0.2).combined(with: .opacity))
                    }
                }
                .animation(.spring(duration: 0.3, bounce: 0.35), value: hovering)
        }
        .frame(width: 76, height: 76)
        .overlay {
            if guide.phase != .granted {
                AppIconDragSource(
                    onHover: { hovering = $0 },
                    onBegin: { guide.dragBegan() },
                    onEnd: { guide.dragEnded(accepted: $0) })
            }
        }
        .help("Drag into the Full Disk Access list")
    }
}

/// A soft ring that keeps expanding out of the icon.
private struct PulseRing: View {
    @State private var expanded = false

    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(Color.accentColor, lineWidth: 2)
            .frame(width: 66, height: 66)
            .scaleEffect(expanded ? 1.35 : 0.95)
            .opacity(expanded ? 0 : 0.7)
            .onAppear {
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { expanded = true }
            }
    }
}

/// Starts a drag of Arbor's app bundle, which the Full Disk Access list accepts as a new entry.
/// Hover and cursor go through an always-active tracking area: System Settings stays the
/// active app while the user works with this panel.
private struct AppIconDragSource: NSViewRepresentable {
    var onHover: (Bool) -> Void
    var onBegin: () -> Void
    var onEnd: (Bool) -> Void

    func makeNSView(context: Context) -> DragSourceView {
        let v = DragSourceView()
        updateNSView(v, context: context)
        return v
    }

    func updateNSView(_ v: DragSourceView, context: Context) {
        v.onHover = onHover; v.onBegin = onBegin; v.onEnd = onEnd
    }

    final class DragSourceView: NSView, NSDraggingSource {
        var onHover: (Bool) -> Void = { _ in }
        var onBegin: () -> Void = {}
        var onEnd: (Bool) -> Void = { _ in }
        private var dragging = false
        private var inside = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self))
        }

        override func mouseEntered(with event: NSEvent) {
            inside = true
            NSCursor.openHand.set()
            onHover(true)
        }

        override func mouseExited(with event: NSEvent) {
            inside = false
            if !dragging { NSCursor.arrow.set() }
            onHover(false)
        }

        override func mouseDown(with event: NSEvent) { NSCursor.closedHand.set() }
        override func mouseUp(with event: NSEvent) { (inside ? NSCursor.openHand : .arrow).set() }

        override func mouseDragged(with event: NSEvent) {
            guard !dragging else { return }
            dragging = true
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            let side: CGFloat = 64
            item.setDraggingFrame(NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side),
                                  contents: NSApp.applicationIconImage)
            let session = beginDraggingSession(with: [item], event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link, .generic] : []
        }

        func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
            onBegin()
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragging = false
            inside = false
            NSCursor.arrow.set()
            onHover(false)
            onEnd(operation != [])
        }
    }
}

// MARK: - Screen rects

/// Lets AppKit code ask where a SwiftUI view currently is on screen.
@MainActor
final class ScreenRectProbe {
    weak var view: NSView?

    var screenRect: NSRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

struct ScreenRectReader: NSViewRepresentable {
    let probe: ScreenRectProbe

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        probe.view = v
        return v
    }

    func updateNSView(_ v: NSView, context: Context) { probe.view = v }
}
