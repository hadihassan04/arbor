import Foundation

public enum CaseStyle: Sendable, Hashable {
    case lower, upper, title
}

/// One step of a rename pipeline. Rules are applied in order.
public enum RenameRule: Sendable, Hashable {
    /// Replace text. With `regex`, `replacement` may use `$1`-style groups.
    case replace(find: String, with: String, regex: Bool = false, caseSensitive: Bool = true)
    case prefix(String)
    /// Appended to the base name (before the extension unless `includeExtension`).
    case suffix(String)
    case changeCase(CaseStyle)
    /// Replaces the whole name with `template`. `{n}` is the number, `{name}`
    /// the name as it was before this rule. The number for the item at batch
    /// index `i` is `start + i * step`, zero-padded to `padding` digits.
    case sequence(template: String, start: Int = 1, step: Int = 1, padding: Int = 0)
}

public enum RenameConflict: Sendable, Hashable {
    /// Another item in the batch ends up with the same name in the same folder.
    case duplicateInBatch
    /// A file outside the batch already has the new name.
    case existingFile
    case emptyName
    /// Name contains "/" or ":" (or is "." / "..", or too long).
    case invalidName
    /// A regex rule has an invalid pattern.
    case invalidPattern
}

public struct RenamePreview: Sendable, Hashable {
    public let url: URL
    public let newName: String
    public let conflict: RenameConflict?
    public var oldName: String { url.lastPathComponent }
    public var isChange: Bool { newName != oldName }
    public var newURL: URL { url.deletingLastPathComponent().appendingPathComponent(newName) }
}

public struct RenameResult: Sendable {
    public let url: URL
    public let newURL: URL?
    public let error: String?
    public var succeeded: Bool { error == nil && newURL != nil }
}

public struct BatchRenamer: Sendable {
    public var rules: [RenameRule]
    /// When false (default) rules see only the base name and the extension is kept
    /// (or replaced by `newExtension`). When true rules apply to the full file name.
    public var includeExtension: Bool
    /// Replaces the extension (without dot; "" removes it). Ignored if `includeExtension`.
    public var newExtension: String?

    public init(rules: [RenameRule] = [], includeExtension: Bool = false, newExtension: String? = nil) {
        self.rules = rules
        self.includeExtension = includeExtension
        self.newExtension = newExtension
    }

    // MARK: Name computation

