import CoreGraphics
import Foundation

/// How a folder pane shows its items.
public enum PaneViewMode: String, Codable, CaseIterable, Sendable {
    /// Rows with name, size and date columns.
    case list
    /// A grid of large thumbnails with the name under each.
    case icons
}

/// Thumbnail edge lengths (points) offered as presets for the icon grid.
public enum ThumbnailSizePreset: Double, CaseIterable, Sendable {
    case small = 64, medium = 96, large = 144, extraLarge = 208

    public var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .extraLarge: "Extra Large"
        }
    }
}

/// Geometry of the icon grid in a pane: column count reflows to the available width,
/// and every cell has the same size, so positions follow from the item index alone.
public struct IconGrid: Equatable, Sendable {
    /// Range the thumbnail size slider covers (points).
    public static let thumbnailRange: ClosedRange<Double> = 48...256
    public static let defaultThumbnail: Double = ThumbnailSizePreset.medium.rawValue

    /// Space around the grid and between cells.
    public static let padding: CGFloat = 8
    public static let spacing: CGFloat = 8
    /// Inset of the thumbnail inside its selection highlight.
    public static let thumbnailInset: CGFloat = 4
    /// Room for a two-line name under the thumbnail.
    public static let labelHeight: CGFloat = 34

    public let thumbnail: CGFloat
    public let columns: Int
    /// Width of one column (cells stretch to fill the row).
    public let cellWidth: CGFloat

    public init(width: CGFloat, thumbnail: Double) {
        let t = CGFloat(Self.clampThumbnail(thumbnail))
        self.thumbnail = t
        let available = max(0, width - Self.padding * 2)
        let minCell = Self.minCellWidth(thumbnail: t)
        let cols = max(1, Int(((available + Self.spacing) / (minCell + Self.spacing)).rounded(.down)))
        columns = cols
        cellWidth = max(minCell, (available - Self.spacing * CGFloat(cols - 1)) / CGFloat(cols))
    }

    public static func clampThumbnail(_ t: Double) -> Double {
        guard t.isFinite else { return defaultThumbnail }
        return min(max(t, thumbnailRange.lowerBound), thumbnailRange.upperBound)
    }

    /// Narrowest a cell may get: the thumbnail plus its highlight inset and a little air.
    public static func minCellWidth(thumbnail t: CGFloat) -> CGFloat { t + thumbnailInset * 2 + 8 }

    /// Pane width that fits `columns` cells at thumbnail size `t`.
    public static func width(columns: Int, thumbnail t: Double) -> CGFloat {
        let c = CGFloat(max(1, columns))
        return padding * 2 + c * minCellWidth(thumbnail: CGFloat(clampThumbnail(t))) + (c - 1) * spacing
    }

    public var cellHeight: CGFloat { thumbnail + Self.thumbnailInset * 2 + Self.labelHeight }

    public func rows(count: Int) -> Int { count <= 0 ? 0 : (count + columns - 1) / columns }

    public func row(of index: Int) -> Int { index / columns }
    public func column(of index: Int) -> Int { index % columns }

    /// Height of the scrollable content for `count` items.
    public func contentHeight(count: Int) -> CGFloat {
        let r = CGFloat(rows(count: count))
        guard r > 0 else { return Self.padding * 2 }
        return Self.padding * 2 + r * cellHeight + (r - 1) * Self.spacing
    }

    /// Top of the cell at `index`, in content coordinates (before scrolling).
    public func cellMinY(_ index: Int) -> CGFloat {
        Self.padding + CGFloat(row(of: index)) * (cellHeight + Self.spacing)
    }

    /// Vertical centre of the thumbnail at `index`, in content coordinates.
    public func thumbnailMidY(_ index: Int) -> CGFloat {
        cellMinY(index) + Self.thumbnailInset + thumbnail / 2
    }

    // MARK: Keyboard navigation

    public enum Direction: Sendable { case left, right, up, down }

    /// Result of moving the keyboard cursor one step in the grid.
    public enum Step: Equatable, Sendable {
        /// Move to this item index.
        case to(Int)
        /// Left from the first column: the caller may hand focus to the parent pane.
        case leftEdge
        /// Right from the last column or last item: the caller may open a folder to the right.
        case rightEdge
    }

    /// Where the cursor goes from `current` (nil: nothing selected) among `count` items.
    /// Returns nil when there is nothing to move to (empty grid, or up from the first row).
    public func step(from current: Int?, _ direction: Direction, count: Int) -> Step? {
        guard count > 0 else { return nil }
        guard let current, current >= 0, current < count else {
            switch direction {
            case .right, .down: return .to(0)
            case .left, .up: return .to(count - 1)
            }
        }
        switch direction {
        case .left:
            return column(of: current) == 0 ? .leftEdge : .to(current - 1)
        case .right:
            let lastInRow = column(of: current) == columns - 1 || current == count - 1
            return lastInRow ? .rightEdge : .to(current + 1)
        case .up:
            return current - columns >= 0 ? .to(current - columns) : nil
        case .down:
            if current + columns < count { return .to(current + columns) }
            // Partial last row below: land on its last item, as Finder does.
            return row(of: current) < row(of: count - 1) ? .to(count - 1) : nil
        }
    }

    /// Index `rows` rows above (negative) or below (positive), clamped to the items.
    public func index(from current: Int?, movingRows rows: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current, current >= 0, current < count else { return rows > 0 ? 0 : count - 1 }
        return min(max(current + rows * columns, 0), count - 1)
    }
}
