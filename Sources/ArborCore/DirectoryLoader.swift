import Foundation

/// Lists folder contents off the main thread.
public enum DirectoryLoader {
    public static func load(_ folder: URL, showHidden: Bool = false) async throws -> [FileItem] {
        try await Task.detached(priority: .userInitiated) {
            try loadSync(folder, showHidden: showHidden)
        }.value
    }

    public static func loadSync(_ folder: URL, showHidden: Bool = false) throws -> [FileItem] {
        var options: FileManager.DirectoryEnumerationOptions = []
        if !showHidden { options.insert(.skipsHiddenFiles) }
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: FileItem.resourceKeys,
            options: options
        )
        return urls.compactMap { try? FileItem(url: $0) }
    }
}
