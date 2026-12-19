import AppKit
import ArborCore
import SwiftUI
import UniformTypeIdentifiers

/// Tracks the per-window models so app-level events (open URL, Services, quit) can reach them.
@MainActor
final class AppRouter {
    static let shared = AppRouter()

    private struct Entry { weak var holder: ModelHolder? }
    private var entries: [Entry] = []
    private var pending: [URL] = []
    private var sessionRestored = false

    var holders: [ModelHolder] { entries.compactMap(\.holder) }

    // MARK: Registration

    func register(_ holder: ModelHolder) {
        entries.removeAll { $0.holder == nil }
        entries.append(Entry(holder: holder))
        if !pending.isEmpty {
            let urls = pending
            pending = []
            urls.forEach { holder.model.openRoot($0, replacing: false) }
        }
    }

    /// The first window restores the last session (if enabled); later windows start fresh.
    func makeInitialModel() -> CanvasModel {
        defer { sessionRestored = true }
        if !sessionRestored, AppSettings.restoreLastSession, let snap = WorkspaceStore.lastSession.load().first {
            if AccessGate.shared.isOpen { return CanvasModel(snapshot: snap) }
            // The session may contain protected folders; restore it once access is decided
            // so first launch doesn't fire a consent prompt per pane.
            let model = CanvasModel(start: FileManager.default.homeDirectoryForCurrentUser)
            AccessGate.shared.whenOpen { model.restore(snap) }
            return model
        }
        if !AccessGate.shared.isOpen, FullDiskAccess.isProtected(AppSettings.startFolder()) {
            let model = CanvasModel(start: FileManager.default.homeDirectoryForCurrentUser)
            AccessGate.shared.whenOpen { model.openRoot(AppSettings.startFolder(), replacing: true) }
            return model
        }
        return CanvasModel(start: AppSettings.startFolder())
    }

    // MARK: Opening

    private var frontHolder: ModelHolder? {
        holders.first { $0.window?.isKeyWindow == true }
            ?? holders.first { $0.window?.isMainWindow == true }
            ?? holders.last
    }

    /// Handles file URLs and `arbor://open?path=…` URLs.
    func open(_ urls: [URL]) {
        let folders = urls.compactMap(Self.folder(from:))
        guard !folders.isEmpty else { return }
        if AppSettings.openInFinderInstead {
            NSWorkspace.shared.open(folders, withApplicationAt: DefaultFolderHandler.finderURL,
                                    configuration: NSWorkspace.OpenConfiguration())
            return
        }
        guard let target = frontHolder else { pending += folders; return }
        folders.forEach { target.model.openRoot($0, replacing: false) }
        NSApp.activate()
        target.window?.makeKeyAndOrderFront(nil)
    }

    static func folder(from url: URL) -> URL? {
        var target = url
        if url.scheme == "arbor" {
            guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let path = comps.queryItems?.first(where: { $0.name == "path" })?.value else { return nil }
            target = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        guard target.isFileURL else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) else { return nil }
        return isDir.boolValue ? target : target.deletingLastPathComponent()
    }

    // MARK: Session

    /// What session.json holds now, to skip the 30-second autosave when nothing changed.
    private var savedSession: WorkspaceSnapshot?

    func saveSession(preferring model: CanvasModel? = nil) {
        guard AppSettings.restoreLastSession else { return }
        guard let m = model ?? frontHolder?.model else { return }
        let snap = m.snapshot(name: "Last Session")
        if var saved = savedSession {
            // Every snapshot gets a fresh id and date; compare the rest.
            saved.id = snap.id
            saved.date = snap.date
            if saved == snap { return }
        }
        do {
            try WorkspaceStore.lastSession.save([snap])
            savedSession = snap
        } catch { NSLog("Arbor: could not save session: \(error)") }
    }
}

/// Owns one window's model. A `@StateObject` so the model is created once, lazily.
@MainActor
final class ModelHolder: ObservableObject {
    let model: CanvasModel
    let chrome = WindowChromeState()
    weak var window: NSWindow?

    init() {
        model = AppRouter.shared.makeInitialModel()
        AppRouter.shared.register(self)
    }
}

