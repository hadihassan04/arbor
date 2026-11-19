import Foundation

/// Per-pane view state that is worth persisting.
public struct PaneViewState: Codable, Equatable, Sendable {
    public var sort: FileSortOrder
    public var filterText: String
    public var isFilterVisible: Bool
    /// Selecting a single file opens/updates the pane's linked preview.
    public var autoPreview: Bool
    /// List rows or icon grid. Missing in workspaces saved before view modes existed.
    public var viewMode: PaneViewMode
    /// Thumbnail edge length in icon mode (points).
    public var thumbnailSize: Double
    /// Taller list rows with small thumbnails instead of 16 pt icons.
    public var largeListIcons: Bool

    public init(sort: FileSortOrder = FileSortOrder(), filterText: String = "", isFilterVisible: Bool = false,
                autoPreview: Bool = false, viewMode: PaneViewMode = .list,
                thumbnailSize: Double = IconGrid.defaultThumbnail, largeListIcons: Bool = false) {
        self.sort = sort
        self.filterText = filterText
        self.isFilterVisible = isFilterVisible
        self.autoPreview = autoPreview
        self.viewMode = viewMode
        self.thumbnailSize = thumbnailSize
        self.largeListIcons = largeListIcons
    }

    private enum CodingKeys: String, CodingKey {
        case sort, filterText, isFilterVisible, autoPreview, viewMode, thumbnailSize, largeListIcons
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sort = try c.decode(FileSortOrder.self, forKey: .sort)
        filterText = try c.decode(String.self, forKey: .filterText)
        isFilterVisible = try c.decode(Bool.self, forKey: .isFilterVisible)
        autoPreview = try c.decodeIfPresent(Bool.self, forKey: .autoPreview) ?? false
        // Unknown modes (from a newer version) fall back to the list.
        viewMode = (try? c.decodeIfPresent(PaneViewMode.self, forKey: .viewMode)) ?? .list
        thumbnailSize = IconGrid.clampThumbnail(
            try c.decodeIfPresent(Double.self, forKey: .thumbnailSize) ?? IconGrid.defaultThumbnail)
        largeListIcons = try c.decodeIfPresent(Bool.self, forKey: .largeListIcons) ?? false
    }
}

/// A saved canvas: the folder graph plus per-pane view state, zoom and scroll offset.
public struct PaneOffset: Codable, Equatable, Sendable {
    public var id: PaneID
    public var dx: Double
    public var dy: Double
    public init(id: PaneID, dx: Double, dy: Double) { self.id = id; self.dx = dx; self.dy = dy }
}

/// A pane the user resized by hand (canvas points).
public struct PaneSize: Codable, Equatable, Sendable {
    public var id: PaneID
    public var width: Double
    public var height: Double
    public init(id: PaneID, width: Double, height: Double) { self.id = id; self.width = width; self.height = height }
}

public struct WorkspaceSnapshot: Codable, Equatable, Identifiable, Sendable {
    public struct PaneEntry: Codable, Equatable, Sendable {
        public var id: PaneID
        public var state: PaneViewState
        public init(id: PaneID, state: PaneViewState) { self.id = id; self.state = state }
    }

    public var id: UUID
    public var name: String
    public var date: Date
    public var graph: CanvasGraph
    public var panes: [PaneEntry]
    public var zoom: Double
    public var offsetX: Double
    public var offsetY: Double
    public var showHidden: Bool
    public var activePane: PaneID?
    /// Panes the user moved by hand: offset from the automatic layout, applied to the
    /// pane and its subtree. Optional so older saved workspaces still decode.
    public var manualOffsets: [PaneOffset]?
    /// Panes resized by hand. Optional so older saved workspaces still decode.
    public var customSizes: [PaneSize]?

    public init(id: UUID = UUID(), name: String, date: Date = Date(), graph: CanvasGraph,
                panes: [PaneEntry] = [], zoom: Double = 1, offsetX: Double = 40, offsetY: Double = 40,
                showHidden: Bool = false, activePane: PaneID? = nil, manualOffsets: [PaneOffset]? = nil,
                customSizes: [PaneSize]? = nil) {
        self.id = id
        self.name = name
        self.date = date
        self.graph = graph
        self.panes = panes
        self.zoom = zoom
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.showHidden = showHidden
        self.activePane = activePane
        self.manualOffsets = manualOffsets
        self.customSizes = customSizes
    }

    public func state(for pane: PaneID) -> PaneViewState {
        panes.first { $0.id == pane }?.state ?? PaneViewState()
    }
}

/// On-disk list of saved workspaces (atomic JSON writes).
public struct WorkspaceStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Arbor", isDirectory: true)
    }

    public static var standard: WorkspaceStore {
        WorkspaceStore(url: defaultDirectory.appendingPathComponent("workspaces.json"))
    }

    /// The auto-saved last session lives next to the workspaces file.
    public static var lastSession: WorkspaceStore {
        WorkspaceStore(url: defaultDirectory.appendingPathComponent("session.json"))
    }

    public func load() -> [WorkspaceSnapshot] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([WorkspaceSnapshot].self, from: data)) ?? []
    }

    public func save(_ items: [WorkspaceSnapshot]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(items).write(to: url, options: .atomic)
    }
}
