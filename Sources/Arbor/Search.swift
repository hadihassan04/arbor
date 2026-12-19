import AppKit
import ArborCore
import Observation
import SwiftUI

/// App-wide owner of the file index: background crawl, live FSEvents updates, search.
@MainActor @Observable
final class SearchController {
    static let shared = SearchController()

    enum State: Equatable {
        case off
        case indexing(scanned: Int)
        case ready(entries: Int)
        case failed(String)
    }

    private(set) var state: State = .off
    private var service: IndexService?
    private var crawlTask: Task<Void, Never>?

    private init() {}

    static var databaseURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Arbor", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("index.sqlite")
    }

    /// Folders to index: the user's configured roots, or the home folder.
    static var roots: [URL] {
        let configured = AppSettings.indexRoots.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        return configured.isEmpty ? [FileManager.default.homeDirectoryForCurrentUser] : configured
    }

    func startIfEnabled() {
        guard AppSettings.indexInBackground else { return }
        AccessGate.shared.whenOpen { [weak self] in self?.start() }
    }

    /// Stops crawling and watching. The index file stays, so turning it back on is quick.
    func stop() {
        crawlTask?.cancel()
        crawlTask = nil
        if let service {
            Task {
                await service.stopWatching()
                await service.indexer.cancel()
            }
        }
        service = nil
        state = .off
    }

    var isRunning: Bool { service != nil }

    func start() {
        guard crawlTask == nil else { return }
        var options = IndexOptions()
        // ~/Library is huge and mostly app internals; skip it for a user-facing index.
        let home = FileManager.default.homeDirectoryForCurrentUser.lastPathComponent
        options.exclusions.formUnion(["\(home)/Library", ".npm", ".cache", "Pods"])
        if !FullDiskAccess.isGranted {
            // Crawling these would trigger a consent prompt for each; they are indexed
            // once Full Disk Access is granted (next launch).
            options.exclusions.formUnion(FullDiskAccess.protectedFolders)
            options.exclusions.formUnion(["CloudStorage", "Mobile Documents"])
        }
        do {
            service = try IndexService(databaseURL: Self.databaseURL, options: options)
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        let service = service!
        let roots = Self.roots
        crawlTask = Task { [weak self] in
            let stats = try? await service.stats()
            // A restart may have replaced this crawl while it waited.
            guard !Task.isCancelled else { return }
            if let stats, stats.entryCount > 0 {
                self?.state = .ready(entries: stats.entryCount) // searchable while we refresh
            } else {
                self?.state = .indexing(scanned: 0)
            }
            let progress = await service.startIndexing(roots: roots, watch: true)
            var lastUpdate = Date.distantPast
            for await p in progress {
                // Throttle UI updates to a few per second.
                if !p.isDone, Date().timeIntervalSince(lastUpdate) < 0.25 { continue }
                lastUpdate = Date()
                if p.isDone {
                    let count = (try? await service.stats().entryCount) ?? p.scanned
                    guard !Task.isCancelled else { return }
                    self?.state = .ready(entries: count)
                } else if case .ready = self?.state {
                    // Keep showing "ready" during a refresh crawl over an existing index.
                } else {
                    self?.state = .indexing(scanned: p.scanned)
                }
            }
        }
    }

    func search(_ text: String, limit: Int = 200) async -> [FileItem] {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        let service = self.service
        async let direct = Task.detached(priority: .userInitiated) {
            SearchQuery.resolveDirectPath(text)
        }.value
        var results: [FileItem] = if let service { (try? await service.search(text, limit: limit)) ?? [] } else { [] }
        if let item = await direct {
            results.removeAll { $0.url.path == item.url.path }
            results.insert(item, at: 0)
            if results.count > limit { results.removeLast(results.count - limit) }
        }
        return results
    }

    /// Index state for the status bar: only while indexing or after an error.
    var statusBarText: String? {
        switch state {
        case .indexing, .failed: statusText
        case .off, .ready: nil
        }
    }

    var statusText: String {
        switch state {
        case .off: "Index off"
        case .indexing(let n): "Indexing… \(n.formatted())"
        case .ready(let n): "Index up to date · \(n.formatted()) entries"
        case .failed(let e): "Index error: \(e)"
        }
    }
}

