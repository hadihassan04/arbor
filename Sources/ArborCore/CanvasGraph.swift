import Foundation

public struct PaneID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let raw: UUID
    public init(_ raw: UUID = UUID()) { self.raw = raw }
    public var description: String { String(raw.uuidString.prefix(8)) }
}

/// What a pane shows: a folder listing, or a preview of one file.
public enum PaneKind: String, Codable, Sendable {
    case folder
    case preview
}

public struct PaneNode: Identifiable, Hashable, Codable, Sendable {
    public let id: PaneID
    public var url: URL
    public var parent: PaneID?
    /// Index into `BranchPalette`. Every child of a root starts a new branch;
    /// deeper panes inherit their parent's branch.
    public var branch: Int
    /// Pinned panes survive when a sibling is opened by a plain click.
    public var isPinned: Bool
    /// Folder pane or file preview. Preview panes never have children.
    public var kind: PaneKind

    public init(id: PaneID = PaneID(), url: URL, parent: PaneID?, branch: Int, isPinned: Bool,
                kind: PaneKind = .folder) {
        self.id = id
        self.url = url
        self.parent = parent
        self.branch = branch
        self.isPinned = isPinned
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey { case id, url, parent, branch, isPinned, kind }

    /// `kind` is optional on disk: workspaces saved before previews existed only had folders.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(PaneID.self, forKey: .id)
        url = try c.decode(URL.self, forKey: .url)
        parent = try c.decodeIfPresent(PaneID.self, forKey: .parent)
        branch = try c.decode(Int.self, forKey: .branch)
        isPinned = try c.decode(Bool.self, forKey: .isPinned)
        kind = try c.decodeIfPresent(PaneKind.self, forKey: .kind) ?? .folder
    }
}

/// The folder graph: one or more root panes, each with a tree of child panes.
public struct CanvasGraph: Codable, Equatable, Sendable {
    public private(set) var nodes: [PaneID: PaneNode] = [:]
    /// Insertion order of all panes; children are listed in the order they were opened.
    public private(set) var order: [PaneID] = []
    private var nextBranch = 0

    public init() {}

    public var roots: [PaneID] { order.filter { nodes[$0]?.parent == nil } }
    public var count: Int { order.count }
    public subscript(id: PaneID) -> PaneNode? { nodes[id] }

    public func children(of id: PaneID) -> [PaneID] {
        order.filter { nodes[$0]?.parent == id }
    }

    public func depth(of id: PaneID) -> Int {
        var d = 0, cur = nodes[id]?.parent
        while let p = cur { d += 1; cur = nodes[p]?.parent }
        return d
    }

    /// Ancestors from the root down to (not including) `id`.
    public func ancestors(of id: PaneID) -> [PaneID] {
        var out: [PaneID] = [], cur = nodes[id]?.parent
        while let p = cur { out.append(p); cur = nodes[p]?.parent }
        out.reverse()
        return out
    }

    /// The child of `parent` showing `url`, if one is open.
    public func child(of parent: PaneID, showing url: URL) -> PaneID? {
        let target = url.standardizedFileURL
        return children(of: parent).first { nodes[$0]?.url.standardizedFileURL == target }
    }

    @discardableResult
    public mutating func addRoot(_ url: URL) -> PaneID {
        let node = PaneNode(url: url, parent: nil, branch: 0, isPinned: true)
        insert(node)
        return node.id
    }

    /// Opens `url` as a child pane of `parent`.
    /// - If that folder is already open under `parent`, returns the existing pane.
    /// - A plain open (`pin == false`) first closes unpinned siblings (and their
    ///   subtrees), so clicking through folders behaves like a column browser.
    /// - A pinned open (⌘-click) keeps existing siblings and adds a new branch.
    @discardableResult
    public mutating func openChild(_ url: URL, from parent: PaneID, pin: Bool = false) -> PaneID? {
        guard let p = nodes[parent], p.kind == .folder else { return nil }
        if let existing = child(of: parent, showing: url) {
            if pin { nodes[existing]?.isPinned = true }
            return existing
        }
        if !pin {
            for sibling in children(of: parent) where nodes[sibling]?.isPinned == false {
                close(sibling)
            }
        }
        let node = PaneNode(url: url, parent: parent, branch: branchForChild(of: p), isPinned: pin)
        insert(node)
        return node.id
    }

    /// Preview panes opened from `parent`, in opening order.
    public func previews(of parent: PaneID) -> [PaneID] {
        children(of: parent).filter { nodes[$0]?.kind == .preview }
    }

    /// The unpinned preview of `parent` (there is at most one), which follows the selection.
    public func previewChild(of parent: PaneID) -> PaneID? {
        previews(of: parent).first { nodes[$0]?.isPinned == false }
    }

    /// Shows `file` in a preview pane linked to the folder pane `parent`.
    /// - If a preview of that file is already open there, returns it (pinning it if `pin`).
    /// - A plain open (`pin == false`) re-targets the parent's unpinned preview, so moving
    ///   through files updates one pane; it creates the preview if there is none.
    /// - A pinned open adds a new pinned preview and leaves the others alone.
    /// Returns nil if `parent` is missing or is itself a preview.
    @discardableResult
    public mutating func openPreview(_ file: URL, from parent: PaneID, pin: Bool = false) -> PaneID? {
        guard let p = nodes[parent], p.kind == .folder else { return nil }
        let target = file.standardizedFileURL
        let existing = previews(of: parent)
        if let same = existing.first(where: { nodes[$0]?.url.standardizedFileURL == target }) {
            if pin { nodes[same]?.isPinned = true }
            return same
        }
        if !pin, let reusable = previewChild(of: parent) {
            nodes[reusable]?.url = file
            return reusable
        }
        let node = PaneNode(url: file, parent: parent, branch: branchForChild(of: p), isPinned: pin, kind: .preview)
        insert(node)
        return node.id
    }

    /// Children of a root start new branches; deeper panes inherit their parent's branch.
    private mutating func branchForChild(of parent: PaneNode) -> Int {
        guard parent.parent == nil else { return parent.branch }
        nextBranch += 1
        return nextBranch
    }

    /// Closes a pane and everything opened from it.
    public mutating func close(_ id: PaneID) {
        var removed: Set<PaneID> = [id]
        // `order` is topological (parents precede children), so one pass finds the whole subtree.
        for pane in order where nodes[pane]?.parent.map(removed.contains) == true {
            removed.insert(pane)
        }
        for pane in removed { nodes[pane] = nil }
        order.removeAll { removed.contains($0) }
    }

    /// Re-points a pane at another folder (e.g. navigating "up"); closes its children.
    public mutating func retarget(_ id: PaneID, to url: URL) {
        guard nodes[id] != nil else { return }
        for c in children(of: id) { close(c) }
        nodes[id]?.url = url
    }

    public mutating func setPinned(_ id: PaneID, _ pinned: Bool) {
        nodes[id]?.isPinned = pinned
    }

    public mutating func removeAll() {
        nodes = [:]; order = []; nextBranch = 0
    }

    private mutating func insert(_ node: PaneNode) {
        nodes[node.id] = node
        order.append(node.id)
    }
}
