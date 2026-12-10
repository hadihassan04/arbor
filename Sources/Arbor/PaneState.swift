import ArborCore
import Foundation
import Observation

/// Live contents and view state of one pane on the canvas.
@MainActor @Observable
final class PaneState {
    let id: PaneID
    private(set) var url: URL
    private(set) var title: String
    private(set) var items: [FileItem] = [] { didSet { sortedItems = nil } }
    private(set) var isLoading = false
    private(set) var error: String?

    var sort = FileSortOrder() { didSet { sortedItems = nil; recompute() } }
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
    /// List rows or icon grid, size and large list icons: app-wide, see ViewPrefs.
    var viewMode: PaneViewMode {
        get { ViewPrefs.shared.viewMode }
        set { ViewPrefs.shared.viewMode = newValue }
    }
    var thumbnailSize: Double {
        get { ViewPrefs.shared.thumbnailSize }
        set { ViewPrefs.shared.thumbnailSize = newValue }
    }
    var largeListIcons: Bool {
        get { ViewPrefs.shared.largeListIcons }
        set { ViewPrefs.shared.largeListIcons = newValue }
    }

    /// Row height in list mode.
    var rowHeight: CGFloat { largeListIcons ? max(Metrics.rowHeight, Metrics.largeRowHeight) : Metrics.rowHeight }

    private(set) var visibleItems: [FileItem] = []
    /// Position of each visible item, rebuilt with `visibleItems`. Makes `index(of:)` O(1):
    /// it runs for every branch line on every frame and inside the child-ordering sort.
    private var visibleIndex: [URL: Int] = [:]
    /// `items` in sort order, kept between filter keystrokes: sorting a 10,000-item folder
    /// takes ~80 ms, and filtering a sorted list gives the same order as sorting a filtered
    /// one (the sort is stable). Dropped when the items, the sort or the sizes it uses change.
    @ObservationIgnored private var sortedItems: [FileItem]?

    /// Keeps the listing in sync with the disk. Released (and its fd closed) with the pane.
    @ObservationIgnored private var watcher: FolderWatcher?

    /// Measured sizes of the folders and packages in this pane (see FolderSizes.swift).
    var folderSizes: [URL: Int64] = [:] { didSet { if sort.key == .size { sortedItems = nil } } }
    @ObservationIgnored var sizeJob = SizeJob()
    @ObservationIgnored var sizeWatcher: FileWatcher?

    /// When set, selects the first item as soon as the folder finishes loading.
    @ObservationIgnored var selectFirstOnLoad = false
    /// When set, selects and begins inline rename on this URL as soon as it appears.
    @ObservationIgnored private var pendingRename: URL?
    /// Numbers async sorts so an older sort can't overwrite a newer one.
    @ObservationIgnored private var sortGeneration = 0

    init(id: PaneID, url: URL, showHidden: Bool) {
        self.id = id
        self.url = url
        self.title = FileManager.default.displayName(atPath: url.path)
        self.showHidden = showHidden
        reload()
        watch()
        watchFolderSizes()
    }

    /// Total size of what the pane lists, once every folder and package in it is measured.
    var totalSize: Int64? {
        var total: Int64 = 0
        for item in items {
            guard let size = item.size ?? folderSizes[item.url] else { return nil }
            total += size
        }
        return total
    }

    func retarget(_ newURL: URL) {
        url = newURL
        title = FileManager.default.displayName(atPath: newURL.path)
        selection = []
        cursor = nil
        renaming = nil
        scrollY = 0
        selectFirstOnLoad = false
        pendingRename = nil
        sizeJob.cancel()
        folderSizes = [:]
        reload()
        watch()
        watchFolderSizes()
    }

    private func watch() {
        watcher?.stop()
        watcher = FolderWatcher(url: url) { [weak self] in
            Task { @MainActor in self?.load(showsProgress: false) }
        }
    }

    /// A folder's contents, and the same items sorted by `order` (using `sizes`) off the main thread.
    private struct Listing: Sendable {
        let items: [FileItem]
        let sorted: [FileItem]
        let order: FileSortOrder
        let sizes: [URL: Int64]
    }

    /// Numbers each load, so a slow load that finishes after a newer one can't overwrite it.
    @ObservationIgnored private var issuedLoad = 0
    @ObservationIgnored private var appliedLoad = 0

    func reload() { load(showsProgress: true) }

