import Foundation
import Testing
@testable import ArborCore

/// Temp directory that removes itself.
private final class Sandbox {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("arbor-tests-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func write(_ path: String, _ text: String = "x") throws -> URL {
        let u = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
        return u
    }
    @discardableResult
    func writeData(_ path: String, _ d: Data) throws -> URL {
        let u = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try d.write(to: u)
        return u
    }
    @discardableResult func dir(_ path: String) throws -> URL {
        let u = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }
    func read(_ path: String) -> String? { try? String(contentsOf: url(path), encoding: .utf8) }
}

// MARK: - FileItem symlinks

@Suite struct SymlinkTests {
    @Test func symlinkToFolderIsFolder() throws {
        let sb = try Sandbox()
        let target = try sb.dir("realdir")
        let link = sb.url("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let item = try FileItem(url: link)
        #expect(item.isSymlink)
        #expect(item.isDirectory)
        #expect(item.isFolder)
        #expect(item.size == nil)
        #expect(item.name == "link")
        #expect(item.url == link)
    }

    @Test func symlinkToFileUsesTargetSize() throws {
        let sb = try Sandbox()
        let target = try sb.write("data.bin", "hello world")
        let link = sb.url("alias.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let item = try FileItem(url: link)
        #expect(item.isSymlink && !item.isDirectory)
        #expect(item.size == 11)
        #expect(item.name == "alias.bin")
    }

    @Test func brokenSymlinkDoesNotThrow() throws {
        let sb = try Sandbox()
        let link = sb.url("dangling")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sb.url("nowhere"))
        let item = try FileItem(url: link)
        #expect(item.isSymlink)
        #expect(!item.isDirectory)
    }
}

// MARK: - FolderComparer

@Suite struct FolderComparerTests {
    private func statuses(_ e: [ComparisonEntry]) -> [String: ComparisonStatus] {
        Dictionary(uniqueKeysWithValues: e.map { ($0.relativePath, $0.status) })
    }

    @Test func detectsAllStatuses() throws {
        let sb = try Sandbox()
        let l = try sb.dir("l"), r = try sb.dir("r")
        try sb.write("l/same.txt", "abc"); try sb.write("r/same.txt", "abc")
        try sb.write("l/left.txt", "1")
        try sb.write("r/right.txt", "2")
        try sb.write("l/diff.txt", "short"); try sb.write("r/diff.txt", "longer text")
        let s = statuses(FolderComparer.compareSync(left: l, right: r))
        #expect(s["same.txt"] == .same)
        #expect(s["left.txt"] == .onlyLeft)
        #expect(s["right.txt"] == .onlyRight)
        #expect(s["diff.txt"] == .different)
    }

