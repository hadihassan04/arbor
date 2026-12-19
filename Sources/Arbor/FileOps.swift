import AppKit
import ArborCore
import Foundation

/// File-system actions with user-facing error reporting.
@MainActor
enum FileOps {
    static func rename(_ url: URL, to newName: String, then done: @escaping @MainActor () -> Void) {
        let dest = url.deletingLastPathComponent().appendingPathComponent(newName)
        if perform({ try FileManager.default.moveItem(at: url, to: dest) }) {
            TrailManager.shared.record(.rename(from: url, to: dest))
            done()
        }
    }

    static func trash(_ urls: [URL], then done: @escaping @MainActor () -> Void) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { newURLs, error in
            let moved = urls.compactMap { original -> FileMove? in
                guard let trashed = newURLs[original] else { return nil }
                return FileMove(source: original, destination: trashed)
            }
            Task { @MainActor in
                if let error { present(error) }
                if !moved.isEmpty { TrailManager.shared.record(.trash(moved)) }
                done()
            }
        }
    }

    /// Creates "New Folder", "New Folder 2", … and returns its URL.
    @discardableResult
    static func newFolder(in folder: URL) -> URL? {
        let url = FileNaming.uniqueURL(in: folder, base: "New Folder", ext: "", first: 1) { base, n in
            n == 1 ? base : "\(base) \(n)"
        }
        guard perform({ try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }) else {
            return nil
        }
        TrailManager.shared.record(.newFolder(url))
        return url
    }

    /// Creates "New Folder" in `folder` and moves `urls` into it.
    /// Returns the new folder's URL if at least one item was moved.
    @discardableResult
    static func newFolderWithSelection(_ urls: [URL], in folder: URL) -> URL? {
        guard !urls.isEmpty else { return nil }
        let fm = FileManager.default
        let destFolder = FileNaming.uniqueURL(in: folder, base: "New Folder", ext: "", first: 1) { base, n in
            n == 1 ? base : "\(base) \(n)"
        }
        guard perform({ try fm.createDirectory(at: destFolder, withIntermediateDirectories: false) }) else {
            return nil
        }
        var moved: [FileMove] = []
        var firstError: Error?
        for url in urls {
            let target = destFolder.appendingPathComponent(url.lastPathComponent)
            do {
                try fm.moveItem(at: url, to: target)
                moved.append(FileMove(source: url, destination: target))
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if moved.isEmpty {
            try? fm.removeItem(at: destFolder)
            if let firstError { present(firstError) }
            return nil
        }
        if let firstError { present(firstError) }
        TrailManager.shared.record(.newFolderWithSelection(folder: destFolder, moved: moved))
        return destFolder
    }

    static func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    static func copyPaths(_ urls: [URL]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    @discardableResult
    static func perform(_ body: () throws -> Void) -> Bool {
        do { try body(); return true } catch { present(error); return false }
    }

    static func present(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.runModal()
    }
}
