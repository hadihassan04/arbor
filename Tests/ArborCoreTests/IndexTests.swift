import Foundation
import Testing
@testable import ArborCore

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var dirs = Set<URL>()
    func add(_ s: Set<URL>) { lock.lock(); dirs.formUnion(s); lock.unlock() }
    var value: Set<URL> { lock.lock(); defer { lock.unlock() }; return dirs }
}

private struct Fixture {
    let base: URL
    let root: URL
    let dbPath: String

    init() throws {
        base = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: URL(fileURLWithPath: NSTemporaryDirectory()), create: true)
            .canonicalFileURL
        root = base.appendingPathComponent("root")
        dbPath = base.appendingPathComponent("index.sqlite").path
        try write("docs/report.pdf", size: 2_000)
        try write("docs/notes.txt", size: 10)
        try write("docs/Quarterly-Report-final.docx", size: 50)
        try write("src/main.swift", size: 300)
        try write("src/big.bin", size: 2_000_000)
        try write("src/reports/summary.txt", size: 5)
        try write("node_modules/x/index.js", size: 1)
        try write(".git/config", size: 1)
        try write(".hidden", size: 1)
        let old = root.appendingPathComponent("docs/notes.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_500_000_000)], ofItemAtPath: old.path)
    }

    func write(_ rel: String, size: Int) throws {
        let url = root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: size).write(to: url)
    }

    func cleanup() { try? FileManager.default.removeItem(at: base) }

    func makeIndex() async throws -> (IndexStore, Indexer) {
        let store = try IndexStore(path: dbPath)
        let indexer = Indexer(store: store)
        for await _ in await indexer.crawl(roots: [root]) {}
        return (store, indexer)
    }
}

private func names(_ items: [FileItem]) -> [String] { items.map(\.name) }

