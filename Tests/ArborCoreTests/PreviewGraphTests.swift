import Foundation
import Testing
@testable import ArborCore

@Suite struct PreviewGraphTests {
    private let home = URL(fileURLWithPath: "/Users/x")
    private func file(_ name: String) -> URL { URL(fileURLWithPath: "/Users/x/\(name)") }

    @Test func openPreviewCreatesPreviewChild() throws {
        var g = CanvasGraph()
        let root = g.addRoot(home)
        let pOpt = g.openPreview(file("a.pdf"), from: root)
        let p = try #require(pOpt)
        #expect(g[p]?.kind == .preview)
        #expect(g[p]?.parent == root)
        #expect(g[p]?.isPinned == false)
        #expect(g[root]?.kind == .folder)
        #expect(g.previewChild(of: root) == p)
        #expect(g.child(of: root, showing: file("a.pdf")) == p)
    }

    @Test func plainOpenRetargetsTheUnpinnedPreview() throws {
        var g = CanvasGraph()
        let root = g.addRoot(home)
        let p1Opt = g.openPreview(file("a.pdf"), from: root)
        let p1 = try #require(p1Opt)
        let p2Opt = g.openPreview(file("b.png"), from: root)
        let p2 = try #require(p2Opt)
        #expect(p1 == p2)
        #expect(g[p1]?.url == file("b.png"))
        #expect(g.previews(of: root).count == 1)
        #expect(g.count == 2)
    }

    @Test func reopeningSameFileReturnsExistingAndPinPins() throws {
        var g = CanvasGraph()
        let root = g.addRoot(home)
        let pOpt = g.openPreview(file("a.pdf"), from: root)
        let p = try #require(pOpt)
        let again = g.openPreview(file("a.pdf"), from: root)
        #expect(again == p)
        let pinnedAgain = g.openPreview(file("a.pdf"), from: root, pin: true)
        #expect(pinnedAgain == p)
        #expect(g[p]?.isPinned == true)
        #expect(g.previewChild(of: root) == nil)
    }

    @Test func pinnedPreviewsStay() throws {
        var g = CanvasGraph()
        let root = g.addRoot(home)
        let pinnedOpt = g.openPreview(file("a.pdf"), from: root)
        let pinned = try #require(pinnedOpt)
        g.setPinned(pinned, true)
        let followerOpt = g.openPreview(file("b.png"), from: root)
        let follower = try #require(followerOpt)
        #expect(follower != pinned)
        #expect(g[pinned]?.url == file("a.pdf"))
        // Moving on re-targets only the unpinned one.
        let moved = g.openPreview(file("c.txt"), from: root)
        #expect(moved == follower)
        #expect(g[follower]?.url == file("c.txt"))
        #expect(g[pinned]?.url == file("a.pdf"))
        // A pinned open adds another preview.
        let secondOpt = g.openPreview(file("d.mov"), from: root, pin: true)
        let second = try #require(secondOpt)
        #expect(Set(g.previews(of: root)) == [pinned, follower, second])
    }

    @Test func previewsCannotHaveChildren() throws {
        var g = CanvasGraph()
        let root = g.addRoot(home)
        let pOpt = g.openPreview(file("a.pdf"), from: root)
        let p = try #require(pOpt)
        let nested = g.openPreview(file("b.pdf"), from: p)
        let folder = g.openChild(URL(fileURLWithPath: "/Users/x/dir"), from: p)
        #expect(nested == nil)
        #expect(folder == nil)
        #expect(g.children(of: p).isEmpty)
    }

    @Test func previewBranchesLikeFolders() throws {
        var g = CanvasGraph()
        let root = g.addRoot(home)
        let aOpt = g.openChild(URL(fileURLWithPath: "/Users/x/a"), from: root, pin: true)
        let a = try #require(aOpt)
        let rootPreviewOpt = g.openPreview(file("r.txt"), from: root)
        let rootPreview = try #require(rootPreviewOpt)
        let deepPreviewOpt = g.openPreview(URL(fileURLWithPath: "/Users/x/a/f.txt"), from: a)
        let deepPreview = try #require(deepPreviewOpt)
        #expect(g[rootPreview]?.branch != g[a]?.branch)
        #expect(g[deepPreview]?.branch == g[a]?.branch)
    }

