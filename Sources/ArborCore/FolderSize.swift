import Foundation

/// Measures the total size of a folder's contents.
public enum FolderSizer {
    /// Sums the sizes of every file under `url`, the same logical bytes the file rows show.
    /// Hidden files and package contents count; symlinks are not followed, other mounted
    /// volumes nested inside (like `/System/Volumes/Data`) are skipped, and unreadable
    /// subfolders are left out (an unreadable folder measures 0). Returns nil only if the
    /// current task is cancelled midway. Folders in `skipping` (absolute paths) are not entered.
    ///
    /// Reads each folder with getattrlistbulk(2), one call per batch of entries instead of a
    /// stat per file: about twice as fast as FileManager's enumerator, same totals.
    public static func size(of url: URL, skipping: Set<String> = []) -> Int64? {
        let root = url.standardizedFileURL.path
        let mounts = Set((FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? [])
            .map(\.standardizedFileURL.path)).subtracting([root])
        let skip = skipping.union(mounts)
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
        // Data plus resource fork, like `totalFileSize` (custom folder icons live in a resource fork).
        request.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH) | attrgroup_t(ATTR_FILE_RSRCLENGTH)
        let bufferSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        var total: Int64 = 0
        var pending = [root]
        var visited = 0
        while let dir = pending.popLast() {
            visited += 1
            if visited & 63 == 0, Task.isCancelled { return nil }
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            while case let count = getattrlistbulk(fd, &request, buffer, bufferSize, 0), count > 0 {
                var entry = buffer
                for _ in 0..<count {
                    // Layout: length, returned attributes, name reference, object type, then for
                    // files the data and resource fork lengths.
                    var field = entry + MemoryLayout<UInt32>.size
                    let returned = field.load(as: attribute_set_t.self)
                    field += MemoryLayout<attribute_set_t>.size
                    let nameRef = field.load(as: attrreference_t.self)
                    let name = (field + Int(nameRef.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                    field += MemoryLayout<attrreference_t>.size
                    let type = field.load(as: fsobj_type_t.self)
                    field += MemoryLayout<fsobj_type_t>.size
                    if type == VDIR.rawValue {
                        let path = (dir == "/" ? "" : dir) + "/" + String(cString: name)
                        if !skip.contains(path) { pending.append(path) }
                    } else if !(name[0] == 0x2E && name[1] == 0x5F) {
                        // FileManager's enumerator leaves out AppleDouble "._" files (it treats
                        // them as resource forks), so they don't count here either.
                        for fork in [ATTR_FILE_DATALENGTH, ATTR_FILE_RSRCLENGTH] where returned.fileattr & attrgroup_t(fork) != 0 {
                            total += field.loadUnaligned(as: off_t.self)
                            field += MemoryLayout<off_t>.size
                        }
                    }
                    entry += Int(entry.load(as: UInt32.self))
                }
            }
        }
        return total
    }

    /// Maps a canonical path reported by FSEvents back under `root`, the URL a pane shows
    /// (which may differ from its canonical form, e.g. `/var` vs `/private/var`).
    /// Returns nil for paths outside `root`.
    public static func relocate(_ canonicalPath: String, from canonicalRoot: String, to root: URL) -> URL? {
        if canonicalPath == canonicalRoot { return root }
        let prefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
        guard canonicalPath.hasPrefix(prefix) else { return nil }
        return root.appendingPathComponent(String(canonicalPath.dropFirst(prefix.count)))
    }
}

/// Measured folder sizes, shared by every pane, with a policy for when to measure again.
public struct FolderSizeCache: Sendable, Codable {
    public struct Entry: Sendable, Equatable, Codable {
        public var bytes: Int64
        /// When the walk that produced `bytes` started.
        public var measuredAt: Date
        /// How long that walk took.
        public var duration: TimeInterval
        /// Last time something inside changed, if after `measuredAt`.
        public var changedAt: Date?

        public var isStale: Bool { changedAt.map { $0 > measuredAt } ?? false }
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public func entry(for url: URL) -> Entry? { entries[url.standardizedFileURL.path] }

    public mutating func store(_ bytes: Int64, for url: URL, measuredAt: Date, duration: TimeInterval) {
        let key = url.standardizedFileURL.path
        // A change seen while the walk ran may not be counted: keep it so the folder stays stale.
        let changed = entries[key]?.changedAt.flatMap { $0 > measuredAt ? $0 : nil }
        entries[key] = Entry(bytes: bytes, measuredAt: measuredAt, duration: duration, changedAt: changed)
    }

    /// Something changed at `url`: it and every cached folder containing it are out of date.
    /// Their last sizes stay available until they are measured again.
    public mutating func invalidate(_ url: URL, at date: Date = Date()) {
        var path = url.standardizedFileURL.path
        while true {
            entries[path]?.changedAt = date
            if path == "/" || path.isEmpty { break }
            path = (path as NSString).deletingLastPathComponent
        }
    }

    /// When `url` should be measured: never measured → now; up to date → nil; stale → after a
    /// cool-down that grows with how long its last walk took, so a big folder that changes all
    /// the time (a home folder, `~/Library`) isn't walked back to back.
    public func dueDate(for url: URL) -> Date? {
        guard let e = entry(for: url) else { return .distantPast }
        guard e.isStale else { return nil }
        return e.measuredAt.addingTimeInterval(Self.coolDown(after: e.duration))
    }

    public static func coolDown(after duration: TimeInterval) -> TimeInterval { max(5, duration * 10) }

    /// For sizes loaded from disk: anything may have changed while the app wasn't running, so
    /// every entry is stale. The sizes still show at once and are re-measured in the background.
    public mutating func markAllChanged(at date: Date = Date()) {
        for key in entries.keys { entries[key]?.changedAt = date }
    }

    /// Keeps the `limit` most recently measured entries, so the saved cache stays small.
    public mutating func prune(keeping limit: Int) {
        guard entries.count > limit else { return }
        let kept = entries.sorted { $0.value.measuredAt > $1.value.measuredAt }.prefix(limit)
        entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    public var count: Int { entries.count }
}
