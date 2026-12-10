import AppKit
import ArborCore
import Observation
import SwiftUI

/// Layout metrics shared by the canvas and panes. Values that the user can change
/// in Settings are read from UserDefaults on each access.
enum Metrics {
    static var paneWidth: CGFloat { CGFloat(AppSettings.double(.paneWidth, default: 420)) }
    static let headerHeight: CGFloat = 36
    static let columnHeaderHeight: CGFloat = 24
    static var rowHeight: CGFloat { RowDensity.current.rowHeight }
    static let minRows = 3
    static let maxRows = 16
    static let filterHeight: CGFloat = 28
    /// List rows with "Large Icons" on.
    static let largeRowHeight: CGFloat = 34
    /// Default width of a pane in icon mode, and the most icon content it grows to by itself.
    static let iconPaneWidth: CGFloat = 540
    static let iconMaxContentHeight: CGFloat = 460
    /// Branch connector stroke width.
    static var lineWidth: CGFloat { CGFloat(AppSettings.double(.lineWidth, default: 2.5)) }
    static var branchColorsEnabled: Bool { AppSettings.bool(.branchColors, default: true) }
    static var showBranchLines: Bool { AppSettings.bool(.showBranchLines, default: true) }
    /// Default size of a preview pane (canvas points).
    static let previewSize = CGSize(width: 560, height: 640)
    /// Images and videos fit their aspect ratio inside this content box (below the header).
    static let previewImageBox = CGSize(width: 720, height: 720)
    static let previewMinContent = CGSize(width: 360, height: 200)
    static let mediaControlsHeight: CGFloat = 36
    /// Limits for panes resized by hand.
    static let minPaneSize = CGSize(width: 300, height: 160)
    static let maxPaneSize = CGSize(width: 1800, height: 1600)
}

@MainActor @Observable
final class CanvasModel {
    private(set) var graph = CanvasGraph()
    private(set) var panes: [PaneID: PaneState] = [:]
    /// File previews, keyed like `panes` (a node is either a folder pane or a preview).
    private(set) var previews: [PaneID: PreviewState] = [:]
    var activePane: PaneID?

    /// Most recently used previews first; only the first `maxLivePreviews` show live AppKit views.
    private(set) var previewRecency: [PaneID] = []
    static let maxLivePreviews = 4
    /// Below this zoom AppKit-backed previews show snapshots.
    static let livePreviewMinZoom: CGFloat = 0.6
    /// A pane the canvas should scroll into view once (e.g. a newly opened preview).
    var revealRequest: PaneID?

    var zoom: CGFloat = 1.0 {
        didSet {
            let low = zoom < Self.livePreviewMinZoom
            if low != isLowZoom { isLowZoom = low }
        }
    }
    /// Stored (not computed) so views only update when the threshold is crossed.
    private(set) var isLowZoom = false {
        didSet { if isLowZoom { previews.values.forEach { $0.captureSnapshot() } } }
    }
    /// True while zoom is changing (pinch, ⌘-scroll, buttons) and briefly after.
    private(set) var isZooming = false
    @ObservationIgnored private var zoomEndTask: Task<Void, Never>?
    var offset: CGSize = CGSize(width: 40, height: 40)
    var showHidden = false {
        didSet { panes.values.forEach { $0.showHidden = showHidden } }
    }

    /// Text of the toolbar search field.
    var searchText = ""
    /// Name of the saved workspace this canvas was restored from, if any.
    var workspaceName: String?
    /// Bumped when appearance settings change so layout-dependent views re-evaluate.
    private(set) var settingsRevision = 0
    @ObservationIgnored nonisolated(unsafe) private var settingsObserver: NSObjectProtocol?
    @ObservationIgnored private var lastAppearance = AppearanceSnapshot()

    private struct AppearanceSnapshot: Equatable {
        let paneWidth = Metrics.paneWidth
        let rowHeight = Metrics.rowHeight
        let lineWidth = Metrics.lineWidth
        let branchColors = Metrics.branchColorsEnabled
        let showBranchLines = Metrics.showBranchLines
    }