    @Test func closingParentClosesPreviewAndRetargetClosesIt() throws {
        var g = CanvasGraph()
        let root = g.addRoot(home)
        let aOpt = g.openChild(URL(fileURLWithPath: "/Users/x/a"), from: root, pin: true)
        let a = try #require(aOpt)
        let pOpt = g.openPreview(URL(fileURLWithPath: "/Users/x/a/f.txt"), from: a)
        let p = try #require(pOpt)
        g.retarget(a, to: URL(fileURLWithPath: "/Users/x/b"))
        #expect(g[p] == nil)
        let qOpt = g.openPreview(URL(fileURLWithPath: "/Users/x/b/g.txt"), from: a)
        let q = try #require(qOpt)
        g.close(a)
        #expect(g[q] == nil)
        #expect(g.count == 1)
    }

    @Test func plainFolderOpenReplacesUnpinnedPreviewSibling() throws {
        var g = CanvasGraph()
        let root = g.addRoot(home)
        let pOpt = g.openPreview(file("a.pdf"), from: root)
        let p = try #require(pOpt)
        _ = g.openChild(URL(fileURLWithPath: "/Users/x/dir"), from: root, pin: false)
        #expect(g[p] == nil)
    }

    @Test func roundTripKeepsKind() throws {
        var g = CanvasGraph()
        let root = g.addRoot(home)
        let pOpt = g.openPreview(file("a.pdf"), from: root)
        let p = try #require(pOpt)
        let back = try JSONDecoder().decode(CanvasGraph.self, from: JSONEncoder().encode(g))
        #expect(back == g)
        #expect(back[p]?.kind == .preview)
    }

    /// Workspaces saved before previews existed have no `kind` (or `autoPreview`) keys.
    @Test func decodesOldJSONWithoutKind() throws {
        let json = """
        [{
          "id": "6E1C1D2B-0000-4000-8000-000000000001",
          "name": "Old",
          "date": "2026-11-01T10:00:00Z",
          "zoom": 1, "offsetX": 40, "offsetY": 40, "showHidden": false,
          "activePane": {"raw": "6E1C1D2B-0000-4000-8000-0000000000A2"},
          "panes": [{"id": {"raw": "6E1C1D2B-0000-4000-8000-0000000000A1"},
                     "state": {"sort": {"key": "name", "ascending": true, "foldersFirst": true},
                               "filterText": "", "isFilterVisible": false}}],
          "graph": {
            "nextBranch": 1,
            "order": [{"raw": "6E1C1D2B-0000-4000-8000-0000000000A1"},
                      {"raw": "6E1C1D2B-0000-4000-8000-0000000000A2"}],
            "nodes": [
              {"raw": "6E1C1D2B-0000-4000-8000-0000000000A1"},
              {"id": {"raw": "6E1C1D2B-0000-4000-8000-0000000000A1"}, "url": "file:///Users/x/",
               "branch": 0, "isPinned": true},
              {"raw": "6E1C1D2B-0000-4000-8000-0000000000A2"},
              {"id": {"raw": "6E1C1D2B-0000-4000-8000-0000000000A2"}, "url": "file:///Users/x/a/",
               "parent": {"raw": "6E1C1D2B-0000-4000-8000-0000000000A1"}, "branch": 1, "isPinned": false}
            ]
          }
        }]
        """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let snaps = try dec.decode([WorkspaceSnapshot].self, from: Data(json.utf8))
        let snap = try #require(snaps.first)
        #expect(snap.graph.count == 2)
        #expect(snap.graph.order.allSatisfy { snap.graph[$0]?.kind == .folder })
        #expect(snap.graph.roots.count == 1)
        #expect(snap.panes.first?.state.autoPreview == false)
        // The old graph keeps working: previews can be added to it.
        var g = snap.graph
        let a = try #require(snap.activePane)
        let added = g.openPreview(URL(fileURLWithPath: "/Users/x/a/f.txt"), from: a)
        #expect(added != nil)
    }

    @Test func paneViewStateRoundTripsAutoPreview() throws {
        let s = PaneViewState(autoPreview: true)
        let back = try JSONDecoder().decode(PaneViewState.self, from: JSONEncoder().encode(s))
        #expect(back.autoPreview)
    }
}
