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
    private var rootVolumes: [String: Int64] = [:]
    private let exclusionNames: Set<String>
    private let exclusionParts: [[String]]

    public init(store: IndexStore, options: IndexOptions = IndexOptions()) {
        self.store = store
        self.options = options
        self.exclusionNames = options.exclusions.filter { !$0.contains("/") }
        self.exclusionParts = options.exclusions.filter { $0.contains("/") }.map {
            $0.split(separator: "/").map(String.init)
        }
    }

    /// Crawls the roots one after another. Cancel with `cancel()` or by dropping the stream.
    /// Each completed root also removes rows that no longer exist on disk (incremental re-crawl).
    public func crawl(roots urls: [URL]) -> AsyncStream<IndexProgress> {
        task?.cancel()
        let resolved = urls.map { $0.canonicalFileURL }
        roots = resolved.map(\.path)
        rootVolumes = Dictionary(uniqueKeysWithValues: roots.map { ($0, Self.volumeID(for: $0)) })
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

    private static func volumeID(for path: String) -> Int64 {
        var dev = stat()
        return stat(path, &dev) == 0 ? Int64(dev.st_dev) : 0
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

    /// Enumerates `root` using `getattrlistbulk(2)`, upserting descendants in batches.
    /// Returns false if cancelled.
    static func crawlTree(_ root: URL, generation: Int64, store: IndexStore, options: IndexOptions,
                          progress: (String, Int) -> Void = { _, _ in }) async -> Bool {
        let rootPath = root.path
        let volume = volumeID(for: rootPath)
        let names = options.exclusions.filter { !$0.contains("/") }
        let fragments = options.exclusions.filter { $0.contains("/") }.map { "/" + $0 }

        var request = BulkDir.makeAttrList([.modtime, .flags, .dataLen])
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: BulkDir.bufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var batch: [IndexEntry] = []
        batch.reserveCapacity(options.batchSize)
        var pending = [rootPath]
        var count = 0
        var folder = rootPath

        while let dir = pending.popLast() {
            if Task.isCancelled { return false }
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            let dirPrefix = dir == "/" ? "/" : dir + "/"
            var subdirs: [String] = []

            while BulkDir.readBatch(fd: fd, request: &request, buffer: buffer, visit: { e in
                if options.skipHidden && e.isHidden { return }
                let entryName = String(cString: e.namePtr)
                if names.contains(entryName) { return }
                let entryPath = dirPrefix + entryName
                if e.isDir, fragments.contains(where: { entryPath.hasSuffix($0) }) { return }

                var isPackage = false
                if e.isDir {
                    if entryName.contains(".") {
                        isPackage = (try? URL(fileURLWithPath: entryPath, isDirectory: true)
                            .resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
                    }
                    if !isPackage { subdirs.append(entryPath); folder = entryPath }
                }

                batch.append(IndexEntry(
                    path: entryPath, parent: dir, name: entryName,
                    ext: FileItem.lowercasedExtension(of: entryName),
                    isDirectory: e.isDir, isPackage: isPackage,
                    size: e.isDir ? nil : e.dataLength, modified: e.modtime, volume: volume))
                count += 1
            }) > 0 {
                if Task.isCancelled { return false }
                if batch.count >= options.batchSize {
                    try? await store.upsert(batch, generation: generation)
                    batch.removeAll(keepingCapacity: true)
                    progress(folder, count)
                }
            }
            if !subdirs.isEmpty { pending.append(contentsOf: subdirs.reversed()) }
        }
        if Task.isCancelled { return false }
        try? await store.upsert(batch, generation: generation)
        progress(folder, count)
        return true
    }

    // MARK: Incremental updates (used by file-system events)

    /// Re-stats changed paths: updates rows that exist, deletes rows that vanished,
    /// and crawls newly appeared folders. Paths outside the crawled roots are ignored.
    /// All removals, lookups and updates of one event batch are batched into single store calls.
    public func refresh(paths: Set<URL>) async {
        let keys = Set(IndexEntry.resourceKeys)
        let gen = Int64(Date().timeIntervalSince1970 * 1000)
        var toRemove: [String] = []
        var updates: [IndexEntry] = []
        var dirCandidates: [(url: URL, path: String)] = []

        for url in paths {
            let p = url.path
            guard let root = roots.first(where: { p.hasPrefix($0 == "/" ? "/" : $0 + "/") }) else { continue }
            let rel = p.dropFirst(root.count).split(separator: "/").map(String.init)
            if isIgnored(rel) {
                toRemove.append(p)
                continue
            }
            guard let v = try? url.resourceValues(forKeys: keys) else {
                toRemove.append(p)
                continue
            }
            let volume = rootVolumes[root] ?? Self.volumeID(for: p)
            let entry = IndexEntry(url: url, values: v, volume: volume)
            updates.append(entry)
            if entry.isDirectory && !entry.isPackage { dirCandidates.append((url, p)) }
        }

        if !toRemove.isEmpty { try? await store.remove(paths: toRemove) }
        let existingDirs = (try? await store.existingPaths(in: dirCandidates.map(\.path))) ?? []
        let newFolders = dirCandidates.filter { !existingDirs.contains($0.path) }.map(\.url)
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
        if rel.contains(where: exclusionNames.contains) { return true }
        for parts in exclusionParts where parts.count <= rel.count {
            for i in 0...(rel.count - parts.count) where rel[i..<(i + parts.count)].elementsEqual(parts) { return true }
        }
        return false
    }
}