/// Captures the hosting NSWindow, installs its `PaneWindowController`, tracks full-screen
/// presentation state for cohesive chrome theming, and saves the session on close.
struct WindowReader: NSViewRepresentable {
    let holder: ModelHolder

    func makeNSView(context: Context) -> ObserverView {
        let v = ObserverView()
        v.holder = holder
        return v
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.holder = holder
    }

    final class ObserverView: NSView {
        weak var holder: ModelHolder?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        nonisolated(unsafe) private var backstopObservers: [NSKeyValueObservation] = []
        private var trackedBackstopIDs: Set<ObjectIdentifier> = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { removeObservers() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard let w = window, let holder else { return }
            holder.window = w
            w.titlebarAppearsTransparent = true
            w.titlebarSeparatorStyle = .none
            applyWindowSurface(w, isFullScreen: w.styleMask.contains(.fullScreen), holder: holder)
            PaneWindowController.install(in: w, model: holder.model)
            // Re-insert after SwiftUI finishes wiring the window's responder chain and split view.
            DispatchQueue.main.async { [weak self, weak w, weak holder] in
                guard let w, let holder else { return }
                self?.configureSplitViewLayout(in: w)
                if w.styleMask.contains(.fullScreen) {
                    self?.clearFullScreenToolbarBackstops()
                }
                PaneWindowController.install(in: w, model: holder.model)
            }
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(
                forName: NSWindow.willCloseNotification, object: w, queue: .main
            ) { [weak self, weak holder] _ in
                MainActor.assumeIsolated {
                    if let model = holder?.model { AppRouter.shared.saveSession(preferring: model) }
                    self?.removeObservers()
                }
            })
            for name in [NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification] {
                observers.append(nc.addObserver(forName: name, object: w, queue: .main) { [weak self, weak w, weak holder] _ in
                    MainActor.assumeIsolated {
                        guard let self, let w, let holder else { return }
                        self.applyWindowSurface(w, isFullScreen: true, holder: holder)
                        self.clearFullScreenToolbarBackstops()
                        DispatchQueue.main.async { [weak self, weak w] in
                            guard let self, let w else { return }
                            self.configureSplitViewLayout(in: w)
                            self.clearFullScreenToolbarBackstops()
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                            self?.clearFullScreenToolbarBackstops()
                        }
                    }
                })
            }
            for name in [NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(nc.addObserver(forName: name, object: w, queue: .main) { [weak self, weak w, weak holder] _ in
                    MainActor.assumeIsolated {
                        guard let self, let w, let holder else { return }
                        self.clearBackstopObservers()
                        self.applyWindowSurface(w, isFullScreen: false, holder: holder)
                        DispatchQueue.main.async { [weak self, weak w] in
                            if let w { self?.configureSplitViewLayout(in: w) }
                        }
                    }
                })
            }
            for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification] {
                observers.append(nc.addObserver(forName: name, object: w, queue: .main) { [weak self, weak w] _ in
                    MainActor.assumeIsolated {
                        guard let self, let w, w.styleMask.contains(.fullScreen) else { return }
                        self.clearFullScreenToolbarBackstops()
                    }
                })
            }
            observers.append(nc.addObserver(
                forName: NSSplitView.didResizeSubviewsNotification, object: nil, queue: .main
            ) { [weak self, weak w] _ in
                MainActor.assumeIsolated {
                    guard let self, let w, w.styleMask.contains(.fullScreen) else { return }
                    self.clearFullScreenToolbarBackstops()
                }
            })
        }

        private func applyWindowSurface(_ w: NSWindow, isFullScreen: Bool, holder: ModelHolder) {
            if holder.chrome.isFullScreen != isFullScreen {
                holder.chrome.isFullScreen = isFullScreen
            }
            w.titlebarAppearsTransparent = true
            w.titlebarSeparatorStyle = .none
            configureSplitViewLayout(in: w)
            if #available(macOS 26, *) {
                // Keep the frosted behind-window glass canvas across both windowed and full-screen modes.
                w.isOpaque = false
                w.backgroundColor = .clear
            } else {
                w.isOpaque = true
                w.backgroundColor = .arborCanvas
            }
            if isFullScreen {
                clearFullScreenToolbarBackstops()
            }
        }

        private func configureSplitViewLayout(in window: NSWindow) {
            configureSplitViewItems(in: window.contentViewController)
            configureSplitViews(in: window.contentView)
        }

        private func configureSplitViewItems(in vc: NSViewController?) {
            guard let vc else { return }
            if let split = vc as? NSSplitViewController {
                for item in split.splitViewItems {
                    item.allowsFullHeightLayout = true
                    item.titlebarSeparatorStyle = .none
                }
            }
            for child in vc.children {
                configureSplitViewItems(in: child)
            }
        }

        private func configureSplitViews(in view: NSView?) {
            guard let view else { return }
            if let splitView = view as? NSSplitView,
               let split = splitView.delegate as? NSSplitViewController {
                for item in split.splitViewItems {
                    item.allowsFullHeightLayout = true
                    item.titlebarSeparatorStyle = .none
                }
            }
            for sub in view.subviews {
                configureSplitViews(in: sub)
            }
        }

        /// In native full-screen mode, AppKit places an auxiliary `NSToolbarFullScreenWindow`
        /// over the top 52 pt with an opaque `NSOpaqueBackstop` layer behind the detail toolbar,
        /// which covers the frosted dotted canvas. Clearing that backstop lets the toolbar pills
        /// and title float directly over the canvas, matching the non-full-screen UI.
        private func clearFullScreenToolbarBackstops() {
            for win in NSApp.windows where String(describing: type(of: win)).contains("ToolbarFullScreen") {
                if let rootLayer = win.contentView?.layer {
                    hideBackstopLayers(in: rootLayer)
                }
            }
        }

        private func hideBackstopLayers(in layer: CALayer) {
            if layer.name == "NSOpaqueBackstop" {
                suppressBackstop(layer)
                let id = ObjectIdentifier(layer)
                if !trackedBackstopIDs.contains(id) {
                    trackedBackstopIDs.insert(id)
                    backstopObservers.append(layer.observe(\.isHidden, options: [.new]) { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.clearFullScreenToolbarBackstops() }
                    })
                    backstopObservers.append(layer.observe(\.opacity, options: [.new]) { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.clearFullScreenToolbarBackstops() }
                    })
                }
            }
            for sub in layer.sublayers ?? [] {
                hideBackstopLayers(in: sub)
            }
        }

        private func suppressBackstop(_ layer: CALayer) {
            if !layer.isHidden { layer.isHidden = true }
            if layer.opacity != 0 { layer.opacity = 0 }
            if layer.backgroundColor != nil { layer.backgroundColor = nil }
        }

        private func clearBackstopObservers() {
            for obs in backstopObservers { obs.invalidate() }
            backstopObservers.removeAll()
            trackedBackstopIDs.removeAll()
        }

        private func removeObservers() {
            clearBackstopObservers()
            let nc = NotificationCenter.default
            for obs in observers { nc.removeObserver(obs) }
            observers.removeAll()
        }

        deinit {
            for obs in backstopObservers { obs.invalidate() }
            let nc = NotificationCenter.default
            for obs in observers { nc.removeObserver(obs) }
        }
    }
}

/// Target of the "Open in Arbor" Services menu entry (see NSServices in Info.plist).
final class ServicesProvider: NSObject {
    @MainActor @objc func openInArbor(_ pboard: NSPasteboard, userData: String,
                                      error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pboard.readObjects(forClasses: [NSURL.self],
                                      options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else {
            error.pointee = "No folder was provided." as NSString
            return
        }
        AppRouter.shared.open(urls)
    }
}

/// Reads and changes the system default handler for folders.
enum DefaultFolderHandler {
    static let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")

    static func current() -> URL? { NSWorkspace.shared.urlForApplication(toOpen: UTType.folder) }

    static var isArbor: Bool {
        current()?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    static func set(to app: URL, completion: @escaping @MainActor (Error?) -> Void) {
        NSWorkspace.shared.setDefaultApplication(at: app, toOpen: UTType.folder) { error in
            Task { @MainActor in completion(error) }
        }
    }
}
