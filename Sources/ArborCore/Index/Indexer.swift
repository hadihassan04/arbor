import Foundation

extension URL {
    /// Fully resolved path via realpath(3). Unlike `resolvingSymlinksInPath` it keeps `/private/var`,
    /// which is what FSEvents reports. Falls back to the standardized URL if the path doesn't exist.
    public var canonicalFileURL: URL {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(path, &buf) != nil else { return standardizedFileURL }
        return URL(fileURLWithPath: String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }
}

public struct IndexOptions: Sendable {
    public static let defaultExclusions: Set<String> = [
        "node_modules", ".git", ".svn", ".build", "DerivedData", ".Trash", "Library/Caches",
    ]
    public var skipHidden: Bool = true
    /// Folder/file names (`node_modules`) or trailing path fragments (`Library/Caches`) to skip.
    public var exclusions: Set<String> = IndexOptions.defaultExclusions
    public var batchSize: Int = 2000
    public init() {}
}

public struct IndexProgress: Sendable, Equatable {
    public var root: String
    public var scanned: Int
    public var currentFolder: String
    public var isDone: Bool
    public var wasCancelled: Bool
}

/// Background crawler. Paths are stored with symlinks in the root resolved (so FSEvents paths match).
public actor Indexer {
    public let store: IndexStore
    public let options: IndexOptions
    private var task: Task<Void, Never>?
    private var roots: [String] = []

    public init(store: IndexStore, options: IndexOptions = IndexOptions()) {
        self.store = store
        self.options = options
    }

    /// Crawls the roots one after another. Cancel with `cancel()` or by dropping the stream.
    /// Each completed root also removes rows that no longer exist on disk (incremental re-crawl).
    public func crawl(roots urls: [URL]) -> AsyncStream<IndexProgress> {
        task?.cancel()
        let resolved = urls.map { $0.canonicalFileURL }
        roots = resolved.map(\.path)
        let (stream, cont) = AsyncStream<IndexProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let store = store, options = options
        let t = Task {
            for root in resolved {
                if Task.isCancelled { break }
                await Self.crawlRoot(root, store: store, options: options, continuation: cont)
            }
            cont.finish()
        }
        cont.onTermination = { _ in t.cancel() }
        task = t
        return stream
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }

    /// Waits for a running crawl to finish.
    public func waitUntilIdle() async {
        await task?.value
    }

    private static func crawlRoot(_ root: URL, store: IndexStore, options: IndexOptions,
                                  continuation: AsyncStream<IndexProgress>.Continuation) async {
        let gen = Int64(Date().timeIntervalSince1970 * 1000)
        var scanned = 0
        let completed = await crawlTree(root, generation: gen, store: store, options: options) { folder, count in
            scanned = count
            continuation.yield(IndexProgress(root: root.path, scanned: count, currentFolder: folder, isDone: false, wasCancelled: false))
        }
        if completed {
            _ = try? await store.removeStale(under: root.path, generation: gen)
            try? await store.recordCrawl(root: root.path)
        }
        continuation.yield(IndexProgress(root: root.path, scanned: scanned, currentFolder: root.path, isDone: true, wasCancelled: !completed))
    }

    /// Enumerates `root`, upserting descendants in batches. Returns false if cancelled.
    static func crawlTree(_ root: URL, generation: Int64, store: IndexStore, options: IndexOptions,
                          progress: (String, Int) -> Void = { _, _ in }) async -> Bool {
        var dev = stat()
        let volume: Int64 = stat(root.path, &dev) == 0 ? Int64(dev.st_dev) : 0
        var enumOpts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if options.skipHidden { enumOpts.insert(.skipsHiddenFiles) }
        let keys = IndexEntry.resourceKeys
        guard let en = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: enumOpts, errorHandler: { _, _ in true }
        ) else { return !Task.isCancelled }

        let keySet = Set(keys)
        let names = options.exclusions.filter { !$0.contains("/") }
        let fragments = options.exclusions.filter { $0.contains("/") }.map { "/" + $0 }
        var batch: [IndexEntry] = []
        batch.reserveCapacity(options.batchSize)
        var count = 0
        var folder = root.path

        while let obj = en.nextObject() {
            if Task.isCancelled { return false }
            guard let url = obj as? URL else { continue }
            let name = url.lastPathComponent
            guard let v = try? url.resourceValues(forKeys: keySet) else { continue }
            let isDir = v.isDirectory ?? false
            if names.contains(name) || (isDir && fragments.contains { url.path.hasSuffix($0) }) {
                if isDir { en.skipDescendants() }
                continue
            }
            if isDir { folder = url.path }
            batch.append(IndexEntry(url: url, values: v, volume: volume))
            count += 1
            if batch.count >= options.batchSize {
                try? await store.upsert(batch, generation: generation)
                batch.removeAll(keepingCapacity: true)
                progress(folder, count)
            }
        }
        if Task.isCancelled { return false }
        try? await store.upsert(batch, generation: generation)
        progress(folder, count)
        return true
    }

    // MARK: Incremental updates (used by file-system events)

    /// Re-stats changed paths: updates rows that exist, deletes rows that vanished,
    /// and crawls newly appeared folders. Paths outside the crawled roots are ignored.
    /// All updates of one event batch are written in a single transaction (a branch
    /// switch or an unpacked archive reports thousands of paths at once).
    public func refresh(paths: Set<URL>) async {
        let keys = Set(IndexEntry.resourceKeys)
        let gen = Int64(Date().timeIntervalSince1970 * 1000)
        var updates: [IndexEntry] = []
        var newFolders: [URL] = []
        for url in paths {
            let p = url.path
            guard let root = roots.first(where: { p.hasPrefix($0 == "/" ? "/" : $0 + "/") }) else { continue }
            let rel = p.dropFirst(root.count).split(separator: "/").map(String.init)
            if isIgnored(rel) {
                try? await store.remove(path: p)
                continue
            }
            guard let v = try? url.resourceValues(forKeys: keys) else {
                try? await store.remove(path: p)
                continue
            }
            let known = (try? await store.contains(path: p)) ?? false
            var dev = stat()
            let volume: Int64 = stat(p, &dev) == 0 ? Int64(dev.st_dev) : 0
            let entry = IndexEntry(url: url, values: v, volume: volume)
            updates.append(entry)
            if entry.isDirectory && !entry.isPackage && !known { newFolders.append(url) }
        }
        try? await store.upsert(updates, generation: gen)
        // Crawl each new folder once: one inside another new folder is covered by that crawl.
        var crawled: [String] = []
        for url in newFolders.sorted(by: { $0.path.count < $1.path.count }) {
            let p = url.path
            if crawled.contains(where: { p.hasPrefix($0 == "/" ? "/" : $0 + "/") }) { continue }
            crawled.append(p)
            if await Self.crawlTree(url, generation: gen, store: store, options: options) {
                _ = try? await store.removeStale(under: p, generation: gen)
            }
        }
    }

    private func isIgnored(_ rel: [String]) -> Bool {
        if options.skipHidden && rel.contains(where: { $0.hasPrefix(".") }) { return true }
        for ex in options.exclusions {
            if ex.contains("/") {
                let parts = ex.split(separator: "/").map(String.init)
                guard parts.count <= rel.count else { continue }
                for i in 0...(rel.count - parts.count) where Array(rel[i..<(i + parts.count)]) == parts { return true }
            } else if rel.contains(ex) {
                return true
            }
        }
        return false
    }
}
