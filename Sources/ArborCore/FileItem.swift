import Foundation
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
        self.name = name ?? url.lastPathComponent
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
    public var fileExtension: String { url.pathExtension.lowercased() }
}

extension FileItem {
    /// Prefetched by `DirectoryLoader` for every entry. The Kind text isn't among them: it is the
    /// slow one (a Launch Services lookup per file), so `init(url:kinds:)` reads it only when needed.
    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey, .isRegularFileKey, .isAliasFileKey,
        .fileSizeKey,
        .contentModificationDateKey, .creationDateKey,
    ]
    private static let resourceKeySet = Set(resourceKeys)

    /// Reads metadata for a URL. Missing values stay `nil`.
    public init(url: URL) throws {
        var kinds: [String: String] = [:]
        try self.init(url: url, kinds: &kinds)
    }

    /// `kinds` caches the Kind of plain files by extension while one folder is listed, since
    /// looking it up per file is most of the time it takes to list a big folder. Only files
    /// whose Kind comes from the extension alone are cached: not aliases ("Alias" whatever the
    /// extension), and only extensions with a declared type (for an unknown one, an old Mac
    /// type code can decide the Kind). An empty string marks an extension that isn't cached.
    init(url: URL, kinds: inout [String: String]) throws {
        let v = try url.resourceValues(forKeys: Self.resourceKeySet)
        let isLink = v.isSymbolicLink ?? false
        // For symlinks, describe the target (folder-ness, package-ness, size)
        // but keep the link's own url, name and dates.
        var t = v
        if isLink, let r = try? url.resolvingSymlinksInPath().resourceValues(forKeys: Self.resourceKeySet) {
            t = r
        }
        let isDir = t.isDirectory ?? false
        let ext = url.pathExtension
        let cacheable = v.isRegularFile == true && v.isAliasFile != true && !isLink && !ext.isEmpty
        let kind: String?
        if cacheable, let known = kinds[ext], !known.isEmpty {
            kind = known
        } else {
            kind = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription
            if cacheable, kinds[ext] == nil {
                let declared = UTType(filenameExtension: ext).map { !$0.isDynamic } ?? false
                kinds[ext] = declared ? (kind ?? "") : ""
            }
        }
        self.init(
            url: url,
            isDirectory: isDir,
            isPackage: t.isPackage ?? false,
            isHidden: v.isHidden ?? url.lastPathComponent.hasPrefix("."),
            isSymlink: isLink,
            size: isDir ? nil : Int64(t.fileSize ?? 0),
            dateModified: v.contentModificationDate,
            dateCreated: v.creationDate,
            kind: kind
        )
    }
}
