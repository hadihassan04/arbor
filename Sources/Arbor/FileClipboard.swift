import AppKit
import Foundation
import Observation

/// Copy, Cut and Paste of files through the general pasteboard, so it works with Finder
/// in both directions. Files go on the pasteboard as file URLs (plus their paths as text).
/// Cut remembers the pasteboard's change count: Paste moves only while that content is
/// still on the pasteboard, otherwise it copies. ⌥⌘V always moves, as in Finder.
@MainActor
enum FileClipboard {
    private static var cutChangeCount: Int?
    /// Items waiting to be moved by Paste: drawn dimmed, as in Finder.
    static let cutItems = CutItems()

    /// Cut items stay dimmed only while they're still on the pasteboard. Another app can
    /// replace it while Arbor is in the background, so check when Arbor comes back.
    static func refreshCutState() {
        if cutChangeCount != nil, !isCut { forgetCut() }
    }

    private static func forgetCut() {
        cutChangeCount = nil
        cutItems.urls = []
    }

    static func copy(_ urls: [URL]) { write(urls, cut: false) }
    static func cut(_ urls: [URL]) { write(urls, cut: true) }

    private static func write(_ urls: [URL], cut: Bool) {
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        cutChangeCount = cut ? pb.changeCount : nil
        cutItems.urls = cut ? Set(urls.map(\.standardizedFileURL)) : []
    }

    /// File URLs on the pasteboard (from Arbor, Finder or any other app).
    static var items: [URL] {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                                                    options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls ?? []
    }

    static var canPaste: Bool {
        NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    /// Whether Paste would move (the files were cut and are still what's on the pasteboard).
    static var isCut: Bool { cutChangeCount == NSPasteboard.general.changeCount }

    /// Pastes the pasteboard's files into `folder`. Copies into the folder they're already in
    /// get Finder's "name copy" names; other name conflicts are asked about.
    static func paste(into folder: URL, forceMove: Bool = false) {
        let sources = items
        guard !sources.isEmpty else { return }
        let move = forceMove || isCut
        let folder = folder.standardizedFileURL
        var plan: [(source: URL, destination: URL, kind: TransferKind)] = []
        var duplicates: [TransferJob] = []
        var taken = Set<String>()
        for src in sources.map(\.standardizedFileURL) {
            guard Transfers.isValid(src, into: folder) else { continue }
            let sameFolder = src.deletingLastPathComponent().standardizedFileURL.path == folder.path
            if move {
                if !sameFolder { plan.append((src, folder.appendingPathComponent(src.lastPathComponent), .move)) }
            } else if sameFolder {
                let dest = FileNaming.duplicateURL(for: src, taken: taken)
                taken.insert(dest.path)
                duplicates.append(TransferJob(source: src, destination: dest))
            } else {
                plan.append((src, folder.appendingPathComponent(src.lastPathComponent), .copy))
            }
        }
        guard let resolved = Transfers.resolveConflicts(plan) else { return }
        TransferManager.shared.run(resolved.filter { $0.1 == .move }.map(\.0), kind: .move)
        TransferManager.shared.run(resolved.filter { $0.1 == .copy }.map(\.0) + duplicates, kind: .copy)
        // Cut items are gone from their old place: a second Paste must not try to move them again.
        if move, isCut { NSPasteboard.general.clearContents(); forgetCut() }
    }
}

@MainActor @Observable
final class CutItems {
    fileprivate(set) var urls: Set<URL> = []

    func contains(_ url: URL) -> Bool { !urls.isEmpty && urls.contains(url.standardizedFileURL) }

    fileprivate init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { FileClipboard.refreshCutState() }
        }
    }
}
