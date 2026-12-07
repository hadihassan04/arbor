import AppKit
import Foundation

/// File-system actions with user-facing error reporting.
@MainActor
enum FileOps {
    static func rename(_ url: URL, to newName: String, then done: @escaping @MainActor () -> Void) {
        let dest = url.deletingLastPathComponent().appendingPathComponent(newName)
        if perform({ try FileManager.default.moveItem(at: url, to: dest) }) {
            done()
        }
    }

    static func trash(_ urls: [URL], then done: @escaping @MainActor () -> Void) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { _, error in
            Task { @MainActor in
                if let error { present(error) }
                done()
            }
        }
    }

    /// Creates "untitled folder", "untitled folder 2", … and returns its URL.
    @discardableResult
    static func newFolder(in folder: URL) -> URL? {
        let url = FileNaming.uniqueURL(in: folder, base: "untitled folder", ext: "", first: 1) { base, n in
            n == 1 ? base : "\(base) \(n)"
        }
        return perform { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) } ? url : nil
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
