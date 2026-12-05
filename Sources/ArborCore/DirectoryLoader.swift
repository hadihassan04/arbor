import Foundation

/// Lists folder contents (call off the main thread).
public enum DirectoryLoader {
    public static func loadSync(_ folder: URL, showHidden: Bool = false) throws -> [FileItem] {
        var options: FileManager.DirectoryEnumerationOptions = []
        if !showHidden { options.insert(.skipsHiddenFiles) }
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: FileItem.resourceKeys,
            options: options
        )
        var kinds: [String: String] = [:]
        return urls.compactMap { try? FileItem(url: $0, kinds: &kinds) }
    }
}
