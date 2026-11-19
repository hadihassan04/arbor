import ArborCore
import Foundation
import Observation

/// Live contents and view state of one pane on the canvas.
@MainActor @Observable
final class PaneState {
    let id: PaneID
    private(set) var url: URL
    private(set) var items: [FileItem] = []
    private(set) var isLoading = false
    private(set) var error: String?

    var sort = FileSortOrder() { didSet { recompute() } }
    var filterText = "" { didSet { recompute() } }
    var showHidden = false { didSet { if oldValue != showHidden { reload() } } }
    var selection: Set<URL> = []
    /// The row the user last clicked (anchor for shift-click ranges).
    var anchor: URL?
    /// The moving end of the selection (keyboard focus row). Kept scrolled into view.
    var cursor: URL?
    /// Row whose name is being edited inline, if any.
    var renaming: URL?
    /// Vertical scroll offset of the list, used to aim branch lines at rows.
    var scrollY: CGFloat = 0
    var isFilterVisible = false
    /// Selecting a single file opens/updates this pane's linked preview pane.
    var autoPreview = false
    /// List rows or icon grid. The new view starts scrolled to the top.
    var viewMode: PaneViewMode = .list { didSet { if oldValue != viewMode { scrollY = 0 } } }
    /// Thumbnail edge length in icon mode (points), kept inside `IconGrid.thumbnailRange`.
    var thumbnailSize: Double = IconGrid.defaultThumbnail {
        didSet {
            let clamped = IconGrid.clampThumbnail(thumbnailSize)
            if clamped != thumbnailSize { thumbnailSize = clamped }
        }
    }
    /// Taller list rows showing small thumbnails.
    var largeListIcons = false

    /// Row height in list mode.
    var rowHeight: CGFloat { largeListIcons ? max(Metrics.rowHeight, Metrics.largeRowHeight) : Metrics.rowHeight }

    private(set) var visibleItems: [FileItem] = []

    /// Keeps the listing in sync with the disk. Released (and its fd closed) with the pane.
    @ObservationIgnored private var watcher: FolderWatcher?

    init(id: PaneID, url: URL, showHidden: Bool) {
        self.id = id
        self.url = url
        self.showHidden = showHidden
        reload()
        watch()
    }

    var title: String {
        url.path == "/" ? (FileManager.default.displayName(atPath: "/")) : FileManager.default.displayName(atPath: url.path)
    }

    func retarget(_ newURL: URL) {
        url = newURL
        selection = []
        cursor = nil
        renaming = nil
        scrollY = 0
        reload()
        watch()
    }

    private func watch() {
        watcher?.stop()
        watcher = FolderWatcher(url: url) { [weak self] in
            Task { @MainActor in self?.reload() }
        }
    }

    func reload() {
        isLoading = true
        let target = url, hidden = showHidden
        Task {
            do {
                let loaded = try await DirectoryLoader.load(target, showHidden: hidden)
                guard target == self.url else { return }
                self.items = loaded
                self.error = nil
            } catch {
                guard target == self.url else { return }
                self.items = []
                self.error = error.localizedDescription
            }
            self.isLoading = false
            self.recompute()
        }
    }

    func index(of url: URL) -> Int? {
        visibleItems.firstIndex { $0.url == url }
    }

    private func recompute() {
        let q = FilterQuery(filterText)
        let filtered = q.isEmpty ? items : items.filter(q.matches)
        visibleItems = sort.sorted(filtered)
        selection.formIntersection(Set(visibleItems.map(\.url)))
    }

    // MARK: Selection

    func click(_ item: FileItem, command: Bool, shift: Bool) {
        if shift, let a = anchor, let i = index(of: a), let j = index(of: item.url) {
            let range = visibleItems[min(i, j)...max(i, j)].map(\.url)
            selection = command ? selection.union(range) : Set(range)
            cursor = item.url
        } else if command {
            if selection.contains(item.url) { selection.remove(item.url) } else { selection.insert(item.url) }
            anchor = item.url
            cursor = item.url
        } else {
            selection = [item.url]
            anchor = item.url
            cursor = item.url
        }
    }

    /// Moves the keyboard cursor by `delta` rows; `extend` grows the selection from the anchor.
    func moveSelection(by delta: Int, extend: Bool = false) {
        guard !visibleItems.isEmpty else { return }
        let current = cursor.flatMap(index(of:))
            ?? (delta > 0 ? selectedIndices.last : selectedIndices.first)
        let next: Int
        if let current {
            next = min(max(current + delta, 0), visibleItems.count - 1)
        } else {
            next = delta > 0 ? 0 : visibleItems.count - 1
        }
        select(index: next, extend: extend)
    }

    /// Moves the keyboard cursor to the item at `index` (clamped).
    func moveCursor(to index: Int, extend: Bool = false) {
        guard !visibleItems.isEmpty else { return }
        select(index: min(max(index, 0), visibleItems.count - 1), extend: extend)
    }

    /// Index of the keyboard cursor, falling back to the selection.
    var cursorIndex: Int? { cursor.flatMap(index(of:)) ?? selectedIndices.first }

    func selectFirst() { if !visibleItems.isEmpty { select(index: 0, extend: false) } }
    func selectLast() { if !visibleItems.isEmpty { select(index: visibleItems.count - 1, extend: false) } }

    private func select(index next: Int, extend: Bool) {
        let url = visibleItems[next].url
        if extend, let a = anchor, let i = index(of: a) {
            selection = Set(visibleItems[min(i, next)...max(i, next)].map(\.url))
        } else {
            selection = [url]
            anchor = url
        }
        cursor = url
    }

    func selectAll() {
        selection = Set(visibleItems.map(\.url))
    }

    func clearSelection() {
        selection = []
        cursor = nil
    }

    /// Type-to-select: jumps to the first row whose name starts with `prefix`
    /// (case/diacritic-insensitive), or else the first name that sorts after it.
    func typeSelect(_ prefix: String) {
        guard !prefix.isEmpty else { return }
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let i = visibleItems.firstIndex { $0.name.range(of: prefix, options: opts.union(.anchored)) != nil }
            ?? visibleItems.firstIndex { $0.name.compare(prefix, options: opts) == .orderedDescending }
        if let i { select(index: i, extend: false) }
    }

    private var selectedIndices: [Int] {
        visibleItems.indices.filter { selection.contains(visibleItems[$0].url) }
    }

    var selectedItems: [FileItem] { visibleItems.filter { selection.contains($0.url) } }
}
