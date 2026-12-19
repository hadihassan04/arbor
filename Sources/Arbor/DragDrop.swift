import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Starts AppKit dragging sessions for file rows, so a multi-selection drags as
/// several file URLs (Finder and other apps receive all of them).
@MainActor
final class FileDragSource: NSObject, NSDraggingSource {
    static let shared = FileDragSource()

    private(set) var isDragging = false

    /// Begins a drag of `urls` using the current mouse-dragged event. Returns false if it couldn't start.
    @discardableResult
    func begin(_ urls: [URL]) -> Bool {
        guard !isDragging, !urls.isEmpty,
              let event = NSApp.currentEvent,
              event.type == .leftMouseDragged || event.type == .leftMouseDown,
              let view = event.window?.contentView else { return false }
        let p = view.convert(event.locationInWindow, from: nil)
        let lastFrame = NSRect(x: p.x - 16 + 16, y: p.y - 16 - 16, width: 32, height: 32)
        let items: [NSDraggingItem] = urls.enumerated().map { i, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            if i < 64 {
                let icon = FileIconCache.icon(for: url)
                let offset = CGFloat(min(i, 4)) * 4
                item.setDraggingFrame(NSRect(x: p.x - 16 + offset, y: p.y - 16 - offset, width: 32, height: 32), contents: icon)
            } else {
                item.setDraggingFrame(lastFrame, contents: nil)
            }
            return item
        }
        isDragging = true
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
        return true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .move, .link, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
    }
}

/// Reads the file URLs of the drag in progress (works for drags from Finder too).
/// Cached by pasteboard changeCount so `dropUpdated` doesn't repeat IPC on every mouse move.
@MainActor
enum DragPasteboard {
    private static var lastChangeCount: Int?
    private static var cachedURLs: [URL] = []

    static func fileURLs() -> [URL] {
        let pb = NSPasteboard(name: .drag)
        let count = pb.changeCount
        if lastChangeCount == count { return cachedURLs }
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        lastChangeCount = count
        cachedURLs = urls
        return urls
    }
}

/// Drop target for a folder (a pane's background or a folder row).
struct FileDropDelegate: DropDelegate {
    let destination: URL
    let setTargeted: (Bool) -> Void

    private var sources: [URL] { DragPasteboard.fileURLs() }

    func validateDrop(info: DropInfo) -> Bool {
        guard info.hasItemsConforming(to: [.fileURL]) else { return false }
        let s = sources
        return s.isEmpty || s.contains { Transfers.isValid($0, into: destination) }
    }

    func dropEntered(info: DropInfo) { setTargeted(true) }
    func dropExited(info: DropInfo) { setTargeted(false) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let s = sources
        guard let first = s.first else { return DropProposal(operation: .copy) }
        if !s.contains(where: { Transfers.isValid($0, into: destination) }) { return DropProposal(operation: .forbidden) }
        let kind = Transfers.operation(for: first, into: destination, modifiers: NSEvent.modifierFlags)
        return DropProposal(operation: kind == .copy ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        setTargeted(false)
        let modifiers = NSEvent.modifierFlags
        let dest = destination
        let urls = sources
        if !urls.isEmpty {
            // Wait until NSCoreDragReceiveMessageProc and its CA transaction unwind,
            // otherwise AppKit suppresses any conflict NSAlert.runModal().
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                Transfers.drop(urls, into: dest, modifiers: modifiers)
            }
            return true
        }
        // Fallback: load URLs from the item providers.
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        let collector = URLCollector(expected: providers.count) { urls in
            Transfers.drop(urls, into: dest, modifiers: modifiers)
        }
        for p in providers {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                Task { @MainActor in collector.add(url) }
            }
        }
        return true
    }
}

@MainActor
private final class URLCollector {
    private var urls: [URL] = []
    private var remaining: Int
    private let done: ([URL]) -> Void

    init(expected: Int, done: @escaping ([URL]) -> Void) {
        remaining = expected
        self.done = done
    }

    func add(_ url: URL?) {
        if let url { urls.append(url) }
        remaining -= 1
        if remaining == 0 { done(urls) }
    }
}
