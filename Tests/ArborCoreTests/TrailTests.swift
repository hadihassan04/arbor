import Foundation
import Testing
@testable import ArborCore

private func u(_ path: String) -> URL { URL(fileURLWithPath: path) }

@Suite struct TrailTests {
    @Test func recordsMostRecentFirstAndEnforcesLimit() {
        var history = TrailHistory(limit: 3)
        let a = history.record(.newFolder(u("/tmp/A")))
        let b = history.record(.newFolder(u("/tmp/B")))
        let c = history.record(.newFolder(u("/tmp/C")))
        let d = history.record(.newFolder(u("/tmp/D")))

        #expect(history.count == 3)
        #expect(history.entries.map(\.id) == [d.id, c.id, b.id])
        #expect(!history.entries.contains(where: { $0.id == a.id }))
    }

    @Test func undoAndRedoTrackLatestEntries() {
        var history = TrailHistory()
        let move = history.record(.move([FileMove(source: u("/tmp/a.txt"), destination: u("/tmp/sub/a.txt"))]))
        let copy = history.record(.copy(sources: [u("/tmp/b.txt")], destinations: [u("/tmp/sub/b.txt")]))

        #expect(history.latestUndoable?.id == copy.id)
        #expect(history.latestRedoable == nil)

        // Undoing copy (doesn't support redo) advances latestUndoable to move.
        history.markUndone(copy.id)
        #expect(history.latestUndoable?.id == move.id)
        #expect(history.latestRedoable == nil)

        // Undoing move makes it redoable.
        history.markUndone(move.id)
        #expect(history.latestUndoable == nil)
        #expect(history.latestRedoable?.id == move.id)

        // Redoing move restores it as undoable.
        history.markRedone(move.id)
        #expect(history.latestUndoable?.id == move.id)
        #expect(history.latestRedoable == nil)
    }

    @Test func trashRedoCanUpdatePayloadWithNewTrashURL() {
        var history = TrailHistory()
        let first = history.record(.trash([FileMove(source: u("/tmp/x.pdf"), destination: u("/Users/me/.Trash/x.pdf"))]))
        history.markUndone(first.id)
        let updated = OperationPayload.trash([FileMove(source: u("/tmp/x.pdf"), destination: u("/Users/me/.Trash/x 2.pdf"))])
        history.markRedone(first.id, updatedPayload: updated)

        #expect(history.entries.first?.isUndone == false)
        #expect(history.entries.first?.payload == updated)
    }

    @Test func compactAgeFormatsShortUnits() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        let entry = TrailEntry(timestamp: base, payload: .newFolder(u("/tmp/F")))

        #expect(entry.compactAge(relativeTo: base.addingTimeInterval(2)) == "now")
        #expect(entry.compactAge(relativeTo: base.addingTimeInterval(18)) == "18s")
        #expect(entry.compactAge(relativeTo: base.addingTimeInterval(185)) == "3m")
        #expect(entry.compactAge(relativeTo: base.addingTimeInterval(7200)) == "2h")
        #expect(entry.compactAge(relativeTo: base.addingTimeInterval(172_800)) == "2d")
    }

    @Test func payloadMetadataMatchesKindAndItemCounts() {
        let move = OperationPayload.move([
            FileMove(source: u("/tmp/a"), destination: u("/tmp/dest/a")),
            FileMove(source: u("/tmp/b"), destination: u("/tmp/dest/b")),
        ])
        #expect(move.kind == .move)
        #expect(move.itemCount == 2)
        #expect(move.destinationFolderURL?.path == "/tmp/dest")
        #expect(move.supportsRedo == true)

        let rename = OperationPayload.rename(from: u("/tmp/old.md"), to: u("/tmp/new.md"))
        #expect(rename.kind == .rename)
        #expect(rename.itemCount == 1)
        #expect(rename.appliedItemURL == u("/tmp/new.md"))
        #expect(rename.originalItemURL == u("/tmp/old.md"))

        let compress = OperationPayload.compress(sources: [u("/tmp/a"), u("/tmp/b")], archive: u("/tmp/Archive.zip"))
        #expect(compress.kind == .compress)
        #expect(compress.itemCount == 2)
        #expect(compress.appliedItemURL == u("/tmp/Archive.zip"))
        #expect(compress.supportsRedo == false)
    }

    @Test func clearRemovesAllEntries() {
        var history = TrailHistory()
        history.record(.newFolder(u("/tmp/A")))
        history.record(.rename(from: u("/tmp/A"), to: u("/tmp/B")))
        history.clear()
        #expect(history.isEmpty)
        #expect(history.latestUndoable == nil)
    }
}
