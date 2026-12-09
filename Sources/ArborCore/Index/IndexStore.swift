import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum IndexError: Error, Sendable, CustomStringConvertible {
    case sqlite(code: Int32, message: String)
    public var description: String {
        switch self { case .sqlite(let c, let m): return "SQLite error \(c): \(m)" }
    }
}

/// One row of the index.
public struct IndexEntry: Sendable, Equatable {
    public var path: String
    public var parent: String
    public var name: String
    public var ext: String
    public var isDirectory: Bool
    public var isPackage: Bool
    public var size: Int64?
    public var modified: Double?
    public var volume: Int64

    public init(path: String, parent: String, name: String, ext: String, isDirectory: Bool,
                isPackage: Bool = false, size: Int64? = nil, modified: Double? = nil, volume: Int64 = 0) {
        self.path = path; self.parent = parent; self.name = name; self.ext = ext
        self.isDirectory = isDirectory; self.isPackage = isPackage
        self.size = size; self.modified = modified; self.volume = volume
    }

    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey,
    ]

    init(url: URL, values v: URLResourceValues, volume: Int64) {
        let isDir = v.isDirectory ?? false
        self.init(
            path: url.path,
            parent: url.deletingLastPathComponent().path,
            name: url.lastPathComponent,
            ext: url.pathExtension.lowercased(),
            isDirectory: isDir,
            isPackage: v.isPackage ?? false,
            size: isDir ? nil : Int64(v.fileSize ?? 0),
            modified: v.contentModificationDate?.timeIntervalSince1970,
            volume: volume
        )
    }
}

public struct RootStats: Sendable, Equatable {
    public let path: String
    public let lastFullCrawl: Date?
    public let entryCount: Int
}

public struct IndexStats: Sendable, Equatable {
    public let entryCount: Int
    public let roots: [RootStats]
}

enum Bind {
    case text(String)
    case int(Int64)
    case double(Double)
    case null
}

