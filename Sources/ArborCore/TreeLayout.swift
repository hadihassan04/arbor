import CoreGraphics

/// Places panes as a tidy left-to-right tree: each child column sits to the right
/// of its parent, and each parent is vertically centred on the block of its children.
/// Multiple roots are stacked top to bottom.
public struct TreeLayout: Sendable {
    public var horizontalGap: CGFloat
    public var verticalGap: CGFloat
    public var rootGap: CGFloat

    public init(horizontalGap: CGFloat = 80, verticalGap: CGFloat = 32, rootGap: CGFloat = 64) {
        self.horizontalGap = horizontalGap
        self.verticalGap = verticalGap
        self.rootGap = rootGap
    }

    /// - Parameters:
    ///   - graph: the pane tree.
    ///   - size: the size each pane wants on the canvas.
    ///   - childOrder: optional reordering of a pane's children (e.g. by the row order
    ///     in the parent so lines don't cross). Defaults to opening order.
    public func layout(
        _ graph: CanvasGraph,
        size: (PaneID) -> CGSize,
        childOrder: ((PaneID, [PaneID]) -> [PaneID])? = nil
    ) -> [PaneID: CGRect] {
        var frames: [PaneID: CGRect] = [:]
        var blockHeight: [PaneID: CGFloat] = [:]

        func kids(_ id: PaneID) -> [PaneID] {
            let c = graph.children(of: id)
            return childOrder?(id, c) ?? c
        }

        // Pass 1: height of each subtree block (post-order).
        @discardableResult
        func measure(_ id: PaneID) -> CGFloat {
            let own = size(id).height
            let c = kids(id)
            let childrenHeight = c.isEmpty ? 0
                : c.map { measure($0) }.reduce(0, +) + verticalGap * CGFloat(c.count - 1)
            let h = max(own, childrenHeight)
            blockHeight[id] = h
            return h
        }

        // Pass 2: assign frames (pre-order).
        func place(_ id: PaneID, x: CGFloat, top: CGFloat) {
            let s = size(id)
            let block = blockHeight[id] ?? s.height
            frames[id] = CGRect(x: x, y: top + (block - s.height) / 2, width: s.width, height: s.height)
            let c = kids(id)
            guard !c.isEmpty else { return }
            let childrenHeight = c.map { blockHeight[$0] ?? 0 }.reduce(0, +) + verticalGap * CGFloat(c.count - 1)
            var y = top + (block - childrenHeight) / 2
            let childX = x + s.width + horizontalGap
            for child in c {
                place(child, x: childX, top: y)
                y += (blockHeight[child] ?? 0) + verticalGap
            }
        }

        var top: CGFloat = 0
        for root in graph.roots {
            let h = measure(root)
            place(root, x: 0, top: top)
            top += h + rootGap
        }
        return frames
    }

    /// Bounding box of all frames, or `.zero` when empty.
    public static func bounds(_ frames: [PaneID: CGRect]) -> CGRect {
        frames.values.reduce(CGRect.null) { $0.union($1) }.standardizedOrZero
    }
}

extension CGRect {
    var standardizedOrZero: CGRect { isNull ? .zero : standardized }
}
