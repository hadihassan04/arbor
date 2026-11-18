import Foundation

/// Convenience facade: one store + indexer + live watcher. The app should own a single instance.
public actor IndexService {
    public let store: IndexStore
    public let indexer: Indexer
    private var watcher: FileWatcher?

    public init(databaseURL: URL, options: IndexOptions = IndexOptions()) throws {
        let store = try IndexStore(path: databaseURL.path)
        self.store = store
        self.indexer = Indexer(store: store, options: options)
    }

    /// Starts a background crawl of `roots` and (optionally) a watcher that keeps the index fresh.
    public func startIndexing(roots: [URL], watch: Bool = true) async -> AsyncStream<IndexProgress> {
        if watch { startWatching(roots: roots) }
        return await indexer.crawl(roots: roots)
    }

    public func startWatching(roots: [URL]) {
        watcher?.stop()
        let indexer = indexer
        let w = FileWatcher(paths: roots, latency: 0.3, itemHandler: { paths in
            Task { await indexer.refresh(paths: paths) }
        })
        w.start()
        watcher = w
    }

    public func stopWatching() {
        watcher?.stop()
        watcher = nil
    }

    public func search(_ query: String, limit: Int = 200) async throws -> [FileItem] {
        try await store.search(query, limit: limit)
    }

    public func stats() async throws -> IndexStats {
        try await store.stats()
    }
}
