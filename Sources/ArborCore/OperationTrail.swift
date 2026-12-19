import Foundation

/// A single source → destination file move (or trash relocation).
public struct FileMove: Equatable, Sendable {
    public let source: URL
    public let destination: URL
    /// If the move replaced an existing item by trashing it first, this is its URL in Trash.
    public let replacedTrashURL: URL?

    public init(source: URL, destination: URL, replacedTrashURL: URL? = nil) {
        self.source = source
        self.destination = destination
        self.replacedTrashURL = replacedTrashURL
    }
}

/// High-level category for an operation in the Trail.
public enum OperationKind: String, Sendable, Equatable, CaseIterable {
    case move
    case copy
    case duplicate
    case rename
    case trash
    case newFolder
    case alias
    case compress

    /// Short plain label used in menus and accessibility tooltips.
    public var label: String {
        switch self {
        case .move: "Move"
        case .copy: "Copy"
        case .duplicate: "Duplicate"
        case .rename: "Rename"
        case .trash: "Trash"
        case .newFolder: "New Folder"
        case .alias: "Alias"
        case .compress: "Compress"
        }
    }
}

/// Concrete data needed to display and reverse a file operation.
public enum OperationPayload: Equatable, Sendable {
    case move([FileMove])
    case copy(sources: [URL], destinations: [URL])
    case duplicate(sources: [URL], destinations: [URL])
    case rename(from: URL, to: URL)
    case trash([FileMove])
    case newFolder(URL)
    case newFolderWithSelection(folder: URL, moved: [FileMove])
    case alias(sources: [URL], created: [URL])
    case compress(sources: [URL], archive: URL)

    public var kind: OperationKind {
        switch self {
        case .move: .move
        case .copy: .copy
        case .duplicate: .duplicate
        case .rename: .rename
        case .trash: .trash
        case .newFolder, .newFolderWithSelection: .newFolder
        case .alias: .alias
        case .compress: .compress
        }
    }

    public var itemCount: Int {
        switch self {
        case let .move(pairs): pairs.count
        case let .copy(_, destinations): destinations.count
        case let .duplicate(_, destinations): destinations.count
        case .rename: 1
        case let .trash(pairs): pairs.count
        case .newFolder: 1
        case let .newFolderWithSelection(_, moved): moved.count
        case let .alias(_, created): created.count
        case let .compress(sources, _): sources.count
        }
    }

    /// Primary item URL as it exists when the operation is applied.
    public var appliedItemURL: URL? {
        switch self {
        case let .move(pairs): pairs.first?.destination
        case let .copy(_, destinations): destinations.first
        case let .duplicate(_, destinations): destinations.first
        case let .rename(_, to): to
        case let .trash(pairs): pairs.first?.destination
        case let .newFolder(url): url
        case let .newFolderWithSelection(folder, _): folder
        case let .alias(_, created): created.first
        case let .compress(_, archive): archive
        }
    }

    /// Primary source URL before the operation ran.
    public var originalItemURL: URL? {
        switch self {
        case let .move(pairs): pairs.first?.source
        case let .copy(sources, _): sources.first
        case let .duplicate(sources, _): sources.first
        case let .rename(from, _): from
        case let .trash(pairs): pairs.first?.source
        case let .newFolder(url): url
        case let .newFolderWithSelection(_, moved): moved.first?.source
        case let .alias(sources, _): sources.first
        case let .compress(sources, _): sources.first
        }
    }

    /// Destination folder URL for operations that place items into a folder.
    public var destinationFolderURL: URL? {
        switch self {
        case let .move(pairs): pairs.first?.destination.deletingLastPathComponent()
        case let .copy(_, destinations): destinations.first?.deletingLastPathComponent()
        case let .newFolderWithSelection(folder, _): folder
        default: nil
        }
    }

    /// Whether this operation can be redone after being undone.
    public var supportsRedo: Bool {
        switch self {
        case .move, .rename, .trash, .newFolderWithSelection:
            true
        case .copy, .duplicate, .newFolder, .alias, .compress:
            false
        }
    }
}

/// One recorded file operation in the Trail.
public struct TrailEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public var payload: OperationPayload
    public var isUndone: Bool

    public init(id: UUID = UUID(), timestamp: Date = Date(), payload: OperationPayload, isUndone: Bool = false) {
        self.id = id
        self.timestamp = timestamp
        self.payload = payload
        self.isUndone = isUndone
    }

    public var kind: OperationKind { payload.kind }
    public var itemCount: Int { payload.itemCount }
    public var canUndo: Bool { !isUndone }
    public var canRedo: Bool { isUndone && payload.supportsRedo }

    /// Ultra-compact relative timestamp ("now", "14s", "3m", "2h", "1d").
    public func compactAge(relativeTo now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(timestamp)))
        if seconds < 5 { return "now" }
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        return "\(hours / 24)d"
    }
}

/// Ordered, bounded history of file operations (most recent first).
public struct TrailHistory: Equatable, Sendable {
    public static let defaultLimit = 100

    public private(set) var entries: [TrailEntry] = []
    public let limit: Int

    public init(limit: Int = TrailHistory.defaultLimit) {
        self.limit = max(1, limit)
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    /// The most recent operation that has not been undone.
    public var latestUndoable: TrailEntry? {
        entries.first { $0.canUndo }
    }

    /// The most recent undone operation that supports redo.
    public var latestRedoable: TrailEntry? {
        entries.first { $0.canRedo }
    }

    @discardableResult
    public mutating func record(_ payload: OperationPayload, at date: Date = Date()) -> TrailEntry {
        let entry = TrailEntry(timestamp: date, payload: payload)
        entries.insert(entry, at: 0)
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
        return entry
    }

    public mutating func markUndone(_ id: UUID, updatedPayload: OperationPayload? = nil) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].isUndone = true
        if let updatedPayload { entries[i].payload = updatedPayload }
    }

    public mutating func markRedone(_ id: UUID, updatedPayload: OperationPayload? = nil) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].isUndone = false
        if let updatedPayload { entries[i].payload = updatedPayload }
    }

    public mutating func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    public mutating func clear() {
        entries.removeAll()
    }
}
