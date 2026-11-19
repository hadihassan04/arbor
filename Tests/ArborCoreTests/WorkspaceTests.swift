import Foundation
import Testing
@testable import ArborCore

@Suite struct WorkspaceTests {
    private func sample() -> WorkspaceSnapshot {
        var g = CanvasGraph()
        let root = g.addRoot(URL(fileURLWithPath: "/Users/x"))
        let a = g.openChild(URL(fileURLWithPath: "/Users/x/a"), from: root, pin: true)!
        let b = g.openChild(URL(fileURLWithPath: "/Users/x/b"), from: root, pin: true)!
        _ = g.openChild(URL(fileURLWithPath: "/Users/x/a/deep"), from: a)
        let sort = FileSortOrder(key: .size, ascending: false, foldersFirst: false)
        return WorkspaceSnapshot(
            name: "Test", date: Date(timeIntervalSince1970: 1_700_000_000), graph: g,
            panes: [.init(id: root, state: PaneViewState()),
                    .init(id: b, state: PaneViewState(sort: sort, filterText: ".pdf", isFilterVisible: true))],
            zoom: 0.75, offsetX: 12, offsetY: -30, showHidden: true, activePane: b)
    }

    @Test func roundTrip() throws {
        let snap = sample()
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(WorkspaceSnapshot.self, from: enc.encode(snap))
        #expect(back == snap)
        #expect(back.graph.count == 4)
        #expect(back.graph.roots.count == 1)
        #expect(back.state(for: snap.activePane!).filterText == ".pdf")
    }

    @Test func storeAtomicSaveLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("arbor-ws-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(url: dir.appendingPathComponent("w.json"))
        #expect(store.load().isEmpty)
        let snap = sample()
        try store.save([snap])
        #expect(store.load() == [snap])
    }
}

@Suite struct ManualOffsetTests {
    @Test func offsetsRoundTripAndOldJSONDecodes() throws {
        var g = CanvasGraph()
        let r = g.addRoot(URL(fileURLWithPath: "/r"))
        let snap = WorkspaceSnapshot(name: "x", graph: g, manualOffsets: [PaneOffset(id: r, dx: 12, dy: -4)])
        let data = try JSONEncoder().encode(snap)
        let back = try JSONDecoder().decode(WorkspaceSnapshot.self, from: data)
        #expect(back.manualOffsets == [PaneOffset(id: r, dx: 12, dy: -4)])

        // Older files have no manualOffsets key.
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj["manualOffsets"] = nil
        let old = try JSONSerialization.data(withJSONObject: obj)
        #expect(try JSONDecoder().decode(WorkspaceSnapshot.self, from: old).manualOffsets == nil)
    }
}

@Suite struct CustomSizeTests {
    @Test func sizesRoundTripAndOldJSONDecodes() throws {
        var g = CanvasGraph()
        let r = g.addRoot(URL(fileURLWithPath: "/r"))
        let snap = WorkspaceSnapshot(name: "x", graph: g, customSizes: [PaneSize(id: r, width: 640, height: 480)])
        let data = try JSONEncoder().encode(snap)
        let back = try JSONDecoder().decode(WorkspaceSnapshot.self, from: data)
        #expect(back.customSizes == [PaneSize(id: r, width: 640, height: 480)])

        // Workspaces saved before resizing existed have no customSizes key.
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj["customSizes"] = nil
        let old = try JSONSerialization.data(withJSONObject: obj)
        #expect(try JSONDecoder().decode(WorkspaceSnapshot.self, from: old).customSizes == nil)
    }
}

@Suite struct PaneViewModeTests {
    @Test func viewModeAndThumbnailSizeRoundTrip() throws {
        var g = CanvasGraph()
        let r = g.addRoot(URL(fileURLWithPath: "/r"))
        let state = PaneViewState(viewMode: .icons, thumbnailSize: 144, largeListIcons: true)
        let snap = WorkspaceSnapshot(name: "x", graph: g, panes: [.init(id: r, state: state)])
        let back = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(snap))
        #expect(back == snap)
        #expect(back.state(for: r).viewMode == .icons)
        #expect(back.state(for: r).thumbnailSize == 144)
        #expect(back.state(for: r).largeListIcons)
    }

    @Test func oldPaneStateJSONDecodesAsList() throws {
        // A pane entry saved before view modes existed.
        let json = """
        {"sort":{"key":"name","ascending":true,"foldersFirst":true},
         "filterText":".pdf","isFilterVisible":true,"autoPreview":true}
        """
        let st = try JSONDecoder().decode(PaneViewState.self, from: Data(json.utf8))
        #expect(st.viewMode == .list)
        #expect(st.thumbnailSize == IconGrid.defaultThumbnail)
        #expect(!st.largeListIcons)
        #expect(st.autoPreview && st.isFilterVisible && st.filterText == ".pdf")
    }

    @Test func oldWorkspaceJSONDecodes() throws {
        var g = CanvasGraph()
        let r = g.addRoot(URL(fileURLWithPath: "/r"))
        let snap = WorkspaceSnapshot(name: "x", graph: g,
                                     panes: [.init(id: r, state: PaneViewState(viewMode: .icons, thumbnailSize: 64))])
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snap)) as! [String: Any]
        var panes = obj["panes"] as! [[String: Any]]
        var state = panes[0]["state"] as! [String: Any]
        state["viewMode"] = nil
        state["thumbnailSize"] = nil
        state["largeListIcons"] = nil
        panes[0]["state"] = state
        obj["panes"] = panes
        let old = try JSONSerialization.data(withJSONObject: obj)
        let back = try JSONDecoder().decode(WorkspaceSnapshot.self, from: old)
        #expect(back.state(for: r) == PaneViewState())
    }

    @Test func unknownModeAndOutOfRangeSizeAreSanitised() throws {
        let json = """
        {"sort":{"key":"name","ascending":true,"foldersFirst":true},
         "filterText":"","isFilterVisible":false,"viewMode":"gallery","thumbnailSize":9000}
        """
        let st = try JSONDecoder().decode(PaneViewState.self, from: Data(json.utf8))
        #expect(st.viewMode == .list)
        #expect(st.thumbnailSize == IconGrid.thumbnailRange.upperBound)
    }
}
