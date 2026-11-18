import AppKit
import ArborCore
import Observation
import SwiftUI

/// Layout metrics shared by the canvas and panes.
enum Metrics {
    static let paneWidth: CGFloat = 420
    static let headerHeight: CGFloat = 36
    static let columnHeaderHeight: CGFloat = 24
    static let rowHeight: CGFloat = 22
    static let minRows = 3
    static let maxRows = 16
    static let filterHeight: CGFloat = 28
}

@MainActor @Observable
final class CanvasModel {
    private(set) var graph = CanvasGraph()
    private(set) var panes: [PaneID: PaneState] = [:]
    var activePane: PaneID?

    var zoom: CGFloat = 1.0
    var offset: CGSize = CGSize(width: 40, height: 40)
    var showHidden = false {
        didSet { panes.values.forEach { $0.showHidden = showHidden } }
    }

    let layoutEngine = TreeLayout()

    init(start: URL = FileManager.default.homeDirectoryForCurrentUser) {
        openRoot(start, replacing: true)
    }

    // MARK: Graph

    /// Shows `url` as a root pane. `replacing` clears the canvas first (plain sidebar click);
    /// otherwise the folder is added as another root (⌘-click / "Add Root").
    func openRoot(_ url: URL, replacing: Bool) {
        if replacing {
            graph.removeAll()
            panes = [:]
            offset = CGSize(width: 40, height: 40)
        }
        let id = graph.addRoot(url)
        panes[id] = PaneState(id: id, url: url, showHidden: showHidden)
        activePane = id
    }

    /// Opens a folder from a row of `pane` as a linked child pane.
    func openFolder(_ item: FileItem, from pane: PaneID, pin: Bool) {
        guard item.isFolder else { return }
        guard let child = graph.openChild(item.url, from: pane, pin: pin) else { return }
        syncPanes()
        if panes[child] == nil {
            panes[child] = PaneState(id: child, url: item.url, showHidden: showHidden)
        }
        activePane = child
    }

    func close(_ pane: PaneID) {
        let parent = graph[pane]?.parent
        graph.close(pane)
        syncPanes()
        if activePane == pane || activePane.map({ graph[$0] == nil }) == true {
            activePane = parent ?? graph.roots.first
        }
    }

    func closeAll() {
        graph.removeAll()
        panes = [:]
        activePane = nil
    }

    /// Moves a pane to its parent folder (closes its children).
    func goUp(_ pane: PaneID) {
        guard let state = panes[pane] else { return }
        let parentURL = state.url.deletingLastPathComponent()
        guard parentURL != state.url else { return }
        graph.retarget(pane, to: parentURL)
        syncPanes()
        state.retarget(parentURL)
    }

    private func syncPanes() {
        panes = panes.filter { graph[$0.key] != nil }
    }

    // MARK: Layout

    func paneSize(_ id: PaneID) -> CGSize {
        let count = panes[id]?.visibleItems.count ?? 0
        let rows = min(max(count, Metrics.minRows), Metrics.maxRows)
        var h = Metrics.headerHeight + Metrics.columnHeaderHeight + CGFloat(rows) * Metrics.rowHeight + 6
        if panes[id]?.isFilterVisible == true { h += Metrics.filterHeight }
        return CGSize(width: Metrics.paneWidth, height: h)
    }

    /// Pane frames in canvas coordinates (before zoom/offset).
    var frames: [PaneID: CGRect] {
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
            var y = listTop + Metrics.rowHeight / 2
            if let row = ps.index(of: node.url) {
                y = listTop + CGFloat(row) * Metrics.rowHeight + Metrics.rowHeight / 2 - ps.scrollY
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
        let c = BranchPalette.color(for: branch)
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b)
    }

    func color(of pane: PaneID) -> Color { branchColor(graph[pane]?.branch ?? 0) }

    /// Colour of the branch opened from `item`'s row in `pane`, if any.
    func childBranchColor(for item: FileItem, in pane: PaneID) -> Color? {
        guard let child = graph.child(of: pane, showing: item.url), let node = graph[child] else { return nil }
        return branchColor(node.branch)
    }

    // MARK: Zoom & pan

    static let zoomRange: ClosedRange<CGFloat> = 0.25...3.0

    func setZoom(_ z: CGFloat, around point: CGPoint? = nil) {
        let newZoom = min(max(z, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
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
        let pad: CGFloat = 40
        let z = min((viewSize.width - pad * 2) / b.width, (viewSize.height - pad * 2) / b.height)
        setZoom(min(z, 1.5))
        offset = CGSize(width: pad - b.minX * zoom, height: pad - b.minY * zoom)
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
}
