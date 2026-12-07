import Foundation
import Synchronization
import UniformTypeIdentifiers

/// Metadata for one entry in a folder.
public struct FileItem: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    /// Bundles like `.app` are directories on disk but behave like files.
    public let isPackage: Bool
    public let isHidden: Bool
    public let isSymlink: Bool
    /// Byte size for files; `nil` for folders (computed lazily elsewhere).
    public let size: Int64?
    public let dateModified: Date?
    public let dateCreated: Date?
    public let kind: String?

    public init(
        url: URL,
        name: String? = nil,
        isDirectory: Bool,
        isPackage: Bool = false,
        isHidden: Bool = false,
        isSymlink: Bool = false,
        size: Int64? = nil,
        dateModified: Date? = nil,
        dateCreated: Date? = nil,
        kind: String? = nil
    ) {
        self.url = url
        var nativeName = name ?? url.lastPathComponent
        // Ensure native contiguous UTF-8 storage once (avoids NSString bridge fallback during filtering).
        nativeName.makeContiguousUTF8()
        self.name = nativeName
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.isSymlink = isSymlink
        self.size = size
        self.dateModified = dateModified
        self.dateCreated = dateCreated
        self.kind = kind
    }

    /// True for folders the user can navigate into (not packages).
    public var isFolder: Bool { isDirectory && !isPackage }

    /// Lowercased extension without the dot, or "" if none.
    public var fileExtension: String { Self.lowercasedExtension(of: name) }

    /// Zero-allocation case-insensitive extension check against a lowercased ASCII extension.
    func hasASCIIExtension(_ lowerExt: [UInt8]) -> Bool {
        name.utf8.withContiguousStorageIfAvailable { bytes in
            let extLen = lowerExt.count
            // Need at least 1 char before '.', the '.', and `extLen` chars after.
            guard bytes.count >= extLen + 2, bytes[bytes.count - extLen - 1] == 0x2E else { return false }
            let start = bytes.count - extLen
            for i in 0..<extLen {
                let b = bytes[start + i]
                let lb = b &- 0x41 < 26 ? b | 0x20 : b
                if lb != lowerExt[i] { return false }
            }
            return true
        } ?? (fileExtension == String(decoding: lowerExt, as: UTF8.self))
    }

    /// Fast extension extraction matching `URL.pathExtension.lowercased()` without URL/NSString bridging.
    static func lowercasedExtension(of name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { return "" }
        let after = name.index(after: dot)
        guard after < name.endIndex else { return "" }
        return name[after...].lowercased()
    }
}

/// Process-wide cache of localized Kind strings for declared regular-file extensions.
/// Only plain non-alias, non-symlink files with a declared UTType are cached; an empty
/// string marks an undeclared extension so Launch Services isn't asked about its UTType again.
enum KindCache {
    static let storage = Mutex<[String: String]>([:])

    static func lookup(_ ext: String) -> String? {
        storage.withLock { $0[ext] }
    }

    static func store(_ ext: String, kind: String?) {
        let declared = UTType(filenameExtension: ext).map { !$0.isDynamic } ?? false
        let value = declared ? (kind ?? "") : ""
        storage.withLock { cache in
            if cache[ext] == nil { cache[ext] = value }
        }
    }

    static func resolve(for url: URL, ext: String, cacheable: Bool) -> String? {
        if cacheable, let known = lookup(ext) {
            return known.isEmpty ? lookupKind(url) : known
        }
        let kind = lookupKind(url)
        if cacheable { store(ext, kind: kind) }
        return kind
    }

    static func lookupKind(_ url: URL) -> String? {
        (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription
    }
}

extension FileItem {
    /// Prefetched by `DirectoryLoader` for every entry. The Kind text isn't among them: it is the
    /// slow one (a Launch Services lookup per file), so `init(url:)` reads it only on cache misses.
    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey, .isRegularFileKey, .isAliasFileKey,
        .fileSizeKey,
        .contentModificationDateKey, .creationDateKey,
    ]
    private static let resourceKeySet = Set(resourceKeys)

    /// Reads metadata for a URL. Missing values stay `nil`.
    public init(url: URL) throws {
        let v = try url.resourceValues(forKeys: Self.resourceKeySet)
        let isLink = v.isSymbolicLink ?? false
        // For symlinks, describe the target (folder-ness, package-ness, size)
        // but keep the link's own url, name and dates.
        var t = v
        if isLink, let r = try? url.resolvingSymlinksInPath().resourceValues(forKeys: Self.resourceKeySet) {
            t = r
        }
        let isDir = t.isDirectory ?? false
        let name = url.lastPathComponent
        let ext = Self.lowercasedExtension(of: name)
        let cacheable = v.isRegularFile == true && v.isAliasFile != true && !isLink && !ext.isEmpty
        let kind = KindCache.resolve(for: url, ext: ext, cacheable: cacheable)
        self.init(
            url: url,
            name: name,
            isDirectory: isDir,
            isPackage: t.isPackage ?? false,
            isHidden: v.isHidden ?? name.hasPrefix("."),
            isSymlink: isLink,
            size: isDir ? nil : Int64(t.fileSize ?? 0),
            dateModified: v.contentModificationDate,
            dateCreated: v.creationDate,
            kind: kind
        )
    }
}
