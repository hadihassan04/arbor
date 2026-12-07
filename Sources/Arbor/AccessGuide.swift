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
    /// The icon picked up from where the user clicked, held until the panel is placed.
    @ObservationIgnored private var carried: IconFlight?
    @ObservationIgnored private var startedAt: CFTimeInterval = 0
    @ObservationIgnored private var lastGrantCheck: CFTimeInterval = 0
    @ObservationIgnored private var lastDemo: CFTimeInterval = 0
    @ObservationIgnored private var hasAppeared = false
    @ObservationIgnored private var flights = 0
    @ObservationIgnored private var settingsFrame: NSRect?
    @ObservationIgnored private var settingsWindow: CGWindowID?
    @ObservationIgnored private var settingsPID: pid_t?
    @ObservationIgnored private var lastScan: CFTimeInterval = 0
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
        // Pick the icon up right away so it never vanishes while System Settings opens.
        carried = (source != nil && !Self.reduceMotion) ? IconFlight(liftingFrom: source!) : nil
        startedAt = CACurrentMediaTime()
        lastDemo = startedAt
        makePanel()
        settingsWindow = nil; settingsPID = nil; lastScan = 0
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { AccessGuide.shared.tick() }
        }
        t.tolerance = 0.005
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate(); timer = nil
        isActive = false
        carried?.dismiss(); carried = nil
        guard let panel else { return }
        self.panel = nil; hosting = nil
        Self.fadeOut(panel)
    }

    static func fadeOut(_ window: NSWindow) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            window.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { window.orderOut(nil) }
        })
    }

    static func makePanel<T: NSPanel>(_ type: T.Type, frame: NSRect, level: NSWindow.Level,
                                      ignoresMouse: Bool = false) -> T {
        let p = T(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.level = level
        p.ignoresMouseEvents = ignoresMouse
        p.collectionBehavior = ignoresMouse
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            : [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return p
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

        let frame = trackedSettingsFrame(now)
        if frame != settingsFrame { settingsFrame = frame; settingsStableSince = now }

        if !hasAppeared {
            // Settings animates and resizes while it opens on the pane: wait until it holds still.
            if let frame, now - settingsStableSince > 0.3 { appear(beside: frame) }
            else if now - startedAt > 5 { appear(beside: frame) }
            return
        }
        // Settings quit: nothing left to drag into.
        if settingsPID == nil { stop(); return }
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

        if phase == .waiting, !Self.reduceMotion, now - lastDemo > 4.2, now - panelStableSince > 1 {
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

    /// The System Settings window's frame. The full window list is scanned only to find the
    /// window (at most twice a second); after that each tick asks about that one window,
    /// which is cheap enough to follow the window smoothly as it is dragged.
    private func trackedSettingsFrame(_ now: CFTimeInterval) -> NSRect? {
        if let id = settingsWindow, let frame = Self.frame(ofWindow: id) { return frame }
        settingsWindow = nil
        guard now - lastScan > 0.5 else { return nil }
        lastScan = now
        settingsPID = NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsID).first?.processIdentifier
        guard let pid = settingsPID else { return nil }
        settingsWindow = Self.mainWindow(pid: pid)
        return settingsWindow.flatMap(Self.frame(ofWindow:))
    }

    private static func mainWindow(pid: pid_t) -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        var best: (id: CGWindowID, area: CGFloat)?
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict),
                  r.width > 300, r.height > 200 else { continue }
            if r.width * r.height > best?.area ?? 0 { best = (id, r.width * r.height) }
        }
        return best?.id
    }

    /// One window's frame in screen coordinates, or nil once it is closed, minimized or hidden.
    private static func frame(ofWindow id: CGWindowID) -> NSRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              info[kCGWindowIsOnscreen as String] as? Bool == true,
              let dict = info[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: dict),
              let primary = NSScreen.screens.first else { return nil }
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
        // Measured once, before anything is placed: the card keeps the same size in every
        // phase, so the panel never resizes. (fittingSize reads zero with sizingOptions empty.)
        let measured = NSHostingController(rootView: AccessGuideSidecar())
            .sizeThatFits(in: CGSize(width: 2000, height: 2000))
        size = NSSize(width: ceil(measured.width), height: ceil(measured.height))
        host.frame = NSRect(origin: .zero, size: size)
        let p = Self.makePanel(SidecarPanel.self, frame: NSRect(origin: .zero, size: size), level: .floating)
        p.contentView = host
        p.isMovable = false
        p.becomesKeyOnlyIfNeeded = true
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

        // Let SwiftUI lay out the slot before measuring where the icon lands.
        DispatchQueue.main.async { [self] in
            guard let flight = carried, let dest = slot.screenRect, dest.width > 0 else {
                carried?.dismiss(); carried = nil
                fadeIn(panel, delay: 0)
                return
            }
            carried = nil
            iconLanded = false
            fadeIn(panel, delay: 0.15)
            flights += 1
            flight.land(on: dest) { [self] in
                // Same image in the same spot: swap without any animation, so nothing blinks.
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { iconLanded = true }
                flights -= 1
                lastDemo = CACurrentMediaTime() - 3   // first demo shortly after landing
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

    /// A faint copy of the icon, held by a hand cursor, glides from the panel into the
    /// list and sinks into it. The real icon stays put.
    private func demonstrateDrag(into win: NSRect) {
        guard let from = slot.screenRect, from.width > 0 else { return }
        // The app list fills the content area right of the Settings sidebar; aim at its
        // middle, at the panel's height where that falls inside the list, so the path is short and level.
        let sidebar = min(230, win.width * 0.3)
        let x = win.minX + sidebar + (win.width - sidebar) * 0.5
        let y = min(max(from.midY, win.minY + 120), win.maxY - 160)
        let to = NSRect(x: x - from.width / 2, y: y - from.height / 2, width: from.width, height: from.height)
        flights += 1
        IconFlight.demonstrate(from: from, to: to) { [self] in flights -= 1 }
    }
}

private final class SidecarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Flight

/// Arbor's icon moving across the screen in a click-through overlay. Motion is "pick up,
/// carry, set down": the icon lifts (a touch larger, deeper shadow), travels along a soft
/// arc with one ease-in-out, and settles to the exact size and spot of its destination,
/// shadow gone, so the real icon can replace it without a visible change.
@MainActor
final class IconFlight {
    private static let base: CGFloat = 64   // the icon's size in the panel
    private static let carry = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.15, 1)

    private let window: NSPanel
    private let mover = CALayer()
    private let icon = CALayer()
    private var scale: CGFloat

    /// Puts the icon over `rect` and lifts it off.
    init(liftingFrom rect: NSRect) {
        scale = rect.width / Self.base
        window = Self.overlay(covering: rect.insetBy(dx: -60, dy: -60))
        build(ghostHand: false)
        let lifted = scale * 1.05
        Self.withoutAnimations {
            mover.position = local(NSPoint(x: rect.midX, y: rect.midY))
            mover.transform = CATransform3DMakeScale(lifted, lifted, 1)
            icon.shadowOpacity = 0.32
            icon.shadowRadius = 14
            let up = CABasicAnimation(keyPath: "transform.scale")
            up.fromValue = scale; up.toValue = lifted
            let shadow = CABasicAnimation(keyPath: "shadowOpacity")
            shadow.fromValue = 0; shadow.toValue = 0.32
            for a in [up, shadow] {
                a.duration = 0.22
                a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            }
            mover.add(up, forKey: "lift")
            icon.add(shadow, forKey: "lift")
        }
        scale = lifted
        window.orderFrontRegardless()
    }

    /// Carries the icon to `dest` and sets it down there.
    func land(on dest: NSRect, duration: CFTimeInterval = 0.7, completion: @escaping @MainActor () -> Void) {
        // The overlay only covers the lifted icon so far; grow it to cover the whole path
        // (plus the arc's rise), keeping the icon where it is on screen.
        let overlay = self.window
        let old = overlay.frame
        let area = old.union(dest.insetBy(dx: -60, dy: -60)).insetBy(dx: 0, dy: -110)
        let shift = CGPoint(x: old.minX - area.minX, y: old.minY - area.minY)
        Self.withoutAnimations {
            overlay.setFrame(area, display: false)
            mover.removeAnimation(forKey: "lift")
            icon.removeAnimation(forKey: "lift")
            mover.position = CGPoint(x: mover.position.x + shift.x, y: mover.position.y + shift.y)
        }

        let p0 = mover.position
        let p1 = local(NSPoint(x: dest.midX, y: dest.midY))
        let endScale = dest.width / Self.base
        let lift = min(110, max(36, hypot(p1.x - p0.x, p1.y - p0.y) * 0.22))
        let path = Self.arc(from: p0, to: p1, c1: CGPoint(x: p0.x + (p1.x - p0.x) * 0.2, y: p0.y + lift),
                            c2: CGPoint(x: p1.x - (p1.x - p0.x) * 0.15, y: p1.y + lift * 0.5))

        Self.withoutAnimations {
            mover.position = p1
            mover.transform = CATransform3DMakeScale(endScale, endScale, 1)
            icon.shadowOpacity = 0
            let move = CAKeyframeAnimation(keyPath: "position")
            move.path = path
            move.calculationMode = .paced
            let size = CABasicAnimation(keyPath: "transform.scale")
            size.fromValue = scale; size.toValue = endScale
            let shadow = CABasicAnimation(keyPath: "shadowOpacity")
            shadow.fromValue = 0.32; shadow.toValue = 0
            for a in [move, size, shadow] as [CAAnimation] {
                a.duration = duration
                a.timingFunction = Self.carry
            }
            mover.add(move, forKey: "move")
            mover.add(size, forKey: "size")
            icon.add(shadow, forKey: "shadow")
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            completion()
            // Two frames later, once the real icon has drawn underneath.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { overlay.orderOut(nil) }
        }
    }

    func dismiss() { AccessGuide.fadeOut(window) }

    /// A faint copy with a hand cursor: grab, glide, sink into the list, fade.
    static func demonstrate(from: NSRect, to: NSRect, completion: @escaping @MainActor () -> Void) {
        let area = from.union(to).insetBy(dx: -70, dy: -70)
        let f = IconFlight(ghostAt: from, area: area)
        f.playDemo(to: to, completion: completion)
    }

    private init(ghostAt rect: NSRect, area: NSRect) {
        scale = rect.width / Self.base
        window = Self.overlay(covering: area)
        build(ghostHand: true)
        Self.withoutAnimations {
            mover.position = local(NSPoint(x: rect.midX, y: rect.midY))
            mover.transform = CATransform3DMakeScale(scale, scale, 1)
            mover.opacity = 0
        }
        window.orderFrontRegardless()
    }

    private func playDemo(to: NSRect, completion: @escaping @MainActor () -> Void) {
        let total: CFTimeInterval = 2.0
        let p0 = mover.position
        let p1 = local(NSPoint(x: to.midX, y: to.midY))
        let lift = min(40, max(16, hypot(p1.x - p0.x, p1.y - p0.y) * 0.08))
        let path = Self.arc(from: p0, to: p1, c1: CGPoint(x: p0.x + (p1.x - p0.x) * 0.3, y: p0.y + lift),
                            c2: CGPoint(x: p0.x + (p1.x - p0.x) * 0.7, y: p1.y + lift))

        // 0–0.25 fade in and press · 0.25–1.35 glide · 1.35–1.75 hold and sink · then gone
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = path
        move.calculationMode = .paced
        move.beginTime = 0.25
        move.duration = 1.1
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
        move.fillMode = .both

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0.7, 0.7, 0]
        fade.keyTimes = [0, 0.12, 0.72, 0.9]
        fade.duration = total

        let s = scale
        let press = CAKeyframeAnimation(keyPath: "transform.scale")
        press.values = [s, s * 0.94, s * 0.94, s * 0.8]
        press.keyTimes = [0, 0.12, 0.68, 0.9]
        press.duration = total
        let easeInOut = CAMediaTimingFunction(name: .easeInEaseOut)
        press.timingFunctions = [easeInOut, easeInOut, easeInOut]

        let group = CAAnimationGroup()
        group.animations = [move, fade, press]
        group.duration = total
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        Self.withoutAnimations { mover.add(group, forKey: "demo") }

        let window = self.window
        DispatchQueue.main.asyncAfter(deadline: .now() + total) {
            window.orderOut(nil)
            completion()
        }
    }

    // MARK: Parts

    private static func withoutAnimations(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private static func arc(from p0: CGPoint, to p1: CGPoint, c1: CGPoint, c2: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.move(to: p0)
        path.addCurve(to: p1, control1: c1, control2: c2)
        return path
    }

    /// A click-through window just big enough for the motion: a full-screen transparent
    /// window would make the window server composite the whole screen every frame.
    private static func overlay(covering area: NSRect) -> NSPanel {
        let w = AccessGuide.makePanel(NSPanel.self, frame: area,
                                      level: NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1),
                                      ignoresMouse: true)
        let root = NSView(frame: NSRect(origin: .zero, size: area.size))
        root.wantsLayer = true
        root.autoresizingMask = [.width, .height]
        w.contentView = root
        w.setFrame(area, display: false)
        return w
    }

    private func build(ghostHand: Bool) {
        let px = window.backingScaleFactor
        let side = Self.base
        Self.withoutAnimations {
            mover.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            icon.frame = mover.bounds
            icon.contents = NSApp.applicationIconImage.layerContents(forContentsScale: px * 2)
            icon.contentsScale = px * 2
            icon.contentsGravity = .resizeAspect
            icon.shadowColor = NSColor.black.cgColor
            icon.shadowOffset = CGSize(width: 0, height: -8)
            icon.shadowOpacity = 0
            // macOS icons fill about 80% of their canvas as a rounded square.
            let inset = side * 0.1
            icon.shadowPath = CGPath(roundedRect: icon.bounds.insetBy(dx: inset, dy: inset),
                                     cornerWidth: side * 0.18, cornerHeight: side * 0.18, transform: nil)
            mover.addSublayer(icon)
            if ghostHand {
                let hand = NSCursor.closedHand.image
                let h = CALayer()
                h.bounds = CGRect(origin: .zero, size: hand.size)
                h.contents = hand.layerContents(forContentsScale: px)
                h.contentsScale = px
                h.position = CGPoint(x: side * 0.58, y: side * 0.42)
                mover.addSublayer(h)
            }
            window.contentView?.layer?.addSublayer(mover)
        }
    }

    private func local(_ p: NSPoint) -> CGPoint {
        CGPoint(x: p.x - window.frame.minX, y: p.y - window.frame.minY)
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
    @ViewState private var hovering = false


    var body: some View {
        ZStack {
            // Where the icon goes back to while it is being dragged.
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .foregroundStyle(.tertiary)
                .opacity(guide.phase == .dragging ? 1 : 0)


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

