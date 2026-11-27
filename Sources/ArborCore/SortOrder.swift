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
        items.sorted { a, b in
            if foldersFirst, a.isFolder != b.isFolder { return a.isFolder }
            let r = key == .size ? Self.cmp(size(a) ?? -1, size(b) ?? -1) : compare(a, b)
            if r == .orderedSame {
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            return ascending ? r == .orderedAscending : r == .orderedDescending
        }
    }

    private func compare(_ a: FileItem, _ b: FileItem) -> ComparisonResult {
        switch key {
        case .name:
            return a.name.localizedStandardCompare(b.name)
        case .size:
            return Self.cmp(a.size ?? -1, b.size ?? -1)
        case .dateModified:
            return Self.cmp(a.dateModified ?? .distantPast, b.dateModified ?? .distantPast)
        case .dateCreated:
            return Self.cmp(a.dateCreated ?? .distantPast, b.dateCreated ?? .distantPast)
        case .kind:
            return (a.kind ?? "").localizedStandardCompare(b.kind ?? "")
        }
    }

    private static func cmp<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }
}
