import Foundation

public struct PaneID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let raw: UUID
    public init(_ raw: UUID = UUID()) { self.raw = raw }
    public var description: String { String(raw.uuidString.prefix(8)) }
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

    public init(id: PaneID = PaneID(), url: URL, parent: PaneID?, branch: Int, isPinned: Bool) {
        self.id = id
        self.url = url
        self.parent = parent
        self.branch = branch
        self.isPinned = isPinned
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
        while let p = cur { out.insert(p, at: 0); cur = nodes[p]?.parent }
        return out
    }

    /// The child of `parent` showing `url`, if one is open.
    public func child(of parent: PaneID, showing url: URL) -> PaneID? {
        children(of: parent).first { nodes[$0]?.url.standardizedFileURL == url.standardizedFileURL }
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
        guard let p = nodes[parent] else { return nil }
        if let existing = child(of: parent, showing: url) {
            if pin { nodes[existing]?.isPinned = true }
            return existing
        }
        if !pin {
            for sibling in children(of: parent) where nodes[sibling]?.isPinned == false {
                close(sibling)
            }
        }
        let branch: Int
        if p.parent == nil {
            nextBranch += 1
            branch = nextBranch
        } else {
            branch = p.branch
        }
        let node = PaneNode(url: url, parent: parent, branch: branch, isPinned: pin)
        insert(node)
        return node.id
    }

    /// Closes a pane and everything opened from it.
    public mutating func close(_ id: PaneID) {
        for c in children(of: id) { close(c) }
        nodes[id] = nil
        order.removeAll { $0 == id }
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