/// Floating results list shown over the canvas while the search field has text.
struct SearchResultsView: View {
    let model: CanvasModel
    @ViewState private var results: [FileItem] = []
    @ViewState private var isSearching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(header)
                    .font(.headline)
                    .contentTransition(.numericText())
                    .animation(ArborMotion.micro, value: results.count)
                Spacer()
                if !results.isEmpty {
                    Button("Put All on Canvas") { putAllOnCanvas() }
                        .help("Open each result's folder as a root and select the results")
                        .transition(.opacity)
                }
                Button { model.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Close results")
            }
            .animation(ArborMotion.micro, value: results.isEmpty)
            .padding(10)
            Divider()
            if results.isEmpty {
                Text(isSearching ? "Searching…" : "No matches. Try  projects/arbor  .pdf  >10mb  in:~/Documents  modified:<7d")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(20)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(results) { item in
                            ResultRow(item: item)
                                .contentShape(Rectangle())
                                .onTapGesture { open(item) }
                                .contextMenu {
                                    Button("Show on Canvas") { open(item) }
                                    Button("Open") { NSWorkspace.shared.open(item.url) }
                                    Button("Show in Finder") { FileOps.reveal([item.url]) }
                                    Button("Copy Path") { FileOps.copyPaths([item.url]) }
                                }
                        }
                    }
                }
                .frame(maxHeight: 420)
            }
        }
        .frame(width: 560)
        .arborFloatingCard(cornerRadius: 12, shadow: 0.25)
        .task(id: model.searchText) { await runSearch(model.searchText) }
    }

    private var header: String {
        results.isEmpty ? "Search" : "\(results.count)\(results.count == 200 ? "+" : "") results"
    }

    private func runSearch(_ text: String) async {
        isSearching = true
        try? await Task.sleep(for: .milliseconds(120)) // debounce typing; cancelled by .task(id:)
        guard !Task.isCancelled else { return }
        let found = await SearchController.shared.search(text)
        guard !Task.isCancelled else { return }
        results = found
        isSearching = false
    }

    private func open(_ item: FileItem) {
        model.showOnCanvas(item)
        model.searchText = ""
    }

    private func putAllOnCanvas() {
        let groups = Dictionary(grouping: results.prefix(30)) { $0.url.deletingLastPathComponent() }
        for (folder, items) in groups.sorted(by: { $0.key.path < $1.key.path }) {
            model.openRoot(folder, replacing: false)
            model.active?.selection = Set(items.map(\.url))
        }
        model.searchText = ""
    }
}

private struct ResultRow: View {
    let item: FileItem
    @ViewState private var hovered = false

    private static let home = NSHomeDirectory()

    private var folderPath: String {
        let p = item.url.deletingLastPathComponent().path
        if p == Self.home { return "~" }
        if p.hasPrefix(Self.home + "/") { return "~" + p.dropFirst(Self.home.count) }
        return p
    }

    var body: some View {
        HStack(spacing: 8) {
            FileIcon(url: item.url, modified: item.dateModified, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1)
                Text(folderPath)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer()
            if !item.isFolder, let s = item.size {
                Text(Formatters.size(s)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(hovered ? 0.07 : 0))
                .padding(.horizontal, 4)
        )
        .onHover { h in withAnimation(ArborMotion.micro) { hovered = h } }
    }
}

extension CanvasModel {
    /// Shows an item in context: its folder as a new root pane with the item selected.
    /// A folder result opens the folder itself.
    func showOnCanvas(_ item: FileItem) {
        if item.isFolder {
            openRoot(item.url, replacing: false)
        } else {
            openRoot(item.url.deletingLastPathComponent(), replacing: false)
            active?.selection = [item.url]
            active?.anchor = item.url
            active?.cursor = item.url
        }
    }
}