    @Test func differentByModificationDate() throws {
        let sb = try Sandbox()
        let l = try sb.dir("l"), r = try sb.dir("r")
        let a = try sb.write("l/f.txt", "same"), b = try sb.write("r/f.txt", "same")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: a.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000)], ofItemAtPath: b.path)
        #expect(statuses(FolderComparer.compareSync(left: l, right: r))["f.txt"] == .different)
        // Date within tolerance counts as the same.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_001)], ofItemAtPath: b.path)
        #expect(statuses(FolderComparer.compareSync(left: l, right: r))["f.txt"] == .same)
    }

    @Test func contentModeCatchesSameSizeDifferentBytes() throws {
        let sb = try Sandbox()
        let l = try sb.dir("l"), r = try sb.dir("r")
        let a = try sb.write("l/f.txt", "aaaa"), b = try sb.write("r/f.txt", "bbbb")
        let d = Date(timeIntervalSince1970: 1_500_000)
        for u in [a, b] { try FileManager.default.setAttributes([.modificationDate: d], ofItemAtPath: u.path) }
        #expect(statuses(FolderComparer.compareSync(left: l, right: r))["f.txt"] == .same)
        let deep = FolderComparisonOptions(compareContents: true)
        #expect(statuses(FolderComparer.compareSync(left: l, right: r, options: deep))["f.txt"] == .different)
    }

    @Test func recursiveAndNonRecursive() throws {
        let sb = try Sandbox()
        let l = try sb.dir("l"), r = try sb.dir("r")
        try sb.write("l/sub/deep.txt", "1")
        try sb.dir("r/sub")
        let rec = statuses(FolderComparer.compareSync(left: l, right: r))
        #expect(rec["sub"] == .same)
        #expect(rec["sub/deep.txt"] == .onlyLeft)
        let flat = statuses(FolderComparer.compareSync(left: l, right: r, options: .init(recursive: false)))
        #expect(flat["sub"] == .same)
        #expect(flat["sub/deep.txt"] == nil)
    }

    @Test func ignoresDSStoreAndFlagsTypeMismatch() throws {
        let sb = try Sandbox()
        let l = try sb.dir("l"), r = try sb.dir("r")
        try sb.write("l/.DS_Store"); try sb.write("r/sub/.DS_Store")
        try sb.write("l/thing", "file"); try sb.dir("r/thing")
        let s = statuses(FolderComparer.compareSync(left: l, right: r))
        #expect(s[".DS_Store"] == nil && s["sub/.DS_Store"] == nil)
        #expect(s["thing"] == .different)
    }

    @Test func asyncAPIMatchesSync() async throws {
        let sb = try Sandbox()
        let l = try sb.dir("l"), r = try sb.dir("r")
        try sb.write("l/a.txt"); try sb.write("r/b.txt")
        let e = await FolderComparer.compare(left: l, right: r)
        #expect(e == FolderComparer.compareSync(left: l, right: r))
        #expect(e.map(\.relativePath) == ["a.txt", "b.txt"])
    }
}

// MARK: - DuplicateFinder

@Suite struct DuplicateFinderTests {
    @Test func groupsAndSortsByWastedBytes() throws {
        let sb = try Sandbox()
        try sb.write("a/small1.txt", "dup"); try sb.write("b/small2.txt", "dup")
        let big = String(repeating: "B", count: 1000)
        try sb.write("a/big1.txt", big); try sb.write("b/big2.txt", big); try sb.write("c/big3.txt", big)
        try sb.write("a/unique.txt", "unique!")
        let groups = DuplicateFinder.findSync(in: [sb.root])
        #expect(groups.count == 2)
        #expect(groups[0].size == 1000 && groups[0].urls.count == 3)
        #expect(groups[0].wastedBytes == 2000)
        #expect(groups[1].wastedBytes == 3)
    }

    @Test func sameSizeDifferentContentIsNotDuplicate() throws {
        let sb = try Sandbox()
        try sb.write("x.txt", "aaaa"); try sb.write("y.txt", "bbbb")
        #expect(DuplicateFinder.findSync(in: [sb.root]).isEmpty)
    }

    @Test func differsOnlyAfterPartialWindow() throws {
        let sb = try Sandbox()
        var a = Data(repeating: 7, count: 100_000), b = a
        a[99_999] = 1; b[99_999] = 2
        try sb.writeData("a.bin", a); try sb.writeData("b.bin", b)
        try sb.writeData("c.bin", a)
        let groups = DuplicateFinder.findSync(in: [sb.root])
        #expect(groups.count == 1)
        #expect(groups[0].urls.map(\.lastPathComponent) == ["a.bin", "c.bin"])
    }

    @Test func minimumSizeSkipsSmallAndEmptyFiles() throws {
        let sb = try Sandbox()
        try sb.write("e1", ""); try sb.write("e2", "")
        try sb.write("s1", "12"); try sb.write("s2", "12")
        #expect(DuplicateFinder.findSync(in: [sb.root]).count == 1) // empties skipped by default
        #expect(DuplicateFinder.findSync(in: [sb.root], options: .init(minimumSize: 3)).isEmpty)
        #expect(DuplicateFinder.findSync(in: [sb.root], options: .init(minimumSize: 0)).count == 2)
    }