    let layoutEngine = TreeLayout()

    init(start: URL = FileManager.default.homeDirectoryForCurrentUser) {
        showHidden = AppSettings.bool(.showHiddenByDefault, default: false)
        openRoot(start, replacing: true)
        observeSettings()
    }

    init(snapshot: WorkspaceSnapshot) {
        restore(snapshot)
        observeSettings()
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        zoomEndTask?.cancel()
    }

    private func observeSettings() {
        lastAppearance = AppearanceSnapshot()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let current = AppearanceSnapshot()
                guard current != self.lastAppearance else { return }
                self.lastAppearance = current
                self.settingsRevision &+= 1
            }
        }
    }

    // MARK: Workspaces

    func snapshot(name: String = "Untitled", id: UUID = UUID()) -> WorkspaceSnapshot {
        let entries = graph.order.compactMap { pid -> WorkspaceSnapshot.PaneEntry? in
            guard let p = panes[pid] else { return nil }
            return .init(id: pid, state: PaneViewState(sort: p.sort, filterText: p.filterText,
                                                       isFilterVisible: p.isFilterVisible,
                                                       autoPreview: p.autoPreview))
        }
        return WorkspaceSnapshot(id: id, name: name, graph: graph, panes: entries,
                                 zoom: Double(zoom), offsetX: Double(offset.width), offsetY: Double(offset.height),
                                 showHidden: showHidden, activePane: activePane,
                                 manualOffsets: manualOffsets.compactMap { id, o in
                                     graph[id] == nil || o == .zero ? nil
                                         : PaneOffset(id: id, dx: Double(o.width), dy: Double(o.height))
                                 },
                                 customSizes: customSizes.compactMap { id, sz in
                                     graph[id] == nil ? nil
                                         : PaneSize(id: id, width: Double(sz.width), height: Double(sz.height))
                                 })
    }

    /// Replaces the canvas with `snap`, recreating a PaneState for every node.
    /// Folders that no longer exist are dropped (with their subtrees).
    func restore(_ snap: WorkspaceSnapshot) {
        var g = snap.graph
        for id in g.order {
            if let node = g[id], !FileManager.default.fileExists(atPath: node.url.path) { g.close(id) }
        }
        graph = g
        showHidden = snap.showHidden
        panes = [:]
        removeAllPreviews()
        for id in graph.order {
            guard let node = graph[id] else { continue }
            if node.kind == .preview {
                previews[id] = PreviewState(id: id, url: node.url)
                previewRecency.append(id)
                continue
            }
            let p = PaneState(id: id, url: node.url, showHidden: snap.showHidden)
            let st = snap.state(for: id)
            p.sort = st.sort
            p.filterText = st.filterText
            p.isFilterVisible = st.isFilterVisible
            p.autoPreview = st.autoPreview
            panes[id] = p
        }
        zoom = Self.clampZoom(CGFloat(snap.zoom))
        offset = CGSize(width: snap.offsetX, height: snap.offsetY)
        activePane = snap.activePane.flatMap { graph[$0] != nil ? $0 : nil } ?? graph.roots.first
        workspaceName = snap.name
        manualOffsets = Dictionary(
            (snap.manualOffsets ?? []).filter { graph[$0.id] != nil }.map { ($0.id, CGSize(width: $0.dx, height: $0.dy)) },
            uniquingKeysWith: { a, _ in a })
        customSizes = Dictionary(
            (snap.customSizes ?? []).filter { graph[$0.id] != nil }.map { ($0.id, CGSize(width: $0.width, height: $0.height)) },
            uniquingKeysWith: { a, _ in a })
        if graph.count == 0 { openRoot(FileManager.default.homeDirectoryForCurrentUser, replacing: true) }
    }

    /// Resets to a single root at the user's configured start folder.
    func newWorkspace() {
        workspaceName = nil
        zoom = 1
        openRoot(AppSettings.startFolder(), replacing: true)
    }

    // MARK: Graph

    /// Shows `url` as a root pane. `replacing` clears the canvas first (plain sidebar click);
    /// otherwise the folder is added as another root (⌘-click / "Add Root").
    func openRoot(_ url: URL, replacing: Bool) {
        if replacing {
            removeAllPanes()
            manualOffsets = [:]
            customSizes = [:]
            offset = CGSize(width: 40, height: 40)
        }
        let id = graph.addRoot(url)
        panes[id] = PaneState(id: id, url: url, showHidden: showHidden)
        activePane = id
        if !replacing { revealRequest = id }
    }

    /// Sidebar click: focuses the pane already showing `url` as a root, or adds it as a new root.
    func showRoot(_ url: URL) {
        let target = url.standardizedFileURL
        if let id = graph.roots.first(where: { panes[$0]?.url.standardizedFileURL == target }) {
            activePane = id
        } else {
            openRoot(url, replacing: false)
        }
    }

    /// Opens a folder from a row of `pane` as a linked child pane.
    func openFolder(_ item: FileItem, from pane: PaneID, pin: Bool) {
        guard item.isFolder else { return }
        if !pin { cancelPendingPreview(for: pane) }
        guard let child = graph.openChild(item.url, from: pane, pin: pin) else { return }
        syncPanes()
        if panes[child] == nil {
            panes[child] = PaneState(id: child, url: item.url, showHidden: showHidden)
        }
        activePane = child
    }

    /// Reloads `pane` to focus inline rename on a newly created folder and opens it
    /// in the tree next to `pane` without stealing focus from the rename field.
    func openNewFolder(_ folder: URL, from pane: PaneState) {
        pane.reloadAndRename(folder)
        guard let child = graph.openChild(folder, from: pane.id, pin: true) else { return }
        syncPanes()
        if panes[child] == nil {
            panes[child] = PaneState(id: child, url: folder, showHidden: showHidden)
        }
        revealRequest = child
    }

    /// Updates any open folder panes pointing at `oldURL` after a rename.
    func didRename(_ oldURL: URL, to newURL: URL) {
        let target = oldURL.standardizedFileURL
        for id in graph.order where graph[id]?.url.standardizedFileURL == target {
            guard let state = panes[id] else { continue }
            graph.retarget(id, to: newURL)
            syncPanes()
            state.retarget(newURL)
        }
    }

    func close(_ pane: PaneID) {
        cancelPendingPreview(for: pane)
        let parent = graph[pane]?.parent
        graph.close(pane)
        syncPanes()
        if activePane == pane || activePane.map({ graph[$0] == nil }) == true {
            activePane = parent ?? graph.roots.first
        }
    }

    func closeAll() {
        removeAllPanes()
        activePane = nil
    }

    /// Ejects a volume. Panes on it stop measuring folder sizes first (an open walk would keep
    /// the disk busy); once the volume is gone, the panes showing it close.
    func eject(_ volume: URL, name: String) {
        let root = volume.standardizedFileURL.path
        func onVolume(_ url: URL) -> Bool {
            let p = url.standardizedFileURL.path
            return p == root || p.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
        for pane in panes.values where onVolume(pane.url) { pane.stopFolderSizes() }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try NSWorkspace.shared.unmountAndEjectDevice(at: volume) }
            }.value
            switch result {
            case .success:
                for id in graph.roots where panes[id].map({ onVolume($0.url) }) == true { close(id) }
            case .failure(let error):
                for pane in panes.values where onVolume(pane.url) { pane.refreshFolderSizes(); pane.watchFolderSizes() }
                let alert = NSAlert()
                alert.messageText = "\u{201C}\(name)\u{201D} couldn\u{2019}t be ejected"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    /// Moves a pane to its parent folder (closes its children).
    func goUp(_ pane: PaneID) {
        guard let state = panes[pane] else { return }
        let parentURL = state.url.deletingLastPathComponent()
        guard parentURL != state.url else { return }
        cancelPendingPreview(for: pane)
        graph.retarget(pane, to: parentURL)
        syncPanes()
        state.retarget(parentURL)
    }

    private func syncPanes() {
        // Only reassign when a pane actually went away: every write to `panes` re-renders
        // the canvas, and this runs on each selection change that updates a preview.
        if panes.keys.contains(where: { graph[$0] == nil }) {
            panes = panes.filter { graph[$0.key] != nil }
        }
        if manualOffsets.keys.contains(where: { graph[$0] == nil }) {
            manualOffsets = manualOffsets.filter { graph[$0.key] != nil }
        }
        if customSizes.keys.contains(where: { graph[$0] == nil }) {
            customSizes = customSizes.filter { graph[$0.key] != nil }
        }
        for id in pendingPreviews.keys where graph[id] == nil { cancelPendingPreview(for: id) }
        let gone = previews.keys.filter { graph[$0] == nil }
        guard !gone.isEmpty else { return }
        for id in gone { previews[id]?.teardown(); previews[id] = nil }
        previewRecency.removeAll { graph[$0] == nil }
    }

    private func removeAllPanes() {
        graph.removeAll()
        panes = [:]
        manualOffsets = [:]
        customSizes = [:]
        removeAllPreviews()
    }

    private func removeAllPreviews() {
        cancelAllPendingPreviews()
        previews.values.forEach { $0.teardown() }
        previews = [:]
        previewRecency = []
    }

    // MARK: Previews

    private struct PendingPreview {
        let url: URL
        var pin: Bool
        var activate: Bool
        let state: PreviewState
        let task: Task<Void, Never>
    }

    @ObservationIgnored private var pendingPreviews: [PaneID: PendingPreview] = [:]

    private func cancelPendingPreview(for pane: PaneID) {
        if let pending = pendingPreviews.removeValue(forKey: pane) {
            pending.task.cancel()
            pending.state.teardown()
        }
    }

    private func cancelAllPendingPreviews() {
        for pending in pendingPreviews.values {
            pending.task.cancel()
            pending.state.teardown()
        }
        pendingPreviews.removeAll()
    }

    /// Shows `file` in the preview linked to `pane` (re-targeting its unpinned preview).
    /// New preview panes preload off-screen first so they open already rendered at their
    /// final aspect-ratio size instead of popping from the default frame.
    func openPreview(_ file: URL, from pane: PaneID, pin: Bool = false, activate: Bool = false) {
        guard let parentNode = graph[pane], parentNode.kind != .preview else { return }
        let target = file.standardizedFileURL

        // Already open under this pane: reuse immediately (and pin if requested).
        if let existingID = graph.child(of: pane, showing: target), graph[existingID]?.kind == .preview {
            _ = graph.openPreview(file, from: pane, pin: pin)
            syncPanes()
            touchPreview(existingID)
            if activate { activePane = existingID }
            return
        }

        // Unpinned preview already open: retarget in place (keeps old content until ready).
        if !pin, let existingID = graph.previewChild(of: pane), let existing = previews[existingID] {
            cancelPendingPreview(for: pane)
            _ = graph.openPreview(file, from: pane, pin: false)
            syncPanes()
            existing.retarget(file, autoplay: true)
            touchPreview(existingID)
            if activate { activePane = existingID }
            return
        }

        // Brand-new preview pane: deduplicate back-to-back calls (e.g. click + selectionChanged).
        if var pending = pendingPreviews[pane], pending.url == target {
            if pin { pending.pin = true }
            if activate { pending.activate = true }
            pendingPreviews[pane] = pending
            return
        }

        cancelPendingPreview(for: pane)
        let state = PreviewState(id: PaneID(), url: file)
        let task = Task { @MainActor [weak self] in
            await state.waitUntilReady()
            guard !Task.isCancelled, let self,
                  let pending = self.pendingPreviews[pane], pending.state === state else {
                state.teardown()
                return
            }
            self.pendingPreviews.removeValue(forKey: pane)
            guard self.graph[pane] != nil,
                  let id = self.graph.openPreview(file, from: pane, pin: pending.pin) else {
                state.teardown()
                return
            }
            self.syncPanes()
            if let existing = self.previews[id] {
                state.teardown()
                existing.retarget(file, autoplay: true)
            } else {
                state.id = id
                self.previews[id] = state
                self.revealRequest = id
                state.play()
            }
            self.touchPreview(id)
            if pending.activate { self.activePane = id }
        }
        pendingPreviews[pane] = PendingPreview(url: target, pin: pin, activate: activate, state: state, task: task)
    }

    /// Menu "Toggle Preview Pane": opens the preview for the selection, or closes the pane's
    /// unpinned preview when it already shows the selection (or nothing previewable is selected).
    func togglePreview(for pane: PaneState) {
        let files = pane.selectedItems.filter { !$0.isFolder }
        let file = files.first { $0.url == pane.cursor } ?? files.first
        if let existing = graph.previewChild(of: pane.id),
           file == nil || graph[existing]?.url.standardizedFileURL == file?.url.standardizedFileURL {
            close(existing)
            return
        }
        if let file { openPreview(file.url, from: pane.id) }
    }

    /// Called when a folder pane's selection changes: selecting a single file opens (or
    /// updates) its preview pane, the same way clicking a folder opens a folder pane.
    func selectionChanged(in pane: PaneState) {
        guard pane.selection.count == 1, let url = pane.selection.first,
              let item = pane.visibleItems.first(where: { $0.url == url }), !item.isFolder else { return }
        openPreview(item.url, from: pane.id)
    }

    func activatePreview(_ id: PaneID) {
        if activePane != id { activePane = id }
        touchPreview(id)
    }

    func setPinned(_ id: PaneID, _ pinned: Bool) {
        graph.setPinned(id, pinned)
    }

    /// Marks a preview as most recently used; the one pushed past the live cap
    /// captures a snapshot first so it doesn't flash empty.
    private func touchPreview(_ id: PaneID) {
        guard previewRecency.first != id else { return }
        var r = previewRecency
        r.removeAll { $0 == id }
        r.insert(id, at: 0)
        if r.count > Self.maxLivePreviews { previews[r[Self.maxLivePreviews]]?.captureSnapshot() }
        previewRecency = r
    }

    /// Whether a preview shows its live AppKit view (vs. a snapshot) right now.
    func showsLive(_ p: PreviewState) -> Bool {
        guard p.kind.usesNSView else { return true }
        if isLowZoom { return false }
        if isZooming && p.kind.freezesWhileZooming { return false }
        return (previewRecency.firstIndex(of: p.id) ?? .max) < Self.maxLivePreviews
    }

    private func noteZooming() {
        if !isZooming {
            previews.values.filter { $0.kind.freezesWhileZooming }.forEach { $0.captureSnapshot() }
            isZooming = true
        }
        zoomEndTask?.cancel()
        zoomEndTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.isZooming = false
        }
    }

    // MARK: Layout

    func paneSize(_ id: PaneID) -> CGSize {
        _ = settingsRevision
        return customSizes[id] ?? defaultPaneSize(id)
    }

    /// Size before any manual resize: folder panes fit their rows (or icon grid, up to a
    /// limit), previews fit their content.
    func defaultPaneSize(_ id: PaneID) -> CGSize {
        if let preview = previews[id] { return previewSize(preview) }
        guard let pane = panes[id] else {
            return CGSize(width: Metrics.paneWidth,
                          height: Metrics.headerHeight + Metrics.columnHeaderHeight
                              + CGFloat(Metrics.minRows) * Metrics.rowHeight + 6)
        }
        let count = pane.visibleItems.count
        var h = Metrics.headerHeight + Metrics.columnHeaderHeight + (pane.isFilterVisible ? Metrics.filterHeight : 0)
        switch pane.viewMode {
        case .list:
            let rows = min(max(count, Metrics.minRows), Metrics.maxRows)
            h += CGFloat(rows) * pane.rowHeight + 6
            return CGSize(width: Metrics.paneWidth, height: h)
        case .icons:
            let width = max(Metrics.paneWidth, Metrics.iconPaneWidth)
            let grid = IconGrid(width: width, thumbnail: pane.thumbnailSize)
            // At least one full row, at most the cap (or one row if a single row is taller).
            let content = grid.contentHeight(count: max(count, 1))
            let cap = max(Metrics.iconMaxContentHeight, grid.contentHeight(count: 1))
            h += min(content, cap) + 1
            return CGSize(width: width, height: h)
        }
    }

    /// The icon grid of a pane at its current width (for keyboard navigation and branch lines).
    func iconGrid(for pane: PaneState) -> IconGrid {
        IconGrid(width: paneSize(pane.id).width, thumbnail: pane.thumbnailSize)
    }

    private func previewSize(_ p: PreviewState) -> CGSize {
        let box = Metrics.previewImageBox, minC = Metrics.previewMinContent
        if p.kind == .image, let px = p.pixelSize, px.width > 0, px.height > 0 {
            let s = min(box.width / px.width, box.height / px.height, 1)
            let w = max((px.width * s).rounded(), minC.width) + 12   // + image padding
            let h = max((px.height * s).rounded(), minC.height) + 12
            return CGSize(width: w, height: h + Metrics.headerHeight + 1)
        }
        if p.kind == .media {
            if p.hasVideo, let px = p.pixelSize, px.width > 0, px.height > 0 {
                let s = min(box.width / px.width, box.height / px.height, 1)
                let w = max((px.width * s).rounded(), minC.width)
                let h = max((px.height * s).rounded(), minC.height)
                return CGSize(width: w, height: h + Metrics.headerHeight + 1 + Metrics.mediaControlsHeight + 1)
            }
            if !p.hasVideo {
                return CGSize(width: 400, height: 240)
            }
        }
        return Metrics.previewSize
    }

    // MARK: Manual arrangement

    /// Per-pane offset from the automatic layout. A pane's frame is shifted by its own
    /// offset plus all its ancestors', so dragging a pane carries its subtree along and
    /// newly opened children appear next to their moved parent.
    var manualOffsets: [PaneID: CGSize] = [:]
    /// The pane being dragged by its header (layout animation is off while dragging).
    var draggingPane: PaneID?

    var isManuallyArranged: Bool { manualOffsets.values.contains { $0 != .zero } }

    func cumulativeOffset(_ id: PaneID) -> CGSize {
        var dx: CGFloat = 0, dy: CGFloat = 0
        var cur: PaneID? = id
        while let c = cur {
            if let o = manualOffsets[c] { dx += o.width; dy += o.height }
            cur = graph[c]?.parent
        }
        return CGSize(width: dx, height: dy)
    }

    /// Moves a pane (and its subtree) by `delta` canvas points.
    /// `alone`: keep the children where they are (⌥-drag).
    func movePane(_ id: PaneID, by delta: CGSize, alone: Bool) {
        guard graph[id] != nil, delta != .zero else { return }
        manualOffsets[id, default: .zero].width += delta.width
        manualOffsets[id, default: .zero].height += delta.height
        if alone {
            for c in graph.children(of: id) {
                manualOffsets[c, default: .zero].width -= delta.width
                manualOffsets[c, default: .zero].height -= delta.height
            }
        }
    }

    // MARK: Manual sizes

    /// Panes resized by hand (canvas points). Kept by Arrange Automatically: size is
    /// the user's choice, position is the layout's.
    var customSizes: [PaneID: CGSize] = [:]

    func resizePane(_ id: PaneID, to size: CGSize) {
        guard graph[id] != nil else { return }
        let lo = Metrics.minPaneSize, hi = Metrics.maxPaneSize
        customSizes[id] = CGSize(width: min(max(size.width, lo.width), hi.width).rounded(),
                                 height: min(max(size.height, lo.height), hi.height).rounded())
    }

    func resetSize(_ id: PaneID) { customSizes[id] = nil }

    func isResized(_ id: PaneID) -> Bool { customSizes[id] != nil }

    /// Puts every pane back in the automatic layout, then moves the view onto the
    /// result so the arranged panes are on screen (they can land far from where the
    /// view was).
    func arrangeAutomatically(in viewSize: CGSize) {
        manualOffsets = [:]
        showAll(in: viewSize)
    }

    /// Pane frames in canvas coordinates (before zoom/offset).
    ///
    /// Cached: the canvas body, the scroll-wheel monitor and reveal/fit all ask for frames,
    /// and the canvas body runs on every pan and zoom step. The layout is computed under
    /// observation tracking, so a change to anything it read (graph, pane contents, view
    /// mode, sizes, offsets, settings) drops the cache and bumps `layoutRevision`, which
    /// re-renders the views that use frames.
    var frames: [PaneID: CGRect] {
        _ = layoutRevision
        if let cachedFrames { return cachedFrames }
        let f = withObservationTracking {
            computeFrames()
        } onChange: { [weak self] in
            // Called synchronously before the input changes, on the mutating thread
            // (always main: every input lives on a main-actor object).
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.invalidateFrames() }
            } else {
                DispatchQueue.main.async { self?.invalidateFrames() }
            }
        }
        cachedFrames = f
        return f
    }

    @ObservationIgnored private var cachedFrames: [PaneID: CGRect]?
    /// Bumped whenever the cached frames are dropped; reading `frames` observes it.
    private var layoutRevision = 0

    private func invalidateFrames() {
        guard cachedFrames != nil else { return }
        cachedFrames = nil
        layoutRevision &+= 1
    }

    private func computeFrames() -> [PaneID: CGRect] {
        var f = automaticFrames
        guard !manualOffsets.isEmpty else { return f }
        for (id, rect) in f {
            let o = cumulativeOffset(id)
            if o != .zero { f[id] = rect.offsetBy(dx: o.width, dy: o.height) }
        }
        return f
    }

    private var automaticFrames: [PaneID: CGRect] {
        layoutEngine.layout(graph, size: paneSize) { [panes] parent, children in
            // Order children by their row position in the parent so branch lines don't cross.
            guard let p = panes[parent] else { return children }
            return children.sorted { a, b in
                let ia = self.graph[a].flatMap { p.index(of: $0.url) } ?? .max
                let ib = self.graph[b].flatMap { p.index(of: $0.url) } ?? .max
                return ia < ib
            }
        }
    }

    /// Branch connectors: from the parent row to the child's header.
    struct Connector: Identifiable {
        let id: PaneID
        let from: CGPoint
        let to: CGPoint
        let color: Color
    }

    func connectors(frames: [PaneID: CGRect]) -> [Connector] {
        graph.order.compactMap { id in
            guard let node = graph[id], let parent = node.parent,
                  let pf = frames[parent], let cf = frames[id], let ps = panes[parent] else { return nil }
            let listTop = pf.minY + Metrics.headerHeight + Metrics.columnHeaderHeight
                + (ps.isFilterVisible ? Metrics.filterHeight : 0)
            let listBottom = pf.maxY - 6
            let index = ps.index(of: node.url)
            var y: CGFloat
            switch ps.viewMode {
            case .list:
                let rh = ps.rowHeight
                y = listTop + rh / 2
                if let index { y = listTop + CGFloat(index) * rh + rh / 2 - ps.scrollY }
            case .icons:
                // From the folder's thumbnail, following the grid's scroll.
                let grid = IconGrid(width: pf.width, thumbnail: ps.thumbnailSize)
                y = listTop + grid.thumbnailMidY(index ?? 0) - ps.scrollY
            }
            y = min(max(y, listTop + 4), listBottom - 4)
            return Connector(
                id: id,
                from: CGPoint(x: pf.maxX, y: y),
                to: CGPoint(x: cf.minX, y: cf.minY + Metrics.headerHeight / 2),
                color: branchColor(node.branch)
            )
        }
    }

    func branchColor(_ branch: Int) -> Color {
        BranchPalette.swiftUIColor(for: branch, enabled: Metrics.branchColorsEnabled)
    }

    func color(of pane: PaneID) -> Color { branchColor(graph[pane]?.branch ?? 0) }

    /// Colours of the branches opened from rows of `pane`, keyed by the row's standardized
    /// URL. Built once per pane render instead of searching the graph for every row.
    func childBranchColors(of pane: PaneID) -> ChildBranchColors {
        var colors: [URL: Color] = [:]
        for child in graph.children(of: pane) {
            guard let node = graph[child] else { continue }
            let key = node.url.standardizedFileURL
            // Same pane `graph.child(of:showing:)` would find: the first one opened.
            if colors[key] == nil { colors[key] = branchColor(node.branch) }
        }
        return ChildBranchColors(colors: colors)
    }

    struct ChildBranchColors {
        let colors: [URL: Color]
        /// Colour of the branch opened from `item`'s row, if any.
        func callAsFunction(_ item: FileItem) -> Color? {
            colors.isEmpty ? nil : colors[item.url.standardizedFileURL]
        }
    }

    // MARK: Zoom & pan

    static let zoomRange: ClosedRange<CGFloat> = 0.25...3.0

    private static func clampZoom(_ z: CGFloat) -> CGFloat { min(max(z, zoomRange.lowerBound), zoomRange.upperBound) }

    func setZoom(_ z: CGFloat, around point: CGPoint? = nil) {
        let newZoom = Self.clampZoom(z)
        if newZoom != zoom { noteZooming() }
        if let p = point {
            // Keep the canvas point under `p` fixed on screen.
            let cx = (p.x - offset.width) / zoom, cy = (p.y - offset.height) / zoom
            offset = CGSize(width: p.x - cx * newZoom, height: p.y - cy * newZoom)
        }
        zoom = newZoom
    }

    func zoomIn() { setZoom(zoom * 1.2) }
    func zoomOut() { setZoom(zoom / 1.2) }
    func resetZoom() { setZoom(1) }

    func fitToWindow(_ viewSize: CGSize) {
        let b = TreeLayout.bounds(frames)
        guard b.width > 0, b.height > 0 else { return }
        setZoom(min(fitScale(b, in: viewSize), 1.5))
        offset = CGSize(width: Self.fitPadding - b.minX * zoom, height: Self.fitPadding - b.minY * zoom)
    }

    /// Brings all panes into view. Keeps the current zoom when everything fits,
    /// otherwise zooms out just enough (never zooms in).
    func showAll(in viewSize: CGSize) {
        let b = TreeLayout.bounds(frames)
        guard b.width > 0, b.height > 0, viewSize.width > 0, viewSize.height > 0 else { return }
        let fit = fitScale(b, in: viewSize)
        if fit < zoom { setZoom(fit) }
        offset = CGSize(width: Self.fitPadding - b.minX * zoom, height: Self.fitPadding - b.minY * zoom)
    }

    private static let fitPadding: CGFloat = 40

    /// Zoom at which `b` fills `viewSize` minus the padding.
    private func fitScale(_ b: CGRect, in viewSize: CGSize) -> CGFloat {
        min((viewSize.width - Self.fitPadding * 2) / b.width, (viewSize.height - Self.fitPadding * 2) / b.height)
    }

    /// Scrolls so the active pane is visible.
    func reveal(_ id: PaneID, in viewSize: CGSize) {
        guard let f = frames[id] else { return }
        let screen = CGRect(x: f.minX * zoom + offset.width, y: f.minY * zoom + offset.height,
                            width: f.width * zoom, height: f.height * zoom)
        var dx: CGFloat = 0, dy: CGFloat = 0
        if screen.maxX > viewSize.width - 20 { dx = viewSize.width - 20 - screen.maxX }
        if screen.minX + dx < 20 { dx = 20 - screen.minX }
        if screen.maxY > viewSize.height - 20 { dy = viewSize.height - 20 - screen.maxY }
        if screen.minY + dy < 20 { dy = 20 - screen.minY }
        offset.width += dx
        offset.height += dy
    }

    // MARK: Active pane helpers

    var active: PaneState? { activePane.flatMap { panes[$0] } }
    /// The active pane when it is a preview.
    var activePreview: PreviewState? { activePane.flatMap { previews[$0] } }
    var activeTitle: String { active?.title ?? activePreview?.title ?? "Arbor" }
}

extension BranchPalette {
    static func swiftUIColor(for branch: Int, enabled: Bool) -> Color {
        guard enabled else { return .secondary }
        let c = color(for: branch)
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b)
    }
}