/// SQLite-backed file index with an FTS5 name index. All access is serialized by the actor.
public actor IndexStore {
    public nonisolated let path: String
    /// True when the system SQLite supports the FTS5 trigram tokenizer.
    public nonisolated let usesTrigram: Bool
    nonisolated(unsafe) private var db: OpaquePointer?

    public init(path: String) throws {
        if path != ":memory:" {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let h = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw IndexError.sqlite(code: rc, message: msg)
        }
        // Wait for another connection's write instead of failing at once with SQLITE_BUSY:
        // when indexing restarts, the old service can still be finishing a batch, and a
        // crawl whose writes fail would then prune rows it never re-stamped.
        sqlite3_busy_timeout(h, 5000)
        do {
            self.usesTrigram = try Self.setUpSchema(h)
        } catch {
            sqlite3_close(h)
            throw error
        }
        self.path = path
        self.db = h
    }

    deinit { sqlite3_close(db) }

    /// Closes the database. Further calls fail.
    public func close() {
        sqlite3_close(db)
        db = nil
    }

    // MARK: Schema

    private static func exec(_ h: OpaquePointer, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(h, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "error"
            sqlite3_free(err)
            throw IndexError.sqlite(code: rc, message: msg)
        }
    }

    private static func setUpSchema(_ h: OpaquePointer) throws -> Bool {
        try exec(h, """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        PRAGMA temp_store=MEMORY;
        PRAGMA cache_size=-16000;
        PRAGMA mmap_size=268435456;
        """)
        try exec(h, """
        CREATE TABLE IF NOT EXISTS entries(
            id INTEGER PRIMARY KEY,
            path TEXT NOT NULL UNIQUE,
            parent TEXT NOT NULL,
            name TEXT NOT NULL,
            name_lc TEXT NOT NULL,
            ext TEXT NOT NULL,
            is_dir INTEGER NOT NULL,
            is_pkg INTEGER NOT NULL DEFAULT 0,
            size INTEGER,
            modified REAL,
            volume INTEGER NOT NULL DEFAULT 0,
            gen INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS entries_parent ON entries(parent);
        CREATE INDEX IF NOT EXISTS entries_ext_order ON entries(ext, length(path), path);
        CREATE INDEX IF NOT EXISTS entries_modified ON entries(modified);
        CREATE INDEX IF NOT EXISTS entries_size ON entries(size) WHERE is_dir = 0;
        CREATE TABLE IF NOT EXISTS roots(path TEXT PRIMARY KEY, last_crawl REAL);
        """)
        var trigram = true
        do {
            try exec(h, """
            CREATE VIRTUAL TABLE IF NOT EXISTS entries_fts USING fts5(
                name_lc, content='entries', content_rowid='id', tokenize='trigram');
            """)
        } catch {
            trigram = false
            try exec(h, """
            CREATE VIRTUAL TABLE IF NOT EXISTS entries_fts USING fts5(
                name_lc, content='entries', content_rowid='id', tokenize='unicode61', prefix='2 3');
            """)
        }
        // `UPDATE OF name_lc` fires whenever the upsert sets name_lc, changed or not; the WHEN
        // clause keeps a re-crawl from rewriting the name index for every unchanged row.
        // Databases made before the WHEN clause get the trigger replaced once.
        try exec(h, """
        CREATE TRIGGER IF NOT EXISTS entries_ai AFTER INSERT ON entries BEGIN
            INSERT INTO entries_fts(rowid, name_lc) VALUES (new.id, new.name_lc);
        END;
        CREATE TRIGGER IF NOT EXISTS entries_ad AFTER DELETE ON entries BEGIN
            INSERT INTO entries_fts(entries_fts, rowid, name_lc) VALUES ('delete', old.id, old.name_lc);
        END;
        """)
        if try !Self.sql(of: "entries_au", in: h).contains("WHEN") {
            try exec(h, """
            BEGIN IMMEDIATE;
            DROP TRIGGER IF EXISTS entries_au;
            CREATE TRIGGER entries_au AFTER UPDATE OF name_lc ON entries
            WHEN old.name_lc IS NOT new.name_lc BEGIN
                INSERT INTO entries_fts(entries_fts, rowid, name_lc) VALUES ('delete', old.id, old.name_lc);
                INSERT INTO entries_fts(rowid, name_lc) VALUES (new.id, new.name_lc);
            END;
            COMMIT;
            """)
        }
        // Report what an existing table actually uses.
        let fts = try sql(of: "entries_fts", in: h)
        if !fts.isEmpty { trigram = fts.contains("trigram") }
        return trigram
    }

    /// The CREATE statement of a schema object, or "" if there is none.
    private static func sql(of name: String, in h: OpaquePointer) throws -> String {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(h, "SELECT sql FROM sqlite_master WHERE name = ?", -1, &stmt, nil) == SQLITE_OK else { return "" }
        sqlite3_bind_text(stmt, 1, name, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return "" }
        return String(cString: c)
    }

    // MARK: Statement helpers

    private func handle() throws -> OpaquePointer {
        guard let db else { throw IndexError.sqlite(code: SQLITE_MISUSE, message: "database closed") }
        return db
    }

    private func error(_ rc: Int32) -> IndexError {
        .sqlite(code: rc, message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "closed")
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(try handle(), sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let s = stmt else { throw error(rc) }
        return s
    }

    private func bind(_ stmt: OpaquePointer, _ binds: [Bind]) {
        for (i, b) in binds.enumerated() {
            let idx = Int32(i + 1)
            switch b {
            case .text(let s): sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT)
            case .int(let n): sqlite3_bind_int64(stmt, idx, n)
            case .double(let d): sqlite3_bind_double(stmt, idx, d)
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
    }

    private func run(_ sql: String, _ binds: [Bind] = []) throws {
        let s = try prepare(sql)
        defer { sqlite3_finalize(s) }
        bind(s, binds)
        let rc = sqlite3_step(s)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw error(rc) }
    }

    private func query<T>(_ sql: String, _ binds: [Bind] = [], row: (OpaquePointer) -> T) throws -> [T] {
        let s = try prepare(sql)
        defer { sqlite3_finalize(s) }
        bind(s, binds)
        var out: [T] = []
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_ROW { out.append(row(s)) } else if rc == SQLITE_DONE { break } else { throw error(rc) }
        }
        return out
    }

    private func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try body()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    /// Range bounds matching every path strictly below `root` ("/" sorts just before "0").
    private static func descendantBounds(_ root: String) -> (String, String) {
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        return (base + "/", base + "0")
    }

    // MARK: Writes

    /// Inserts or updates rows in one transaction, stamping them with `generation`.
    public func upsert(_ entries: [IndexEntry], generation: Int64 = 0) throws {
        guard !entries.isEmpty else { return }
        try transaction {
            let s = try prepare("""
            INSERT INTO entries(path,parent,name,name_lc,ext,is_dir,is_pkg,size,modified,volume,gen)
            VALUES(?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(path) DO UPDATE SET parent=excluded.parent, name=excluded.name,
              name_lc=excluded.name_lc, ext=excluded.ext, is_dir=excluded.is_dir, is_pkg=excluded.is_pkg,
              size=excluded.size, modified=excluded.modified, volume=excluded.volume, gen=excluded.gen
            """)
            defer { sqlite3_finalize(s) }
            for e in entries {
                sqlite3_reset(s)
                sqlite3_bind_text(s, 1, e.path, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 2, e.parent, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 3, e.name, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 4, e.name.lowercased(), -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 5, e.ext, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(s, 6, e.isDirectory ? 1 : 0)
                sqlite3_bind_int64(s, 7, e.isPackage ? 1 : 0)
                if let size = e.size { sqlite3_bind_int64(s, 8, size) } else { sqlite3_bind_null(s, 8) }
                if let modified = e.modified { sqlite3_bind_double(s, 9, modified) } else { sqlite3_bind_null(s, 9) }
                sqlite3_bind_int64(s, 10, e.volume)
                sqlite3_bind_int64(s, 11, generation)
                let rc = sqlite3_step(s)
                guard rc == SQLITE_DONE else { throw error(rc) }
            }
        }
    }

    /// Deletes rows below `root` that were not stamped with `generation`. Returns the number removed.
    @discardableResult
    public func removeStale(under root: String, generation: Int64) throws -> Int {
        let (lo, hi) = Self.descendantBounds(root)
        try run("DELETE FROM entries WHERE path > ? AND path < ? AND gen != ?", [.text(lo), .text(hi), .int(generation)])
        return Int(sqlite3_changes(try handle()))
    }

    /// Deletes a path and everything below it.
    public func remove(path: String) throws {
        try remove(paths: [path])
    }

    /// Deletes each path and its descendants in a single transaction.
    public func remove(paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try transaction {
            let s = try prepare("DELETE FROM entries WHERE path = ? OR (path > ? AND path < ?)")
            defer { sqlite3_finalize(s) }
            for path in paths {
                let (lo, hi) = Self.descendantBounds(path)
                sqlite3_reset(s)
                sqlite3_bind_text(s, 1, path, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 2, lo, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 3, hi, -1, SQLITE_TRANSIENT)
                let rc = sqlite3_step(s)
                guard rc == SQLITE_DONE else { throw error(rc) }
            }
        }
    }

    public func contains(path: String) throws -> Bool {
        try !existingPaths(in: [path]).isEmpty
    }

    /// Subset of `paths` that already exist in the index, checked with one prepared statement.
    public func existingPaths(in paths: [String]) throws -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let s = try prepare("SELECT 1 FROM entries WHERE path = ? LIMIT 1")
        defer { sqlite3_finalize(s) }
        var found: Set<String> = []
        for path in paths {
            sqlite3_reset(s)
            sqlite3_bind_text(s, 1, path, -1, SQLITE_TRANSIENT)
            let rc = sqlite3_step(s)
            if rc == SQLITE_ROW { found.insert(path) }
            else if rc != SQLITE_DONE { throw error(rc) }
        }
        return found
    }

    public func recordCrawl(root: String, date: Date = Date()) throws {
        try run("INSERT INTO roots(path,last_crawl) VALUES(?,?) ON CONFLICT(path) DO UPDATE SET last_crawl=excluded.last_crawl",
                [.text(root), .double(date.timeIntervalSince1970)])
    }


    // MARK: Stats

    public func entryCount() throws -> Int {
        try query("SELECT COUNT(*) FROM entries", row: { Int(sqlite3_column_int64($0, 0)) }).first ?? 0
    }

    public func stats() throws -> IndexStats {
        let rows: [(String, Double?)] = try query("SELECT path, last_crawl FROM roots ORDER BY path") {
            (String(cString: sqlite3_column_text($0, 0)),
             sqlite3_column_type($0, 1) == SQLITE_NULL ? nil : sqlite3_column_double($0, 1))
        }
        var roots: [RootStats] = []
        for (p, t) in rows {
            let (lo, hi) = Self.descendantBounds(p)
            let n = try query("SELECT COUNT(*) FROM entries WHERE path > ? AND path < ?", [.text(lo), .text(hi)],
                              row: { Int(sqlite3_column_int64($0, 0)) }).first ?? 0
            roots.append(RootStats(path: p, lastFullCrawl: t.map(Date.init(timeIntervalSince1970:)), entryCount: n))
        }
        return IndexStats(entryCount: try entryCount(), roots: roots)
    }

    // MARK: Search

    public func search(_ text: String, limit: Int = 200) throws -> [FileItem] {
        try search(SearchQuery(text), limit: limit)
    }

    /// Ranking: exact name (or name without extension), then prefix, then substring; then shorter paths.
    public func search(_ q: SearchQuery, limit: Int = 200) throws -> [FileItem] {
        guard !q.isEmpty else { return [] }
        var conds: [String] = []
        var binds: [Bind] = []
        for term in q.terms {
            switch term {
            case .text(let raw):
                let t = raw.lowercased()
                if usesTrigram && t.count >= 3 {
                    conds.append("e.id IN (SELECT rowid FROM entries_fts WHERE entries_fts MATCH ?)")
                    binds.append(.text("\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\""))
                } else {
                    conds.append("e.name_lc LIKE ? ESCAPE '\\'")
                    binds.append(.text("%" + Self.likeEscape(t) + "%"))
                }
            case .path(let raw):
                let (segments, trailingSlash) = SearchQuery.pathParts(raw)
                guard !segments.isEmpty else { return [] }
                try appendPathCondition(segments: segments, trailingSlash: trailingSlash, conds: &conds, binds: &binds)
            case .ext(let e): conds.append("e.ext = ?"); binds.append(.text(e))
            case .largerThan(let n): conds.append("e.is_dir = 0 AND e.size > ?"); binds.append(.int(n))
            case .smallerThan(let n): conds.append("e.is_dir = 0 AND e.size < ?"); binds.append(.int(n))
            case .onlyFolders: conds.append("e.is_dir = 1 AND e.is_pkg = 0")
            case .onlyFiles: conds.append("(e.is_dir = 0 OR e.is_pkg = 1)")
            case .scope(let p):
                let (lo, hi) = Self.descendantBounds(p)
                conds.append("e.path > ? AND e.path < ?")
                binds.append(.text(lo)); binds.append(.text(hi))
            case .modifiedAfter(let d): conds.append("e.modified > ?"); binds.append(.double(d.timeIntervalSince1970))
            case .modifiedBefore(let d): conds.append("e.modified < ?"); binds.append(.double(d.timeIntervalSince1970))
            }
        }
        var sql = "SELECT e.path, e.name, e.is_dir, e.is_pkg, e.size, e.modified FROM entries e WHERE "
        sql += conds.joined(separator: " AND ")
        if let first = q.textTerms.first {
            sql += """
             ORDER BY CASE WHEN e.name_lc = ? OR e.name_lc LIKE ? ESCAPE '\\' THEN 0
                           WHEN e.name_lc LIKE ? ESCAPE '\\' THEN 1 ELSE 2 END,
                      length(e.path), e.path
            """
            binds.append(.text(first))
            binds.append(.text(Self.likeEscape(first) + ".%"))
            binds.append(.text(Self.likeEscape(first) + "%"))
        } else if let firstPath = q.pathTerms.first,
                  case let segments = SearchQuery.pathParts(firstPath).segments,
                  let last = segments.last {
            let contiguous = segments.map(Self.likeEscape).joined(separator: "/")
            let lastEsc = Self.likeEscape(last)
            sql += """
             ORDER BY CASE WHEN e.path LIKE ? ESCAPE '\\' OR e.path LIKE ? ESCAPE '\\' THEN 0
                           WHEN e.name_lc = ? OR e.name_lc LIKE ? ESCAPE '\\' THEN 1
                           WHEN e.name_lc LIKE ? ESCAPE '\\' THEN 2
                           WHEN e.name_lc LIKE ? ESCAPE '\\' THEN 3 ELSE 4 END,
                      length(e.path), e.path
            """
            binds.append(.text("%/" + contiguous))
            binds.append(.text("%/" + contiguous + ".%"))
            binds.append(.text(last))
            binds.append(.text(lastEsc + ".%"))
            binds.append(.text(lastEsc + "%"))
            binds.append(.text("%" + lastEsc + "%"))
        } else {
            sql += " ORDER BY length(e.path), e.path"
        }
        sql += " LIMIT ?"
        binds.append(.int(Int64(max(1, limit))))

        return try query(sql, binds) { s in
            let path = String(cString: sqlite3_column_text(s, 0))
            let name = String(cString: sqlite3_column_text(s, 1))
            let isDir = sqlite3_column_int(s, 2) != 0
            return FileItem(
                // Passing isDirectory saves URL a stat per result to find out.
                url: URL(fileURLWithPath: path, isDirectory: isDir),
                name: name,
                isDirectory: isDir,
                isPackage: sqlite3_column_int(s, 3) != 0,
                isHidden: name.hasPrefix("."),
                size: sqlite3_column_type(s, 4) == SQLITE_NULL ? nil : sqlite3_column_int64(s, 4),
                dateModified: sqlite3_column_type(s, 5) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(s, 5))
            )
        }
    }

    /// Translates a path term (`users/hadi/projects/arbor`) into SQL conditions.
    /// Uses FTS5 trigram on the last >=3-char segment plus B-tree range scans over matching
    /// directories so path queries stay indexed without a separate path FTS table; falls back
    /// to `LIKE` when no segment is trigram-eligible, roots aren't recorded yet, or too many
    /// directories match.
    private func appendPathCondition(segments: [String], trailingSlash: Bool,
                                     conds: inout [String], binds: inout [Bind]) throws {
        let escaped = segments.map(Self.likeEscape)
        let fullLike = "%" + escaped.joined(separator: "%/%") + "%"
        let dirLike = "%" + escaped.joined(separator: "%/%") + "/%"
        let exactDirLike = "%" + escaped.joined(separator: "%/%")

        func appendFallback() {
            if trailingSlash {
                conds.append("(e.path LIKE ? ESCAPE '\\' OR (e.is_dir = 1 AND e.path LIKE ? ESCAPE '\\'))")
                binds.append(.text(dirLike))
                binds.append(.text(exactDirLike))
            } else {
                conds.append("e.path LIKE ? ESCAPE '\\'")
                binds.append(.text(fullLike))
            }
        }

        guard usesTrigram, let anchorIdx = segments.lastIndex(where: { $0.count >= 3 }) else {
            appendFallback()
            return
        }
        let roots: [String] = try query("SELECT path FROM roots") {
            String(cString: sqlite3_column_text($0, 0))
        }
        guard !roots.isEmpty else {
            appendFallback()
            return
        }

        let anchor = segments[anchorIdx]
        let anchorFts = "\"" + anchor.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        let prefixSegments = Array(segments[...anchorIdx])
        let isLast = anchorIdx == segments.count - 1
        let dirPattern = (isLast && trailingSlash)
            ? exactDirLike
            : "%" + prefixSegments.map(Self.likeEscape).joined(separator: "%/%") + "%"

        let matchedEntryDirs: [String] = try query("""
            SELECT e.path FROM entries e
            WHERE e.is_dir = 1
              AND e.id IN (SELECT rowid FROM entries_fts WHERE entries_fts MATCH ?)
              AND e.path LIKE ? ESCAPE '\\'
            LIMIT 65
            """, [.text(anchorFts), .text(dirPattern)]) {
            String(cString: sqlite3_column_text($0, 0))
        }
        guard matchedEntryDirs.count <= 64 else {
            appendFallback()
            return
        }

        let matchedRootDirs = roots.filter {
            Self.pathMatches($0, segments: prefixSegments, trailingSlash: isLast && trailingSlash)
        }
        var dirs: [String] = []
        for d in (matchedRootDirs + matchedEntryDirs).sorted(by: { $0.count < $1.count }) {
            if dirs.contains(where: { d == $0 || d.hasPrefix($0 == "/" ? "/" : $0 + "/") }) { continue }
            dirs.append(d)
        }

        if isLast {
            var branches: [String] = []
            var branchBinds: [Bind] = []
            if trailingSlash {
                branches.append("(e.is_dir = 1 AND e.id IN (SELECT rowid FROM entries_fts WHERE entries_fts MATCH ?) AND e.path LIKE ? ESCAPE '\\')")
                branchBinds.append(.text(anchorFts))
                branchBinds.append(.text(exactDirLike))
            } else {
                branches.append("(e.id IN (SELECT rowid FROM entries_fts WHERE entries_fts MATCH ?) AND e.path LIKE ? ESCAPE '\\')")
                branchBinds.append(.text(anchorFts))
                branchBinds.append(.text(fullLike))
            }
            for d in dirs {
                let (lo, hi) = Self.descendantBounds(d)
                branches.append("(e.path > ? AND e.path < ?)")
                branchBinds.append(.text(lo))
                branchBinds.append(.text(hi))
            }
            conds.append("(" + branches.joined(separator: " OR ") + ")")
            binds.append(contentsOf: branchBinds)
        } else {
            guard !dirs.isEmpty else {
                conds.append("0 = 1")
                return
            }
            var rangeBranches: [String] = []
            for d in dirs {
                let (lo, hi) = Self.descendantBounds(d)
                rangeBranches.append("(e.path > ? AND e.path < ?)")
                binds.append(.text(lo))
                binds.append(.text(hi))
            }
            conds.append("(" + rangeBranches.joined(separator: " OR ") + ")")
            appendFallback()
        }
    }

    static func pathMatches(_ path: String, segments: [String], trailingSlash: Bool) -> Bool {
        guard !segments.isEmpty else { return false }
        let hay = trailingSlash ? (path.lowercased() + "/") : path.lowercased()
        var cursor = hay.startIndex
        for (i, seg) in segments.enumerated() {
            let needle = (trailingSlash && i == segments.count - 1) ? (seg + "/") : seg
            guard let found = hay[cursor...].range(of: needle) else { return false }
            cursor = found.upperBound
            if i + 1 < segments.count {
                guard let slash = hay[cursor...].firstIndex(of: "/") else { return false }
                cursor = hay.index(after: slash)
            }
        }
        return true
    }

    private static func likeEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
