import Foundation

/// A small per-pane filter language. Space-separated terms, all must match:
/// - `report`      name contains "report" (case-insensitive)
/// - `.pdf`        extension is pdf
/// - `>10mb`       file larger than 10 MB (units: b, kb, mb, gb, tb; base 1000)
/// - `<500kb`      file smaller than 500 KB
/// - `/folder`     only folders;  `/file` only files
public struct FilterQuery: Equatable, Sendable {
    public enum Term: Equatable, Sendable {
        case text(String)
        case ext(String)
        case largerThan(Int64)
        case smallerThan(Int64)
        case onlyFolders
        case onlyFiles
    }

    public let terms: [Term]

    public init(_ string: String) {
        terms = string.split(whereSeparator: \.isWhitespace).map { Self.parse(String($0)) }
    }

    public var isEmpty: Bool { terms.isEmpty }

    public func matches(_ item: FileItem) -> Bool {
        terms.allSatisfy { term in
            switch term {
            case .text(let t):
                return Self.contains(item.name, t)
            case .ext(let e):
                return item.fileExtension == e
            case .largerThan(let n):
                return !item.isFolder && (item.size ?? 0) > n
            case .smallerThan(let n):
                return !item.isFolder && (item.size ?? 0) < n
            case .onlyFolders:
                return item.isFolder
            case .onlyFiles:
                return !item.isFolder
            }
        }
    }

    /// Case- and diacritic-insensitive substring test. ASCII names and terms (most of them)
    /// take a byte comparison that gives the same answer about 10x faster than Foundation.
    /// (One difference: Foundation treats CRLF as one character, so a lone "\r" or "\n" term
    /// wouldn't match inside it. Terms are split on whitespace, so they never contain either.)
    static func contains(_ name: String, _ term: String) -> Bool {
        var name = name, term = term
        let fast: Bool? = name.withUTF8 { n in
            term.withUTF8 { t in
                guard n.allSatisfy({ $0 < 0x80 }), t.allSatisfy({ $0 < 0x80 }) else { return nil }
                if t.isEmpty { return nil }
                guard t.count <= n.count else { return false }
                @inline(__always) func lower(_ b: UInt8) -> UInt8 { b &- 0x41 < 26 ? b | 0x20 : b }
                outer: for start in 0...(n.count - t.count) {
                    for i in 0..<t.count where lower(n[start + i]) != lower(t[i]) { continue outer }
                    return true
                }
                return false
            }
        }
        return fast ?? (name.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
    }

    static func parse(_ raw: String) -> Term {
        let s = raw.lowercased()
        if s == "/folder" || s == "/folders" { return .onlyFolders }
        if s == "/file" || s == "/files" { return .onlyFiles }
        if s.count > 1, s.hasPrefix("."), !s.dropFirst().contains(".") {
            return .ext(String(s.dropFirst()))
        }
        if let first = s.first, first == ">" || first == "<", let bytes = parseSize(String(s.dropFirst())) {
            return first == ">" ? .largerThan(bytes) : .smallerThan(bytes)
        }
        return .text(raw)
    }

    /// "10mb" → 10_000_000. Returns nil when not a size.
    public static func parseSize(_ s: String) -> Int64? {
        let units: [(String, Double)] = [("tb", 1e12), ("gb", 1e9), ("mb", 1e6), ("kb", 1e3), ("k", 1e3), ("m", 1e6), ("g", 1e9), ("b", 1)]
        for (suffix, mult) in units where s.hasSuffix(suffix) {
            let num = s.dropLast(suffix.count).replacingOccurrences(of: ",", with: ".")
            guard let v = Double(num), v >= 0 else { return nil }
            return Int64(v * mult)
        }
        if let v = Double(s), v >= 0 { return Int64(v) }
        return nil
    }
}