    /// Reloads the folder and, once `url` appears, selects it and starts inline rename.
    func reloadAndRename(_ url: URL) {
        pendingRename = url
        reload()
    }

    /// Lists the folder again. The watcher's reloads don't set `isLoading`: the current
    /// listing stays correct until the new one arrives, and flipping the flag on every
    /// change in a busy folder would re-render the pane twice per event.
    private func load(showsProgress: Bool) {
        issuedLoad &+= 1
        let generation = issuedLoad
        if showsProgress { isLoading = true }
        let target = url, hidden = showHidden, order = sort, sizes = folderSizes
        Task {
            // Sorting a big folder takes tens of milliseconds, so it happens off the main
            // thread with the listing. `apply` uses it only if the sort still matches.
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Listing, Error> in
                Result {
                    let loaded = try DirectoryLoader.loadSync(target, showHidden: hidden)
                    return Listing(items: loaded, sorted: order.sorted(loaded) { $0.size ?? sizes[$0.url] },
                                   order: order, sizes: sizes)
                }
            }.value
            guard target == self.url, hidden == self.showHidden, generation > self.appliedLoad else { return }
            self.appliedLoad = generation
            switch result {
            case .success(let listing): self.apply(listing, error: nil, isLatest: generation == self.issuedLoad)
            case .failure(let error):
                self.apply(Listing(items: [], sorted: [], order: order, sizes: sizes),
                           error: error.localizedDescription, isLatest: generation == self.issuedLoad)
            }
        }
    }

    /// Stores a finished load. The folder watcher reloads on every change in the folder, and
    /// most reloads return the same listing: skipping those keeps the pane, its branch
    /// lines and the canvas layout from re-rendering for nothing.
    private func apply(_ listing: Listing, error newError: String?, isLatest: Bool) {
        let changed = listing.items != items
        if changed {
            items = listing.items
            if listing.order == sort, sort.key != .size || listing.sizes == folderSizes { sortedItems = listing.sorted }
        }
        if error != newError { error = newError }
        if isLatest, isLoading { isLoading = false }
        if changed { recompute(); refreshFolderSizes() }
        if isLatest, let target = pendingRename {
            if visibleIndex[target] != nil {
                beginPendingRename(target)
            } else if items.contains(where: { $0.url == target }) {
                // Present on disk but hidden by an active filter; don't linger.
                pendingRename = nil
            }
        }
    }

    func index(of url: URL) -> Int? {
        visibleIndex[url]
    }

    func recompute() {
        if let sortedItems {
            applyVisible(from: sortedItems)
            return
        }
        if items.count <= 500 {
            let sizes = folderSizes
            let all = sort.sorted(items) { $0.size ?? sizes[$0.url] }
            sortedItems = all
            applyVisible(from: all)
            return
        }
        sortGeneration &+= 1
        let gen = sortGeneration, snapshot = items, order = sort, sizes = folderSizes
        Task {
            let all = await Task.detached(priority: .userInitiated) {
                order.sorted(snapshot) { $0.size ?? sizes[$0.url] }
            }.value
            guard gen == self.sortGeneration, order == self.sort else { return }
            self.sortedItems = all
            self.applyVisible(from: all)
        }
    }

    private func applyVisible(from all: [FileItem]) {
        let q = FilterQuery(filterText)
        let sorted = q.isEmpty ? all : all.filter(q.matches)
        var index = [URL: Int](minimumCapacity: sorted.count)
        for (i, item) in sorted.enumerated() where index[item.url] == nil { index[item.url] = i }
        visibleItems = sorted
        visibleIndex = index
        // Drop selected items that are no longer visible (only touch `selection` if any are).
        if !selection.isEmpty {
            let kept = selection.filter { index[$0] != nil }
            if kept.count != selection.count { selection = kept }
        }
        if let target = pendingRename, index[target] != nil {
            beginPendingRename(target)
        } else if selectFirstOnLoad, !sorted.isEmpty {
            selectFirstOnLoad = false
            if selection.isEmpty { selectFirst() }
        }
    }

    private func beginPendingRename(_ url: URL) {
        pendingRename = nil
        selection = [url]
        anchor = url
        cursor = url
        renaming = url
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

    /// Indices of the selected visible items, ascending.
    private var selectedIndices: [Int] {
        selection.compactMap { visibleIndex[$0] }.sorted()
    }

    /// Selected visible items, in list order.
    var selectedItems: [FileItem] { selectedIndices.map { visibleItems[$0] } }
}
