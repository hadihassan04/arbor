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
    @discardableResult func dir(_ path: String) throws -> URL {
        let u = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    func url(_ path: String) -> URL { root.appendingPathComponent(path) }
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

    @Test func cancellationReturnsNil() throws {
        let box = try Sandbox()
        for i in 0..<70 { try box.write("d\(i)/f.txt", "abc") }
        #expect(FolderSizer.size(of: box.root, isCancelled: { true }) == nil)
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