    @Test func packagesAreOpaque() throws {
        let sb = try Sandbox()
        try sb.write("Thing.app/Contents/Info.plist", "same content")
        try sb.write("Other.app/Contents/Info.plist", "same content")
        // .app directories are only packages if the system knows the type; check first.
        let isPkg = (try? sb.url("Thing.app").resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        let groups = DuplicateFinder.findSync(in: [sb.root])
        if isPkg { #expect(groups.isEmpty) } else { #expect(groups.count == 1) }
    }

    @Test func multipleRootsAndOverlapCountedOnce() throws {
        let sb = try Sandbox()
        let a = try sb.dir("a"), b = try sb.dir("b")
        try sb.write("a/one.txt", "hello"); try sb.write("b/two.txt", "hello")
        let groups = DuplicateFinder.findSync(in: [a, b, a])
        #expect(groups.count == 1 && groups[0].urls.count == 2)
    }

    @Test func symlinksAreNotDuplicates() throws {
        let sb = try Sandbox()
        let t = try sb.write("real.txt", "content")
        try FileManager.default.createSymbolicLink(at: sb.url("link.txt"), withDestinationURL: t)
        #expect(DuplicateFinder.findSync(in: [sb.root]).isEmpty)
    }

    @Test func reportsProgress() throws {
        let sb = try Sandbox()
        for i in 0..<5 { try sb.write("f\(i).txt", "n\(i)") }
        final class Box: @unchecked Sendable { var last = 0 }
        let box = Box()
        _ = DuplicateFinder.findSync(in: [sb.root]) { box.last = $0 }
        #expect(box.last == 5)
    }

    @Test func cancellationReturnsEmpty() async throws {
        let sb = try Sandbox()
        try sb.write("a", "dup"); try sb.write("b", "dup")
        let task = Task.detached { () -> [DuplicateGroup] in
            // Spin until cancelled so cancellation is certain before the scan starts.
            while !Task.isCancelled { await Task.yield() }
            return DuplicateFinder.findSync(in: [sb.root])
        }
        task.cancel()
        #expect(await task.value.isEmpty)
    }

    @Test func asyncAndStreamAPIs() async throws {
        let sb = try Sandbox()
        try sb.write("a", "dup"); try sb.write("b", "dup")
        #expect(await DuplicateFinder.find(in: [sb.root]).count == 1)
        var counts: [Int] = []
        for await c in DuplicateFinder.scanProgress(in: [sb.root]) { counts.append(c) }
        #expect(counts == [1, 2])
    }
}

// MARK: - BatchRenamer

@Suite struct BatchRenamerTests {
    private func names(_ r: BatchRenamer, _ urls: [URL]) -> [String] { r.preview(urls).map(\.newName) }
    private func u(_ n: String) -> URL { URL(fileURLWithPath: "/tmp/arbor-nonexistent-\(UUID().uuidString.prefix(4))/\(n)") }

    @Test func replacePlainAndCaseInsensitive() {
        let f = [u("Holiday photo.jpg")]
        #expect(names(.init(rules: [.replace(find: "photo", with: "pic")]), f) == ["Holiday pic.jpg"])
        #expect(names(.init(rules: [.replace(find: "PHOTO", with: "pic")]), f) == ["Holiday photo.jpg"])
        #expect(names(.init(rules: [.replace(find: "PHOTO", with: "pic", caseSensitive: false)]), f) == ["Holiday pic.jpg"])
    }

    @Test func replaceRegexWithGroups() {
        let f = [u("IMG_1234.jpg")]
        let r = BatchRenamer(rules: [.replace(find: #"IMG_(\d+)"#, with: "Photo-$1", regex: true)])
        #expect(names(r, f) == ["Photo-1234.jpg"])
    }

    @Test func invalidRegexIsFlagged() {
        let r = BatchRenamer(rules: [.replace(find: "(", with: "x", regex: true)])
        #expect(r.preview([u("a.txt")])[0].conflict == .invalidPattern)
    }

    @Test func prefixSuffixKeepExtension() {
        let r = BatchRenamer(rules: [.prefix("A_"), .suffix("_z")])
        #expect(names(r, [u("name.txt"), u("noext"), u(".hidden")]) == ["A_name_z.txt", "A_noext_z", "A_.hidden_z"])
    }

    @Test func includeExtensionAppliesToWholeName() {
        let r = BatchRenamer(rules: [.suffix("_z"), .changeCase(.upper)], includeExtension: true)
        #expect(names(r, [u("name.txt")]) == ["NAME.TXT_Z"])
    }

    @Test func caseChanges() {
        let f = [u("hello big_WORLD-file.TXT")]
        #expect(names(.init(rules: [.changeCase(.lower)]), f) == ["hello big_world-file.TXT"])
        #expect(names(.init(rules: [.changeCase(.upper)]), f) == ["HELLO BIG_WORLD-FILE.TXT"])
        #expect(names(.init(rules: [.changeCase(.title)]), f) == ["Hello Big_World-File.TXT"])
    }

    @Test func sequenceNumbering() {
        let f = [u("a.jpg"), u("b.jpg"), u("c.jpg")]
        let r = BatchRenamer(rules: [.sequence(template: "Photo {n}", start: 8, step: 2, padding: 3)])
        #expect(names(r, f) == ["Photo 008.jpg", "Photo 010.jpg", "Photo 012.jpg"])
        let keep = BatchRenamer(rules: [.sequence(template: "{n}-{name}")])
        #expect(names(keep, f) == ["1-a.jpg", "2-b.jpg", "3-c.jpg"])
    }

    @Test func changeExtension() {
        #expect(names(.init(newExtension: "png"), [u("a.jpg"), u("b")]) == ["a.png", "b.png"])
        #expect(names(.init(newExtension: ".png"), [u("a.jpg")]) == ["a.png"])
        #expect(names(.init(newExtension: ""), [u("a.jpg")]) == ["a"])
    }

    @Test func rulesApplyInOrder() {
        let r = BatchRenamer(rules: [.prefix("x"), .replace(find: "x", with: "y")])
        #expect(names(r, [u("a.txt")]) == ["ya.txt"])
    }

    @Test func detectsDuplicatesInBatch() {
        let r = BatchRenamer(rules: [.replace(find: "[0-9]", with: "", regex: true)])
        let p = r.preview([u("a1.txt"), u("a2.txt")].enumerated().map { _, x in x })
        // Different temp parents are different folders, so use one folder:
        let dir = URL(fileURLWithPath: "/tmp/arbor-nonexistent-dup")
        let q = r.preview([dir.appendingPathComponent("a1.txt"), dir.appendingPathComponent("a2.txt"),
                           dir.appendingPathComponent("b.txt")])
        #expect(q.map(\.conflict) == [.duplicateInBatch, .duplicateInBatch, nil])
        #expect(p.allSatisfy { $0.conflict == nil })
    }

    @Test func detectsCollisionWithExistingFileOutsideBatch() throws {
        let sb = try Sandbox()
        let a = try sb.write("a.txt"); try sb.write("b.txt")
        let r = BatchRenamer(rules: [.replace(find: "a", with: "b")])
        #expect(r.preview([a])[0].conflict == .existingFile)
    }

    @Test func swapWithinBatchIsNotAnExistingFileConflict() throws {
        let sb = try Sandbox()
        let a = try sb.write("a.txt"), b = try sb.write("b.txt")
        let r = BatchRenamer(rules: [.replace(find: "a", with: "TMP"), .replace(find: "b", with: "a"),
                                     .replace(find: "TMP", with: "b")])
        #expect(r.preview([a, b]).map(\.conflict) == [nil, nil])
    }

    @Test func detectsEmptyAndInvalidNames() {
        let empty = BatchRenamer(rules: [.replace(find: "abc", with: "")], includeExtension: true)
        #expect(empty.preview([u("abc")])[0].conflict == .emptyName)
        let slash = BatchRenamer(rules: [.prefix("a/")])
        #expect(slash.preview([u("x.txt")])[0].conflict == .invalidName)
        let colon = BatchRenamer(rules: [.suffix(":1")])
        #expect(colon.preview([u("x.txt")])[0].conflict == .invalidName)
    }

    @Test func unchangedNamesHaveNoConflict() throws {
        let sb = try Sandbox()
        let a = try sb.write("a.txt")
        let p = BatchRenamer().preview([a])
        #expect(p[0].conflict == nil && !p[0].isChange)
    }

    @Test func applyRenamesOnDisk() throws {
        let sb = try Sandbox()
        let a = try sb.write("a.txt", "A"), b = try sb.write("b.txt", "B")
        let r = BatchRenamer(rules: [.sequence(template: "Photo {n}", padding: 2)])
        let results = r.rename([a, b])
        #expect(results.allSatisfy { $0.succeeded })
        #expect(sb.read("Photo 01.txt") == "A" && sb.read("Photo 02.txt") == "B")
        #expect(!sb.exists("a.txt") && !sb.exists("b.txt"))
    }

    @Test func applySwapsViaTemporaryNames() throws {
        let sb = try Sandbox()
        let a = try sb.write("a.txt", "A"), b = try sb.write("b.txt", "B")
        let previews = [
            RenamePreview(url: a, newName: "b.txt", conflict: nil),
            RenamePreview(url: b, newName: "a.txt", conflict: nil),
        ]
        let results = BatchRenamer.apply(previews)
        #expect(results.allSatisfy { $0.succeeded })
        #expect(sb.read("a.txt") == "B" && sb.read("b.txt") == "A")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: sb.root.path)
        #expect(leftovers.sorted() == ["a.txt", "b.txt"])
    }

    @Test func applySkipsConflictsAndCaseOnlyRenameWorks() throws {
        let sb = try Sandbox()
        let a = try sb.write("a.txt", "A"), c = try sb.write("c.txt", "C")
        let results = BatchRenamer.apply([
            RenamePreview(url: a, newName: "x/y", conflict: .invalidName),
            RenamePreview(url: c, newName: "C.txt", conflict: nil),
        ])
        #expect(results[0].error != nil && results[0].newURL == nil)
        #expect(results[1].succeeded)
        #expect(sb.exists("a.txt"))
        let listing = try FileManager.default.contentsOfDirectory(atPath: sb.root.path)
        #expect(listing.sorted() == ["C.txt", "a.txt"])
    }

    @Test func applyRestoresOriginalWhenFinalMoveFails() throws {
        let sb = try Sandbox()
        let a = try sb.write("a.txt", "A")
        let results = BatchRenamer.apply([RenamePreview(url: a, newName: "missing-dir-name.txt", conflict: nil)])
        #expect(results[0].succeeded)
        // Force a failure: destination is an existing non-empty directory.
        let b = try sb.write("b.txt", "B")
        try sb.write("target/inner.txt")
        let res = BatchRenamer.apply([RenamePreview(url: b, newName: "target", conflict: nil)])
        #expect(res[0].error != nil)
        #expect(sb.read("b.txt") == "B")
    }
}

// MARK: - Folder sizes

@Suite struct FolderSizeTests {
    @Test func sumsNestedFilesIncludingHiddenAndPackages() throws {
        let box = try Sandbox()
        try box.write("a/one.txt", "12345")
        try box.write("a/deep/two.txt", "123")
        try box.write("a/.hidden", "12")
        try box.write("a/Thing.app/Contents/bin", "1234")
        #expect(FolderSizer.size(of: box.url("a")) == 14)
        #expect(FolderSizer.size(of: box.url("a/Thing.app")) == 4)
    }

    @Test func leavesOutSkippedFolders() throws {
        let box = try Sandbox()
        try box.write("a/one.txt", "12345")
        try box.write("a/private/secret.txt", "123")
        let skip = box.url("a/private").standardizedFileURL.path
        #expect(FolderSizer.size(of: box.url("a"), skipping: [skip]) == 5)
        #expect(FolderSizer.size(of: box.url("a")) == 8)
    }

    @Test func doesNotFollowSymlinks() throws {
        let box = try Sandbox()
        try box.write("big/file", String(repeating: "x", count: 1000))
        try box.dir("a")
        try FileManager.default.createSymbolicLink(at: box.url("a/link"), withDestinationURL: box.url("big"))
        #expect((FolderSizer.size(of: box.url("a")) ?? 0) < 1000)
    }

    @Test func relocatesEventPathsUnderThePaneURL() {
        let pane = URL(fileURLWithPath: "/var/folders/x")
        #expect(FolderSizer.relocate("/private/var/folders/x/a/b", from: "/private/var/folders/x", to: pane)?.path == "/var/folders/x/a/b")
        #expect(FolderSizer.relocate("/private/var/folders/x", from: "/private/var/folders/x", to: pane) == pane)
        #expect(FolderSizer.relocate("/private/var/folders/xy", from: "/private/var/folders/x", to: pane) == nil)
        #expect(FolderSizer.relocate("/Users/me", from: "/", to: URL(fileURLWithPath: "/"))?.path == "/Users/me")
    }

    @Test func staleSizesWaitOutACoolDownScaledToWalkTime() {
        var cache = FolderSizeCache()
        let folder = URL(fileURLWithPath: "/tmp/a")
        let t0 = Date(timeIntervalSince1970: 1000)
        #expect(cache.dueDate(for: folder) == .distantPast)
        cache.store(10, for: folder, measuredAt: t0, duration: 2)
        #expect(cache.dueDate(for: folder) == nil)

        // A change deep inside marks the folder and its ancestors stale, keeping the old size.
        cache.invalidate(URL(fileURLWithPath: "/tmp/a/b/c.txt"), at: t0.addingTimeInterval(5))
        #expect(cache.entry(for: folder)?.bytes == 10)
        #expect(cache.dueDate(for: folder) == t0.addingTimeInterval(20))
    }

    @Test func changeDuringAWalkKeepsTheFolderStale() {
        var cache = FolderSizeCache()
        let folder = URL(fileURLWithPath: "/tmp/a")
        let start = Date(timeIntervalSince1970: 1000)
        cache.store(1, for: folder, measuredAt: start.addingTimeInterval(-100), duration: 1)
        cache.invalidate(folder.appendingPathComponent("x"), at: start.addingTimeInterval(1))
        cache.store(2, for: folder, measuredAt: start, duration: 3)
        #expect(cache.entry(for: folder)?.isStale == true)
    }
}

@Suite struct FolderSizeCachePersistenceTests {
    @Test func roundTripsAndMarksLoadedSizesStale() throws {
        var cache = FolderSizeCache()
        let folder = URL(fileURLWithPath: "/tmp/a")
        let t0 = Date(timeIntervalSince1970: 1000)
        cache.store(42, for: folder, measuredAt: t0, duration: 1)
        var loaded = try JSONDecoder().decode(FolderSizeCache.self, from: JSONEncoder().encode(cache))
        #expect(loaded.entry(for: folder)?.bytes == 42)
        #expect(loaded.dueDate(for: folder) == nil)
        loaded.markAllChanged(at: t0.addingTimeInterval(60))
        #expect(loaded.entry(for: folder)?.bytes == 42)
        #expect(loaded.dueDate(for: folder) == t0.addingTimeInterval(10))
    }

    @Test func pruneKeepsTheMostRecent() {
        var cache = FolderSizeCache()
        for i in 0..<5 {
            cache.store(Int64(i), for: URL(fileURLWithPath: "/tmp/\(i)"), measuredAt: Date(timeIntervalSince1970: Double(i)), duration: 0)
        }
        cache.prune(keeping: 2)
        #expect(cache.count == 2)
        #expect(cache.entry(for: URL(fileURLWithPath: "/tmp/4")) != nil)
        #expect(cache.entry(for: URL(fileURLWithPath: "/tmp/0")) == nil)
    }
}
