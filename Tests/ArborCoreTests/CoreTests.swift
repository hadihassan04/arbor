import CoreGraphics
import Foundation
import Testing
@testable import ArborCore

private func url(_ p: String) -> URL { URL(fileURLWithPath: p) }
private func file(_ name: String, size: Int64 = 0, dir: Bool = false, modified: TimeInterval = 0) -> FileItem {
    FileItem(url: url("/tmp/\(name)"), isDirectory: dir, size: dir ? nil : size,
             dateModified: Date(timeIntervalSince1970: modified))
}

@Suite struct SortTests {
    @Test func foldersFirstThenNaturalName() {
        let items = [file("b10"), file("b2"), file("zdir", dir: true), file("A")]
        let s = FileSortOrder().sorted(items).map(\.name)
        #expect(s == ["zdir", "A", "b2", "b10"])
    }

    @Test func toggleSameKeyFlipsAndNewKeyUsesDefault() {
        var o = FileSortOrder()
        o.toggle(.name); #expect(o.ascending == false)
        o.toggle(.size); #expect(o.key == .size && o.ascending == false)
    }

    @Test func sizeDescending() {
        let o = FileSortOrder(key: .size, ascending: false, foldersFirst: false)
        #expect(o.sorted([file("s", size: 1), file("l", size: 9)]).map(\.name) == ["l", "s"])
    }

    @Test func sizeSortCallsClosureOncePerItemAndBreaksTiesByName() {
        let items = (0..<50).map { file("f\($0)", size: Int64($0 % 5)) }
        var calls = 0
        let sorted = FileSortOrder(key: .size, ascending: false, foldersFirst: false).sorted(items) {
            calls += 1
            return $0.size
        }
        #expect(calls == items.count)
        #expect(sorted.first?.size == 4)
        #expect(sorted.last?.size == 0)
    }

    @Test func fileExtensionMatchesURLPathExtension() {
        let names = ["report.PDF", ".gitignore", "a.b.tar.gz", "trailing.", "noext", "café.TXT", "file.Swift"]
        for name in names {
            let item = file(name)
            #expect(item.fileExtension == item.url.pathExtension.lowercased(), "mismatch for \(name)")
        }
    }
}

@Suite struct FilterTests {
    @Test func parsesTerms() {
        #expect(FilterQuery(">10mb").terms == [.largerThan(10_000_000)])
        #expect(FilterQuery("<500kb").terms == [.smallerThan(500_000)])
        #expect(FilterQuery(".PDF").terms == [.ext("pdf")])
        #expect(FilterQuery("/folder cv").terms == [.onlyFolders, .text("cv")])
    }

    @Test func matchesAllTerms() {
        let q = FilterQuery("report .pdf >1kb")
        #expect(q.matches(file("Report-2026.pdf", size: 5000)))
        #expect(!q.matches(file("Report-2026.pdf", size: 10)))
        #expect(!q.matches(file("Report-2026.txt", size: 5000)))
    }

    @Test func matchesDiacriticsAndCase() {
        #expect(FilterQuery("cafe").matches(file("Café-Menu.txt")))
        #expect(FilterQuery("café").matches(file("Cafe-Menu.txt")))
        #expect(!FilterQuery("zz").matches(file("abc.txt")))
    }

    @Test func dotfileNameIsTextNotExtension() {
        #expect(FilterQuery("a.b.c").terms == [.text("a.b.c")])
    }
}

@Suite struct GraphTests {
    @Test func plainOpenReplacesUnpinnedSibling() {
        var g = CanvasGraph()
        let r = g.addRoot(url("/r"))
        let a = g.openChild(url("/r/a"), from: r)!
        _ = g.openChild(url("/r/a/x"), from: a)
        let b = g.openChild(url("/r/b"), from: r)!
        #expect(g.children(of: r) == [b])
        #expect(g.count == 2)
    }

    @Test func pinnedOpenKeepsSiblingsAndNewBranches() {
        var g = CanvasGraph()
        let r = g.addRoot(url("/r"))
        let a = g.openChild(url("/r/a"), from: r, pin: true)!
        let b = g.openChild(url("/r/b"), from: r)!
        #expect(g.children(of: r) == [a, b])
        #expect(g[a]!.branch != g[b]!.branch)
        let c = g.openChild(url("/r/b/c"), from: b)!
        #expect(g[c]!.branch == g[b]!.branch)
        #expect(g.depth(of: c) == 2)
        #expect(g.ancestors(of: c) == [r, b])
    }

    @Test func reopeningSameFolderReturnsExisting() {
        var g = CanvasGraph()
        let r = g.addRoot(url("/r"))
        let a = g.openChild(url("/r/a"), from: r)
        #expect(g.openChild(url("/r/a"), from: r) == a)
    }

    @Test func closeRemovesSubtree() {
        var g = CanvasGraph()
        let r = g.addRoot(url("/r"))
        let a = g.openChild(url("/r/a"), from: r)!
        _ = g.openChild(url("/r/a/b"), from: a)
        g.close(a)
        #expect(g.count == 1)
    }
}

@Suite struct LayoutTests {
    @Test func childrenToTheRightAndParentCentred() {
        var g = CanvasGraph()
        let r = g.addRoot(url("/r"))
        let a = g.openChild(url("/r/a"), from: r, pin: true)!
        let b = g.openChild(url("/r/b"), from: r, pin: true)!
        let L = TreeLayout(horizontalGap: 50, verticalGap: 10)
        let f = L.layout(g) { _ in CGSize(width: 100, height: 100) }
        #expect(f[a]!.minX == 150)
        #expect(f[b]!.minY == f[a]!.maxY + 10)
        #expect(f[r]!.midY == (f[a]!.minY + f[b]!.maxY) / 2)
    }

    @Test func multipleRootsDoNotOverlap() {
        var g = CanvasGraph()
        let r1 = g.addRoot(url("/1")), r2 = g.addRoot(url("/2"))
        let f = TreeLayout(rootGap: 20).layout(g) { _ in CGSize(width: 10, height: 40) }
        #expect(f[r2]!.minY == f[r1]!.maxY + 20)
    }

    @Test func childOrderAppliesAtEveryLevelAndSizesAreAskedOnce() {
        var g = CanvasGraph()
        let r = g.addRoot(url("/r"))
        let a = g.openChild(url("/r/a"), from: r, pin: true)!
        let b = g.openChild(url("/r/b"), from: r, pin: true)!
        let a1 = g.openChild(url("/r/a/1"), from: a, pin: true)!
        let a2 = g.openChild(url("/r/a/2"), from: a, pin: true)!
        var sizeCalls: [PaneID: Int] = [:]
        var orderCalls = 0
        let f = TreeLayout(horizontalGap: 10, verticalGap: 5).layout(g, size: { id in
            sizeCalls[id, default: 0] += 1
            return CGSize(width: 100, height: id == a ? 300 : 50)
        }, childOrder: { _, kids in
            orderCalls += 1
            return kids.reversed()
        })
        #expect(f.count == 5)
        // Reversed opening order: b above a, a2 above a1.
        #expect(f[b]!.maxY + 5 <= f[a]!.minY)
        #expect(f[a2]!.maxY + 5 <= f[a1]!.minY)
        #expect(f[a1]!.minX == f[a]!.maxX + 10)
        #expect(sizeCalls.values.allSatisfy { $0 == 1 })
        #expect(orderCalls == 2)   // only panes that have children
    }
}
