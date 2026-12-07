import Foundation

public enum SortKey: String, CaseIterable, Codable, Sendable {
    case name, size, dateModified, dateCreated, kind

    public var title: String {
        switch self {
        case .name: "Name"
        case .size: "Size"
        case .dateModified: "Date Modified"
        case .dateCreated: "Date Created"
        case .kind: "Kind"
        }
    }
}

public struct FileSortOrder: Hashable, Codable, Sendable {
    public var key: SortKey
    public var ascending: Bool
    public var foldersFirst: Bool

    public init(key: SortKey = .name, ascending: Bool = true, foldersFirst: Bool = true) {
        self.key = key
        self.ascending = ascending
        self.foldersFirst = foldersFirst
    }

    /// Clicking a column header: same key flips direction, new key uses its natural default.
    public mutating func toggle(_ newKey: SortKey) {
        if newKey == key {
            ascending.toggle()
        } else {
            key = newKey
            // Names read A→Z; sizes and dates are most useful largest/newest first.
            ascending = (newKey == .name || newKey == .kind)
        }
    }

    /// `size` supplies sizes the items don't carry themselves (measured folders and packages).
    public func sorted(_ items: [FileItem], size: (FileItem) -> Int64? = { $0.size }) -> [FileItem] {
        guard items.count > 1 else { return items }
        switch key {
        case .size:
            // Pre-extract sizes in O(N) instead of O(N log N) dictionary lookups during sort.
            let keys = items.map { size($0) ?? -1 }
            return sortByKey(items, keys: keys)
        case .dateModified:
            let keys = items.map { $0.dateModified?.timeIntervalSinceReferenceDate ?? -Double.greatestFiniteMagnitude }
            return sortByKey(items, keys: keys)
        case .dateCreated:
            let keys = items.map { $0.dateCreated?.timeIntervalSinceReferenceDate ?? -Double.greatestFiniteMagnitude }
            return sortByKey(items, keys: keys)
        case .name:
            return items.sorted { a, b in
                if foldersFirst, a.isFolder != b.isFolder { return a.isFolder }
                let r = a.name.localizedStandardCompare(b.name)
                return ascending ? r == .orderedAscending : r == .orderedDescending
            }
        case .kind:
            return items.sorted { a, b in
                if foldersFirst, a.isFolder != b.isFolder { return a.isFolder }
                let r = (a.kind ?? "").localizedStandardCompare(b.kind ?? "")
                if r == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
                return ascending ? r == .orderedAscending : r == .orderedDescending
            }
        }
    }

    private func sortByKey<K: Comparable>(_ items: [FileItem], keys: [K]) -> [FileItem] {
        var indices = Array(items.indices)
        indices.sort { i, j in
            let a = items[i], b = items[j]
            if foldersFirst, a.isFolder != b.isFolder { return a.isFolder }
            let ka = keys[i], kb = keys[j]
            if ka != kb { return ascending ? ka < kb : ka > kb }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return indices.map { items[$0] }
    }
}
