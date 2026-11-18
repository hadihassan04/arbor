import Foundation

public struct DuplicateGroup: Sendable, Hashable, Identifiable {
    public var id: String { hash }
    /// Full SHA-256 of the shared content.
    public let hash: String
    public let size: Int64
    /// Sorted by path; always two or more.
    public let urls: [URL]
    /// Bytes reclaimable by keeping a single copy.
    public var wastedBytes: Int64 { size * Int64(urls.count - 1) }
}

public struct DuplicateScanOptions: Sendable {
    public var minimumSize: Int64
    public var includeHidden: Bool
    public init(minimumSize: Int64 = 1, includeHidden: Bool = true) {
        self.minimumSize = minimumSize
        self.includeHidden = includeHidden
    }
}

public enum DuplicateFinder {
    static let partialBytes = 64 * 1024

    /// Async API. `progress` receives the running count of files scanned (during
    /// enumeration). Cancel the surrounding task to stop; returns `[]` if cancelled.
    public static func find(
        in roots: [URL],
        options: DuplicateScanOptions = .init(),
        progress: (@Sendable (Int) -> Void)? = nil
    ) async -> [DuplicateGroup] {
        let task = Task.detached(priority: .userInitiated) {
            findSync(in: roots, options: options, progress: progress)
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Progress as a stream of scanned-file counts, finishing when the scan ends.
    public static func scanProgress(in roots: [URL], options: DuplicateScanOptions = .init())
        -> AsyncStream<Int> {
        AsyncStream { cont in
            let t = Task.detached {
                _ = findSync(in: roots, options: options) { cont.yield($0) }
                cont.finish()
            }
            cont.onTermination = { _ in t.cancel() }
        }
    }

    /// Sync core. Packages are opaque (not descended into); symlinks are skipped.
    public static func findSync(
        in roots: [URL],
        options: DuplicateScanOptions = .init(),
        progress: (@Sendable (Int) -> Void)? = nil
    ) -> [DuplicateGroup] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isPackageKey, .isDirectoryKey, .fileSizeKey]
        var bySize: [Int64: [URL]] = [:]
        var seen = Set<String>()
        var scanned = 0

        for root in roots {
            var opts: FileManager.DirectoryEnumerationOptions = []
            if !options.includeHidden { opts.insert(.skipsHiddenFiles) }
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: opts) else { continue }
            for case let url as URL in e {
                if Task.isCancelled { return [] }
                guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if v.isDirectory == true {
                    if v.isPackage == true { e.skipDescendants() }
                    continue
                }
                guard v.isRegularFile == true, let size = v.fileSize.map(Int64.init) else { continue }
                guard seen.insert(url.resolvingSymlinksInPath().path).inserted else { continue }
                scanned += 1
                progress?(scanned)
                if size >= options.minimumSize { bySize[size, default: []].append(url) }
            }
        }

        var groups: [DuplicateGroup] = []
        for (size, urls) in bySize where urls.count > 1 {
            var partial: [String: [URL]] = [:]
            for u in urls {
                if Task.isCancelled { return [] }
                guard let h = FileHasher.sha256(of: u, limit: partialBytes) else { continue }
                partial[h, default: []].append(u)
            }
            for candidates in partial.values where candidates.count > 1 {
                var full: [String: [URL]] = [:]
                for u in candidates {
                    if Task.isCancelled { return [] }
                    guard let h = FileHasher.sha256(of: u) else { continue }
                    full[h, default: []].append(u)
                }
                for (h, same) in full where same.count > 1 {
                    groups.append(DuplicateGroup(hash: h, size: size, urls: same.sorted { $0.path < $1.path }))
                }
            }
        }
        return groups.sorted {
            $0.wastedBytes != $1.wastedBytes ? $0.wastedBytes > $1.wastedBytes : $0.hash < $1.hash
        }
    }
}