@Suite struct IndexTests {
    @Test func queryParsing() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let q = SearchQuery("report .pdf >10mb /file in:/tmp modified:<7d", now: now)
        #expect(q.terms.count == 6)
        #expect(q.terms[0] == .text("report"))
        #expect(q.terms[1] == .ext("pdf"))
        #expect(q.terms[2] == .largerThan(10_000_000))
        #expect(q.terms[3] == .onlyFiles)
        if case .scope(let p) = q.terms[4] { #expect(p.hasSuffix("/tmp")) } else { Issue.record("no scope") }
        #expect(q.terms[5] == .modifiedAfter(now.addingTimeInterval(-7 * 86400)))
        if case .modifiedAfter = SearchQuery("modified:>2026-01-01").terms[0] {} else { Issue.record("no date") }
        #expect(SearchQuery("in:\"/a b\"").terms.count == 1)

        // Path terms vs slash keywords.
        let pq = SearchQuery("users/hadi/projects/arbor /folder /file .config/nvim \"my dir/a.txt\"")
        #expect(pq.terms == [
            .path("users/hadi/projects/arbor"),
            .onlyFolders,
            .onlyFiles,
            .path(".config/nvim"),
            .path("my dir/a.txt"),
        ])
        if case .path(let expanded) = SearchQuery("~/projects/arbor").terms.first {
            let home = FileManager.default.homeDirectoryForCurrentUser.canonicalFileURL.path
            #expect(expanded == "\(home)/projects/arbor")
        } else {
            Issue.record("tilde path not expanded")
        }
    }

    @Test func searchByPath() async throws {
        let fx = try Fixture(); defer { fx.cleanup() }
        try fx.write("Users/hadi/Documents/Projects/arbor/Package.swift", size: 100)
        try fx.write("Users/hadi/Documents/Projects/arbor/Sources/Arbor/Search.swift", size: 200)
        try fx.write("Users/hadi/Documents/Projects/arbor-site/index.html", size: 50)
        try fx.write("Users/hadi/Documents/Other/README.md", size: 30)
        try fx.write("My Folder/nested file.txt", size: 12)
        let (store, _) = try await fx.makeIndex()

        // Contiguous path without leading slash, case-insensitive.
        let exact = try await store.search("users/hadi/documents/projects/arbor")
        #expect(exact.first?.url.path.hasSuffix("/Users/hadi/Documents/Projects/arbor") == true)
        #expect(names(exact).contains("Package.swift"))
        #expect(names(exact).contains("Search.swift"))
        #expect(!names(exact).contains("README.md"))

        // Non-contiguous segments (skipping intermediate folder, e.g. Documents).
        let subseq = try await store.search("users/hadi/projects/arbor")
        #expect(subseq.first?.url.path.hasSuffix("/Users/hadi/Documents/Projects/arbor") == true)
        #expect(names(subseq).contains("Package.swift"))
        #expect(names(subseq).contains("Search.swift"))
        #expect(!names(subseq).contains("README.md"))

        // Leading slash works the same way.
        let leading = try await store.search("/users/hadi/projects/arbor")
        #expect(leading.first?.url.path.hasSuffix("/Users/hadi/Documents/Projects/arbor") == true)

        // Trailing slash limits to that folder and its descendants (excludes arbor-site).
        let trailing = try await store.search("users/hadi/projects/arbor/")
        #expect(trailing.first?.url.path.hasSuffix("/Users/hadi/Documents/Projects/arbor") == true)
        #expect(names(trailing).contains("Package.swift"))
        #expect(!names(trailing).contains("arbor-site"))
        #expect(!names(trailing).contains("index.html"))

        // Short (<3 char) trailing segment still matches via earlier trigram anchor.
        let typing = try await store.search("users/hadi/projects/ar")
        #expect(names(typing).contains("arbor"))
        #expect(names(typing).contains("arbor-site"))
        #expect(!names(typing).contains("README.md"))

        // Parent + filename fragment.
        let docsReport = try await store.search("docs/report")
        #expect(docsReport.first?.name == "report.pdf")
        #expect(names(docsReport).contains("Quarterly-Report-final.docx"))
        #expect(!names(docsReport).contains("notes.txt"))
        #expect(!names(docsReport).contains("summary.txt"))

        // Combine path terms with extension, text, and folder filters.
        let swiftInArbor = try await store.search("users/hadi/projects/arbor .swift")
        #expect(Set(names(swiftInArbor)) == ["Package.swift", "Search.swift"])

        let searchInArbor = try await store.search("users/hadi/projects/arbor search")
        #expect(names(searchInArbor) == ["Search.swift"])

        let foldersInArbor = try await store.search("users/hadi/projects/arbor/ /folder")
        #expect(Set(names(foldersInArbor)) == ["arbor", "Sources", "Arbor"])

        // Root-matching path prefix returns entries under the root.
        let rootTail = fx.root.path.split(separator: "/").suffix(2).joined(separator: "/")
        let underRoot = try await store.search(rootTail)
        #expect(!underRoot.isEmpty)

        // Bare slash returns no results instead of dumping the whole index.
        #expect(try await store.search("/").isEmpty)

        // Direct path resolution works with or without leading slash, and with unquoted spaces.
        let directAbs = SearchQuery.resolveDirectPath(fx.root.path)
        #expect(directAbs?.url.path == fx.root.path)
        #expect(directAbs?.isDirectory == true)

        let noLeadingSlash = String(fx.root.path.dropFirst()).lowercased()
        let directNoSlash = SearchQuery.resolveDirectPath(noLeadingSlash)
        #expect(directNoSlash?.url.path == fx.root.path)

        let spacedFile = fx.root.appendingPathComponent("My Folder/nested file.txt").path
        let directSpaced = SearchQuery.resolveDirectPath(spacedFile)
        #expect(directSpaced?.url.path == spacedFile)
        #expect(directSpaced?.name == "nested file.txt")

        #expect(SearchQuery.resolveDirectPath("/") == nil)
        #expect(SearchQuery.resolveDirectPath("/folder") == nil)
        #expect(SearchQuery.resolveDirectPath("/definitely/does/not/exist/arbor") == nil)
    }

    @Test func indexAndSearch() async throws {
        let fx = try Fixture(); defer { fx.cleanup() }
        let (store, _) = try await fx.makeIndex()

        // Text, ranked: exact stem, then prefix, then substring.
        let r = try await store.search("report")
        #expect(names(r).first == "report.pdf")
        #expect(names(r).contains("Quarterly-Report-final.docx"))
        #expect(names(r).contains("reports"))
        let reportsIdx = names(r).firstIndex(of: "reports")!
        let qIdx = names(r).firstIndex(of: "Quarterly-Report-final.docx")!
        #expect(reportsIdx < qIdx)  // prefix beats substring

        // Short (non-trigram) term falls back to LIKE.
        #expect(names(try await store.search("ma")).contains("main.swift"))

        // Extension, size, folder/file filters.
        #expect(names(try await store.search(".txt")).sorted() == ["notes.txt", "summary.txt"])
        #expect(names(try await store.search(">1mb")) == ["big.bin"])
        #expect(Set(names(try await store.search("<100b .txt"))) == ["notes.txt", "summary.txt"])
        #expect(Set(names(try await store.search("/folder"))) == ["docs", "src", "reports"])
        #expect(!names(try await store.search("/file report")).contains("reports"))

        // Scope.
        let scoped = try await store.search("in:\(fx.root.path)/src .txt")
        #expect(names(scoped) == ["summary.txt"])

        // Modified.
        #expect(!names(try await store.search(".txt modified:<7d")).contains("notes.txt"))
        #expect(names(try await store.search(".txt modified:>7d")) == ["notes.txt"])

        // Exclusions and hidden files are skipped.
        #expect(try await store.search("index").isEmpty)
        #expect(try await store.search("config").isEmpty)
        #expect(try await store.search("hidden").isEmpty)

        // Batched existence check & removal.
        let existing = try await store.existingPaths(in: [
            fx.root.appendingPathComponent("docs/report.pdf").path,
            fx.root.appendingPathComponent("does-not-exist").path,
        ])
        #expect(existing == [fx.root.appendingPathComponent("docs/report.pdf").path])

        // Item metadata.
        let big = try await store.search("big.bin").first
        #expect(big?.size == 2_000_000)
        #expect(big?.url.path == fx.root.appendingPathComponent("src/big.bin").path)
        #expect(big?.isDirectory == false)
    }

    @Test func incrementalRecrawl() async throws {
        let fx = try Fixture(); defer { fx.cleanup() }
        let (store, indexer) = try await fx.makeIndex()
        let before = try await store.entryCount()
        #expect(before > 0)

        try FileManager.default.removeItem(at: fx.root.appendingPathComponent("docs/report.pdf"))
        try FileManager.default.removeItem(at: fx.root.appendingPathComponent("src/reports"))
        try fx.write("docs/fresh-file.md", size: 7)
        try fx.write("src/big.bin", size: 5)
        for await _ in await indexer.crawl(roots: [fx.root]) {}

        #expect(try await store.search("report.pdf").isEmpty)
        #expect(try await store.search("summary").isEmpty)
        #expect(names(try await store.search("fresh-file")) == ["fresh-file.md"])
        #expect(try await store.search(">1mb").isEmpty)
        #expect(try await store.search("big.bin").first?.size == 5)
        #expect(try await store.entryCount() == before - 3 + 1)

        let stats = try await store.stats()
        #expect(stats.roots.count == 1)
        #expect(stats.roots[0].lastFullCrawl != nil)
        #expect(stats.roots[0].entryCount == stats.entryCount)
    }

    @Test func refreshBatchUpdatesAddsNestedFoldersAndRemoves() async throws {
        let fx = try Fixture(); defer { fx.cleanup() }
        let (store, indexer) = try await fx.makeIndex()
        try fx.write("fresh/inner/deep.txt", size: 4)
        try fx.write("fresh/top.txt", size: 4)
        try fx.write("docs/notes.txt", size: 999)
        try FileManager.default.removeItem(at: fx.root.appendingPathComponent("src/main.swift"))
        let u = { fx.root.appendingPathComponent($0) }
        // One event batch, as FSEvents reports it: new folders at two levels, a changed
        // file, a deleted file and an excluded path.
        await indexer.refresh(paths: [u("fresh"), u("fresh/inner"), u("fresh/top.txt"),
                                      u("docs/notes.txt"), u("src/main.swift"), u("node_modules/x/index.js")])
        #expect(names(try await store.search("deep.txt")) == ["deep.txt"])
        #expect(names(try await store.search("top.txt")) == ["top.txt"])
        #expect(Set(names(try await store.search("/folder fresh"))) == ["fresh"])
        #expect(names(try await store.search("inner")) == ["inner"])
        #expect(try await store.search("notes.txt").first?.size == 999)
        #expect(try await store.search("main.swift").isEmpty)
        #expect(try await store.search("index.js").isEmpty)
    }

    @Test func progressAndCancellation() async throws {
        let fx = try Fixture(); defer { fx.cleanup() }
        let store = try IndexStore(path: fx.dbPath)
        let indexer = Indexer(store: store)
        var last: IndexProgress?
        for await p in await indexer.crawl(roots: [fx.root]) { last = p }
        #expect(last?.isDone == true)
        #expect(last?.wasCancelled == false)
        #expect((last?.scanned ?? 0) > 5)

        // Cancelling before work happens never records a full crawl or deletes rows.
        let before = try await store.entryCount()
        let stream = await indexer.crawl(roots: [fx.root])
        await indexer.cancel()
        for await _ in stream {}
        #expect(try await store.entryCount() == before)
    }

    @Test func fileWatcherReportsChanges() async throws {
        let fx = try Fixture(); defer { fx.cleanup() }
        let seen = Flag()
        let watcher = FileWatcher(paths: [fx.root], latency: 0.1, handler: { seen.add($0) })
        #expect(watcher.start())
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try fx.write("docs/created.txt", size: 3)
        let target = fx.root.appendingPathComponent("docs").path
        var hit = false
        for _ in 0..<100 {
            if seen.value.contains(where: { $0.path == target }) { hit = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(hit)
    }

    @Test func serviceKeepsIndexFreshViaWatcher() async throws {
        let fx = try Fixture(); defer { fx.cleanup() }
        let service = try IndexService(databaseURL: URL(fileURLWithPath: fx.dbPath))
        for await _ in await service.startIndexing(roots: [fx.root]) {}
        try await Task.sleep(for: .milliseconds(300))
        try fx.write("docs/live-added.txt", size: 3)
        try fx.write("newdir/inner/deep-file.txt", size: 3)
        var found = false
        for _ in 0..<100 {
            let a = try await service.search("live-added")
            let b = try await service.search("deep-file")
            if !a.isEmpty && !b.isEmpty { found = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(found)
        try FileManager.default.removeItem(at: fx.root.appendingPathComponent("docs/live-added.txt"))
        var gone = false
        for _ in 0..<100 {
            if try await service.search("live-added").isEmpty { gone = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(gone)
        await service.stopWatching()
    }
}
