import Foundation

/// Lists folder contents (call off the main thread) using `getattrlistbulk(2)`,
/// falling back to `FileItem(url:)` only for symlinks and aliases.
public enum DirectoryLoader {
    public static func loadSync(_ folder: URL, showHidden: Bool = false) throws -> [FileItem] {
        let dirPath = folder.path
        let fd = open(dirPath, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else {
            // Fall back to FileManager so the thrown Cocoa error matches macOS conventions.
            let urls = try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: FileItem.resourceKeys,
                options: showHidden ? [] : [.skipsHiddenFiles])
            return urls.compactMap { try? FileItem(url: $0) }
        }
        defer { close(fd) }

        var request = BulkDir.makeAttrList([.crtime, .modtime, .fndrInfo, .flags, .dataLen])
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: BulkDir.bufferSize, alignment: 8)
        defer { buffer.deallocate() }

        let dirPrefix = dirPath == "/" ? "/" : dirPath + "/"
        var items: [FileItem] = []

        while BulkDir.readBatch(fd: fd, request: &request, buffer: buffer, visit: { e in
            if !showHidden && e.isHidden { return }
            let name = String(cString: e.namePtr)
            let itemURL = URL(fileURLWithPath: dirPrefix + name, isDirectory: e.isDir)
            if e.type == VLNK.rawValue || e.isAlias {
                if let item = try? FileItem(url: itemURL) { items.append(item) }
                return
            }
            let isPackage = e.isDir && (name.contains(".") || e.hasBundleBit)
                && ((try? itemURL.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false)
            let ext = FileItem.lowercasedExtension(of: name)
            let kind = KindCache.resolve(for: itemURL, ext: ext, cacheable: e.type == VREG.rawValue && !ext.isEmpty)
            items.append(FileItem(
                url: itemURL, name: name, isDirectory: e.isDir, isPackage: isPackage,
                isHidden: e.isHidden, isSymlink: false, size: e.isDir ? nil : e.dataLength,
                dateModified: e.modtime.map(Date.init(timeIntervalSince1970:)),
                dateCreated: e.crtime.map(Date.init(timeIntervalSince1970:)), kind: kind))
        }) > 0 {}
        return items
    }
}
