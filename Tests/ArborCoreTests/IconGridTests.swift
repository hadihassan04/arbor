import CoreGraphics
import Foundation
import Testing
@testable import ArborCore

@Suite struct IconGridTests {
    /// A grid with exactly `columns` columns at thumbnail size 96.
    private func grid(columns: Int) -> IconGrid {
        IconGrid(width: IconGrid.width(columns: columns, thumbnail: 96), thumbnail: 96)
    }

    @Test func columnsReflowToWidth() {
        #expect(grid(columns: 1).columns == 1)
        #expect(grid(columns: 4).columns == 4)
        // A little narrower than four columns needs drops to three.
        #expect(IconGrid(width: IconGrid.width(columns: 4, thumbnail: 96) - 1, thumbnail: 96).columns == 3)
        // Never zero, even for absurdly narrow panes.
        #expect(IconGrid(width: 10, thumbnail: 256).columns == 1)
        // Bigger thumbnails, fewer columns.
        #expect(IconGrid(width: 600, thumbnail: 208).columns < IconGrid(width: 600, thumbnail: 64).columns)
    }

    @Test func cellsStretchToFillTheRow() {
        let g = IconGrid(width: 500, thumbnail: 96)
        let used = IconGrid.padding * 2 + CGFloat(g.columns) * g.cellWidth + CGFloat(g.columns - 1) * IconGrid.spacing
        #expect(abs(used - 500) < 0.001)
        #expect(g.cellWidth >= IconGrid.minCellWidth(thumbnail: 96))
    }

    @Test func thumbnailSizeIsClamped() {
        #expect(IconGrid(width: 400, thumbnail: 1).thumbnail == CGFloat(IconGrid.thumbnailRange.lowerBound))
        #expect(IconGrid(width: 400, thumbnail: 1000).thumbnail == CGFloat(IconGrid.thumbnailRange.upperBound))
        #expect(IconGrid.clampThumbnail(.nan) == IconGrid.defaultThumbnail)
    }

    @Test func rowsAndPositions() {
        let g = grid(columns: 3)
        #expect(g.rows(count: 0) == 0)
        #expect(g.rows(count: 3) == 1)
        #expect(g.rows(count: 7) == 3)
        #expect(g.row(of: 5) == 1 && g.column(of: 5) == 2)
        #expect(g.cellMinY(0) == IconGrid.padding)
        #expect(g.cellMinY(2) == IconGrid.padding)
        #expect(g.cellMinY(3) == IconGrid.padding + g.cellHeight + IconGrid.spacing)
        #expect(g.thumbnailMidY(0) == IconGrid.padding + IconGrid.thumbnailInset + 48)
        #expect(g.contentHeight(count: 4) == IconGrid.padding * 2 + g.cellHeight * 2 + IconGrid.spacing)
    }

    @Test func arrowKeysMoveInTheGrid() {
        // 3 columns, 8 items:
        // 0 1 2
        // 3 4 5
        // 6 7
        let g = grid(columns: 3)
        #expect(g.step(from: 4, .left, count: 8) == .to(3))
        #expect(g.step(from: 4, .right, count: 8) == .to(5))
        #expect(g.step(from: 4, .up, count: 8) == .to(1))
        #expect(g.step(from: 4, .down, count: 8) == .to(7))
        // Edges.
        #expect(g.step(from: 3, .left, count: 8) == .leftEdge)
        #expect(g.step(from: 5, .right, count: 8) == .rightEdge)
        #expect(g.step(from: 7, .right, count: 8) == .rightEdge)   // last item
        #expect(g.step(from: 1, .up, count: 8) == nil)
        #expect(g.step(from: 7, .down, count: 8) == nil)
        // Down into a partial last row lands on its last item.
        #expect(g.step(from: 5, .down, count: 8) == .to(7))
    }

    @Test func arrowKeysWithoutSelection() {
        let g = grid(columns: 3)
        #expect(g.step(from: nil, .down, count: 5) == .to(0))
        #expect(g.step(from: nil, .right, count: 5) == .to(0))
        #expect(g.step(from: nil, .up, count: 5) == .to(4))
        #expect(g.step(from: nil, .left, count: 5) == .to(4))
        #expect(g.step(from: nil, .down, count: 0) == nil)
        #expect(g.step(from: 9, .down, count: 5) == .to(0))   // stale index
    }

    @Test func singleColumnBehavesLikeAList() {
        let g = grid(columns: 1)
        #expect(g.step(from: 2, .down, count: 5) == .to(3))
        #expect(g.step(from: 2, .up, count: 5) == .to(1))
        #expect(g.step(from: 2, .left, count: 5) == .leftEdge)
        #expect(g.step(from: 2, .right, count: 5) == .rightEdge)
    }

    @Test func pageMovesByRows() {
        let g = grid(columns: 4)
        #expect(g.index(from: 1, movingRows: 2, count: 20) == 9)
        #expect(g.index(from: 1, movingRows: 10, count: 20) == 19)
        #expect(g.index(from: 9, movingRows: -10, count: 20) == 0)
        #expect(g.index(from: nil, movingRows: 3, count: 20) == 0)
        #expect(g.index(from: nil, movingRows: -3, count: 20) == 19)
        #expect(g.index(from: 0, movingRows: 1, count: 0) == nil)
    }
}
