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
    /// Pre-lowercased ASCII bytes for `.text` and `.ext` terms (empty if non-ASCII or other),
    /// avoiding repeated ASCII checks, lowercasing and String allocations on every item matched.
    private let asciiTerms: [[UInt8]]

    public init(_ string: String) {
        let parsed = string.split(whereSeparator: \.isWhitespace).map { Self.parse(String($0)) }
        terms = parsed
        asciiTerms = parsed.map { term in
            switch term {
            case .text(let t) where !t.isEmpty:
                let bytes = Array(t.utf8)
                guard bytes.allSatisfy({ $0 < 0x80 }) else { return [] }
                return bytes.map { $0 &- 0x41 < 26 ? $0 | 0x20 : $0 }
            case .ext(let e) where !e.isEmpty:
                let bytes = Array(e.utf8)
                return bytes.allSatisfy({ $0 < 0x80 }) ? bytes : []
            default:
                return []
            }
        }
    }

    public var isEmpty: Bool { terms.isEmpty }

    public func matches(_ item: FileItem) -> Bool {
        for i in terms.indices {
            switch terms[i] {
            case .text(let t):
                let needle = asciiTerms[i]
                if !needle.isEmpty {
                    if !Self.containsASCII(item.name, lowerNeedle: needle) { return false }
                } else if item.name.range(of: t, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
                    return false
                }
            case .ext(let e):
                let extBytes = asciiTerms[i]
                if !extBytes.isEmpty {
                    if !item.hasASCIIExtension(extBytes) { return false }
                } else if item.fileExtension != e {
                    return false
                }
            case .largerThan(let n):
                if item.isFolder || (item.size ?? 0) <= n { return false }
            case .smallerThan(let n):
                if item.isFolder || (item.size ?? 0) >= n { return false }
            case .onlyFolders:
                if !item.isFolder { return false }
            case .onlyFiles:
                if item.isFolder { return false }
            }
        }
        return true
    }

    /// Case- and diacritic-insensitive substring test against a pre-lowercased ASCII needle.
    /// Falls back to Foundation only for non-ASCII names (where diacritics may matter).
    private static func containsASCII(_ name: String, lowerNeedle needle: [UInt8]) -> Bool {
        let fast: Bool? = name.utf8.withContiguousStorageIfAvailable { n in
            guard n.allSatisfy({ $0 < 0x80 }) else { return nil }
            let m = needle.count
            guard m <= n.count else { return false }
            let first = needle[0]
            let limit = n.count - m
            @inline(__always) func lower(_ b: UInt8) -> UInt8 { b &- 0x41 < 26 ? b | 0x20 : b }
            outer: for start in 0...limit {
                if lower(n[start]) != first { continue }
                for j in 1..<m where lower(n[start + j]) != needle[j] { continue outer }
                return true
            }
            return false
        } ?? nil
        return fast ?? (name.range(of: String(decoding: needle, as: UTF8.self),
                                   options: [.caseInsensitive, .diacriticInsensitive]) != nil)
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