    /// Computes the new file name for `name` at batch position `index`.
    /// `invalidPattern` is set if a regex rule failed to compile.
    func newName(for name: String, index: Int, invalidPattern: inout Bool) -> String {
        let ns = name as NSString
        let ext = includeExtension ? "" : ns.pathExtension
        var base = includeExtension ? name : ns.deletingPathExtension
        for rule in rules {
            base = Self.apply(rule, to: base, index: index, invalidPattern: &invalidPattern)
        }
        if includeExtension { return base }
        let finalExt = newExtension.map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 } ?? ext
        return finalExt.isEmpty ? base : base + "." + finalExt
    }

    private static func apply(_ rule: RenameRule, to s: String, index: Int, invalidPattern: inout Bool) -> String {
        switch rule {
        case let .replace(find, with, regex, caseSensitive):
            guard !find.isEmpty else { return s }
            if regex {
                let opts: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
                guard let re = try? NSRegularExpression(pattern: find, options: opts) else {
                    invalidPattern = true
                    return s
                }
                return re.stringByReplacingMatches(
                    in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
            }
            return s.replacingOccurrences(of: find, with: with,
                                          options: caseSensitive ? [] : [.caseInsensitive])
        case let .prefix(p): return p + s
        case let .suffix(x): return s + x
        case let .changeCase(style):
            switch style {
            case .lower: return s.lowercased()
            case .upper: return s.uppercased()
            case .title: return titleCased(s)
            }
        case let .sequence(template, start, step, padding):
            let n = start + index * step
            var digits = String(abs(n))
            if digits.count < padding { digits = String(repeating: "0", count: padding - digits.count) + digits }
            if n < 0 { digits = "-" + digits }
            return template.replacingOccurrences(of: "{name}", with: s)
                .replacingOccurrences(of: "{n}", with: digits)
        }
    }

    static func titleCased(_ s: String) -> String {
        var out = ""
        var startOfWord = true
        for ch in s {
            if ch.isLetter {
                out += startOfWord ? ch.uppercased() : ch.lowercased()
                startOfWord = false
            } else {
                out.append(ch)
                startOfWord = !(ch.isNumber || ch == "'")
            }
        }
        return out
    }

    // MARK: Preview

    /// One preview per item, in input order, with conflicts detected.
    public func preview(_ items: [URL]) -> [RenamePreview] {
        let fm = FileManager.default
        func key(_ dir: URL, _ name: String) -> String {
            (dir.standardizedFileURL.path + "/" + name).lowercased()
        }
        let oldKeys = Set(items.map { key($0.deletingLastPathComponent(), $0.lastPathComponent) })

        var names: [(URL, String, Bool)] = []
        for (i, url) in items.enumerated() {
            var bad = false
            let n = newName(for: url.lastPathComponent, index: i, invalidPattern: &bad)
            names.append((url, n, bad))
        }
        var counts: [String: Int] = [:]
        for (url, n, _) in names { counts[key(url.deletingLastPathComponent(), n), default: 0] += 1 }

        return names.map { url, n, badPattern in
            let dir = url.deletingLastPathComponent()
            let k = key(dir, n)
            var conflict: RenameConflict?
            if badPattern {
                conflict = .invalidPattern
            } else if n.isEmpty || n.trimmingCharacters(in: .whitespaces).isEmpty {
                conflict = .emptyName
            } else if n.contains("/") || n.contains(":") || n == "." || n == ".."
                        || n.utf8.count > 255 {
                conflict = .invalidName
            } else if counts[k, default: 0] > 1 {
                conflict = .duplicateInBatch
            } else if n != url.lastPathComponent, !oldKeys.contains(k),
                      fm.fileExists(atPath: dir.appendingPathComponent(n).path) {
                conflict = .existingFile
            }
            return RenamePreview(url: url, newName: n, conflict: conflict)
        }
    }

    // MARK: Apply

    /// Applies previews that change a name and have no conflict. Every move goes
    /// through a temporary name first so swaps and cycles (a→b, b→a) work.
    /// If a step fails the item is restored and reported with an error.
    @discardableResult
    public static func apply(_ previews: [RenamePreview]) -> [RenameResult] {
        let fm = FileManager.default
        var results: [RenameResult?] = Array(repeating: nil, count: previews.count)
        var staged: [(index: Int, temp: URL)] = []

        // Phase 1: move to temporary names.
        for (i, p) in previews.enumerated() {
            if let c = p.conflict {
                results[i] = RenameResult(url: p.url, newURL: nil, error: "Conflict: \(c)")
            } else if !p.isChange {
                results[i] = RenameResult(url: p.url, newURL: p.url, error: nil)
            } else {
                let temp = p.url.deletingLastPathComponent()
                    .appendingPathComponent(".arbor-rename-\(UUID().uuidString)")
                do {
                    try fm.moveItem(at: p.url, to: temp)
                    staged.append((i, temp))
                } catch {
                    results[i] = RenameResult(url: p.url, newURL: nil, error: error.localizedDescription)
                }
            }
        }
        // Phase 2: move to final names; restore the original on failure.
        for (i, temp) in staged {
            let p = previews[i]
            do {
                try fm.moveItem(at: temp, to: p.newURL)
                results[i] = RenameResult(url: p.url, newURL: p.newURL, error: nil)
            } catch {
                try? fm.moveItem(at: temp, to: p.url)
                results[i] = RenameResult(url: p.url, newURL: nil, error: error.localizedDescription)
            }
        }
        return results.compactMap { $0 }
    }

    /// Convenience: preview then apply. Returns the results.
    @discardableResult
    public func rename(_ items: [URL]) -> [RenameResult] {
        Self.apply(preview(items))
    }
}
