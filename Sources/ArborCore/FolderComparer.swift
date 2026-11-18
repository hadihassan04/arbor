import CryptoKit
import Foundation

/// Streaming SHA-256 helpers shared by the comparer and the duplicate finder.
enum FileHasher {
    static let chunkSize = 1 << 20

    /// SHA-256 of a file (or of its first `limit` bytes), read in chunks.
    /// Returns `nil` if the file can't be read or the task is cancelled.
    static func sha256(of url: URL, limit: Int? = nil) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var remaining = limit ?? Int.max
        while remaining > 0 {
            if Task.isCancelled { return nil }
            let want = min(chunkSize, remaining)
            let chunk: Data?
            do { chunk = try handle.read(upToCount: want) } catch { return nil }
            guard let data = chunk, !data.isEmpty else { break }  // nil means EOF
            hasher.update(data: data)
            remaining -= data.count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public enum ComparisonStatus: String, Sendable, Hashable {
    case onlyLeft, onlyRight, different, same
}

public struct ComparisonEntry: Sendable, Hashable, Identifiable {
    public var id: String { relativePath }
    public let relativePath: String
    public let status: ComparisonStatus
    public let isDirectory: Bool
    public let leftSize: Int64?
    public let rightSize: Int64?

    public init(relativePath: String, status: ComparisonStatus, isDirectory: Bool = false,
                leftSize: Int64? = nil, rightSize: Int64? = nil) {
        self.relativePath = relativePath
        self.status = status
        self.isDirectory = isDirectory
        self.leftSize = leftSize
        self.rightSize = rightSize
    }
}

public struct FolderComparisonOptions: Sendable {
    public var recursive: Bool
    /// Compare file contents with SHA-256 instead of size + modification date.
    public var compareContents: Bool
    /// Modification dates closer than this many seconds count as equal.
    public var dateTolerance: TimeInterval

    public init(recursive: Bool = true, compareContents: Bool = false, dateTolerance: TimeInterval = 2) {
        self.recursive = recursive
        self.compareContents = compareContents
        self.dateTolerance = dateTolerance
    }
}

public enum FolderComparer {
    static let ignoredNames: Set<String> = [".DS_Store"]

    /// Async wrapper that runs the sync core off the caller's executor.
    public static func compare(left: URL, right: URL,
                               options: FolderComparisonOptions = .init()) async -> [ComparisonEntry] {
        await Task.detached(priority: .userInitiated) {
            compareSync(left: left, right: right, options: options)
        }.value
    }

    /// Entries sorted by relative path. Returns a partial result if cancelled.
    public static func compareSync(left: URL, right: URL,
                                   options: FolderComparisonOptions = .init()) -> [ComparisonEntry] {
        let l = listing(of: left, recursive: options.recursive)
        let r = listing(of: right, recursive: options.recursive)
        var out: [ComparisonEntry] = []
        for path in Set(l.keys).union(r.keys).sorted() {
            if Task.isCancelled { break }
            switch (l[path], r[path]) {
            case let (a?, nil):
                out.append(.init(relativePath: path, status: .onlyLeft, isDirectory: a.isDir, leftSize: a.size))
            case let (nil, b?):
                out.append(.init(relativePath: path, status: .onlyRight, isDirectory: b.isDir, rightSize: b.size))
            case let (a?, b?):
                let same = isSame(a, b, options)
                out.append(.init(relativePath: path, status: same ? .same : .different,
                                 isDirectory: a.isDir, leftSize: a.size, rightSize: b.size))
            default: break
            }
        }
        return out
    }

    private struct Node {
        let url: URL
        let isDir: Bool
        let size: Int64?
        let modified: Date?
    }

    private static func listing(of root: URL, recursive: Bool) -> [String: Node] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let fm = FileManager.default
        let start = root.resolvingSymlinksInPath()
        let base = start.standardizedFileURL.path
        var result: [String: Node] = [:]
        func add(_ url: URL) {
            guard !ignoredNames.contains(url.lastPathComponent) else { return }
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(base + "/") else { return }
            let rel = String(full.dropFirst(base.count + 1))
            let v = try? url.resourceValues(forKeys: Set(keys))
            let isDir = v?.isDirectory ?? false
            result[rel] = Node(url: url, isDir: isDir, size: isDir ? nil : v?.fileSize.map(Int64.init),
                               modified: v?.contentModificationDate)
        }
        if recursive {
            guard let e = fm.enumerator(at: start, includingPropertiesForKeys: keys, options: []) else { return result }
            for case let url as URL in e {
                if Task.isCancelled { break }
                add(url)
            }
        } else if let urls = try? fm.contentsOfDirectory(at: start, includingPropertiesForKeys: keys) {
            urls.forEach(add)
        }
        return result
    }

    private static func isSame(_ a: Node, _ b: Node, _ o: FolderComparisonOptions) -> Bool {
        if a.isDir != b.isDir { return false }
        if a.isDir { return true }
        if a.size != b.size { return false }
        if o.compareContents {
            guard let ha = FileHasher.sha256(of: a.url), let hb = FileHasher.sha256(of: b.url) else { return false }
            return ha == hb
        }
        guard let da = a.modified, let db = b.modified else { return true }
        return abs(da.timeIntervalSince(db)) <= o.dateTolerance
    }
}
