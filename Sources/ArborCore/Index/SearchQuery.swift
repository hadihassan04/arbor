import Foundation

/// Query language for the file index. Space-separated terms (double quotes group), all must match:
/// - `report`            name contains "report" (substring, case-insensitive)
/// - `docs/report`       path contains segments in order (e.g. `users/hadi/projects/arbor`, `~/docs/report`)
/// - `.pdf`              extension is pdf
/// - `>10mb` / `<500kb`  file size bounds (files only)
/// - `/folder` / `/file` only folders / only files
/// - `in:/some/path`     restrict to entries below a path (`~` allowed; quote paths with spaces)
/// - `modified:<7d`      modified within the last 7 days (units h, d, w, mo, y)
/// - `modified:>30d`     modified more than 30 days ago
/// - `modified:>2026-01-01` / `modified:<2026-01-01`  after / before a date
public struct SearchQuery: Equatable, Sendable {
    public enum Term: Equatable, Sendable {
        case text(String)
        case path(String)
        case ext(String)
        case largerThan(Int64)
        case smallerThan(Int64)
        case onlyFolders
        case onlyFiles
        case scope(String)
        case modifiedAfter(Date)
        case modifiedBefore(Date)
    }

    public let terms: [Term]

    public init(_ string: String, now: Date = Date()) {
        terms = Self.tokenize(string).map { Self.parse($0, now: now) }
    }

    public init(terms: [Term]) { self.terms = terms }

    public var isEmpty: Bool { terms.isEmpty }

    /// Lowercased free-text terms, in order.
    public var textTerms: [String] {
        terms.compactMap { if case .text(let t) = $0 { return t.lowercased() } else { return nil } }
    }

    /// Path terms, in order.
    public var pathTerms: [String] {
        terms.compactMap { if case .path(let p) = $0 { return p } else { return nil } }
    }

    static func tokenize(_ s: String) -> [String] {
        var tokens: [String] = []
        var cur = ""
        var inQuote = false
        for ch in s {
            if ch == "\"" { inQuote.toggle(); continue }
            if ch.isWhitespace && !inQuote {
                if !cur.isEmpty { tokens.append(cur); cur = "" }
            } else {
                cur.append(ch)
            }
        }
        if !cur.isEmpty { tokens.append(cur) }
        return tokens
    }

    static func parse(_ raw: String, now: Date) -> Term {
        let s = raw.lowercased()
        if s.hasPrefix("in:"), s.count > 3 {
            return .scope(normalizeScope(String(raw.dropFirst(3))))
        }
        if s.hasPrefix("modified:"), let t = parseModified(String(s.dropFirst(9)), now: now) { return t }
        if s == "/folder" || s == "/folders" { return .onlyFolders }
        if s == "/file" || s == "/files" { return .onlyFiles }
        if raw.contains("/") {
            return .path(normalizePathTerm(raw))
        }
        switch FilterQuery.parse(raw) {
        case .onlyFolders: return .onlyFolders
        case .onlyFiles: return .onlyFiles
        case .ext(let e): return .ext(e)
        case .largerThan(let n): return .largerThan(n)
        case .smallerThan(let n): return .smallerThan(n)
        case .text(let t): return .text(t)
        }
    }

    static func normalizeScope(_ p: String) -> String {
        URL(fileURLWithPath: (p as NSString).expandingTildeInPath).canonicalFileURL.path
    }

    static func normalizePathTerm(_ p: String) -> String {
        if p.hasPrefix("~/") {
            let home = FileManager.default.homeDirectoryForCurrentUser.canonicalFileURL.path
            let base = home.hasSuffix("/") ? String(home.dropLast()) : home
            return base + String(p.dropFirst(1))
        }
        return p
    }

    static func pathParts(_ raw: String) -> (segments: [String], trailingSlash: Bool) {
        let segments = raw.lowercased().split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        return (segments, raw.hasSuffix("/"))
    }

    /// Resolves a query that directly names an existing file or folder on disk
    /// (e.g. `/Applications`, `~/Desktop`, or `users/hadi/documents/projects/arbor`),
    /// including paths outside the index or with unquoted spaces.
    public static func resolveDirectPath(_ raw: String) -> FileItem? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        guard !trimmed.isEmpty, trimmed.contains("/") || trimmed == "~" else { return nil }
        let lower = trimmed.lowercased()
        if lower == "/folder" || lower == "/folders" || lower == "/file" || lower == "/files" { return nil }
        if lower.hasPrefix("in:") || lower.hasPrefix("modified:") { return nil }
        if trimmed.allSatisfy({ $0 == "/" }) { return nil }

        let candidate: String
        if trimmed == "~" {
            candidate = FileManager.default.homeDirectoryForCurrentUser.path
        } else if trimmed.hasPrefix("~/") {
            candidate = (trimmed as NSString).expandingTildeInPath
        } else if trimmed.hasPrefix("/") {
            candidate = trimmed
        } else {
            candidate = "/" + trimmed
        }

        var st = stat()
        guard stat(candidate, &st) == 0 else { return nil }
        let url = URL(fileURLWithPath: candidate).canonicalFileURL
        guard let v = try? url.resourceValues(forKeys: Set(IndexEntry.resourceKeys)) else { return nil }
        let isDir = v.isDirectory ?? false
        let name = url.lastPathComponent
        return FileItem(
            url: URL(fileURLWithPath: url.path, isDirectory: isDir),
            name: name,
            isDirectory: isDir,
            isPackage: v.isPackage ?? false,
            isHidden: name.hasPrefix("."),
            size: isDir ? nil : v.fileSize.map(Int64.init),
            dateModified: v.contentModificationDate
        )
    }

    static func parseModified(_ s: String, now: Date) -> Term? {
        guard let op = s.first, op == "<" || op == ">" else { return nil }
        let rest = String(s.dropFirst())
        if let seconds = parseDuration(rest) {
            let date = now.addingTimeInterval(-seconds)
            // `<7d` = newer than 7 days ago; `>7d` = older.
            return op == "<" ? .modifiedAfter(date) : .modifiedBefore(date)
        }
        let parts = rest.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3, let d = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) {
            return op == ">" ? .modifiedAfter(d) : .modifiedBefore(d)
        }
        return nil
    }

    static func parseDuration(_ s: String) -> TimeInterval? {
        let units: [(String, Double)] = [("mo", 30 * 86400), ("h", 3600), ("d", 86400), ("w", 7 * 86400), ("y", 365 * 86400)]
        for (suffix, mult) in units where s.hasSuffix(suffix) {
            guard let v = Double(s.dropLast(suffix.count)), v >= 0 else { return nil }
            return v * mult
        }
        return nil
    }
}
