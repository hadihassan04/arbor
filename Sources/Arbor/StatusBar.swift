import ArborCore
import Observation
import SwiftUI

struct StatusBar: View {
    let model: CanvasModel
    @Environment(WindowChromeState.self) private var chrome

    var body: some View {
        HStack(spacing: 12) {
            Text(selectionText)
                .contentTransition(.numericText())
            Spacer()
            if let index = SearchController.shared.statusBarText {
                Text(index)
                    .transition(.opacity)
            }
            if let free = freeSpace {
                Text("\(free) free")
                    .contentTransition(.numericText())
            }
            Text("\(model.graph.count) panes")
                .contentTransition(.numericText(value: Double(model.graph.count)))
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .animation(ArborMotion.micro, value: model.graph.count)
        .background { statusBarBackground }
    }

    @ViewBuilder
    private var statusBarBackground: some View {
        if chrome.isFullScreen {
            FrostedChromeGround()
        } else if #available(macOS 26, *) {
            Rectangle().fill(.ultraThinMaterial)
        } else {
            Rectangle().fill(.bar)
        }
    }

    private var selectionText: String {
        guard let p = model.active else { return "No pane" }
        let n = p.selection.count
        if n == 0 { return "\(p.visibleItems.count) items" }
        let bytes = p.selectedItems.compactMap { $0.size ?? p.folderSizes[$0.url] }.reduce(0, +)
        let size = bytes > 0 ? ", \(Formatters.size(bytes))" : ""
        return n == 1 ? "1 item selected\(size)" : "\(n) items selected\(size)"
    }

    private var freeSpace: String? {
        guard let url = model.active?.url, let bytes = FreeSpace.shared.bytes(at: url) else { return nil }
        return Formatters.size(bytes)
    }
}

/// Free space on the volume of a folder, read off the main thread.
/// `volumeAvailableCapacityForImportantUsage` can take tens of milliseconds (the system
/// works out purgeable space), and the status bar re-renders on every selection change.
/// Each render returns the last known value and refreshes it in the background when it's
/// more than a second old.
@MainActor @Observable
final class FreeSpace {
    static let shared = FreeSpace()

    /// Finished reads; a nil value means the volume didn't report free space.
    private var bytesByFolder: [String: Int64?] = [:]
    /// Last value read for any folder, shown while a newly active folder's first read runs
    /// (panes are nearly always on the same volume, so the number doesn't flicker).
    private var latest: Int64?
    @ObservationIgnored private var lastRead: [String: Date] = [:]
    @ObservationIgnored private var reading: Set<String> = []

    private init() {}

    func bytes(at url: URL) -> Int64? {
        let key = url.path
        refreshIfStale(key: key)
        return bytesByFolder[key] ?? latest
    }

    private func refreshIfStale(key: String) {
        guard !reading.contains(key) else { return }
        if let last = lastRead[key], Date().timeIntervalSince(last) < 1 { return }
        reading.insert(key)
        lastRead[key] = Date()
        Task {
            let bytes = await Task.detached(priority: .utility) {
                // A fresh URL: URL objects cache resource values, and this one must be current.
                (try? URL(fileURLWithPath: key).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                    .volumeAvailableCapacityForImportantUsage
            }.value
            reading.remove(key)
            // One entry per folder visited; start over now and then in very long sessions.
            if bytesByFolder.count > 500 { bytesByFolder.removeAll(); lastRead = [key: Date()] }
            if bytesByFolder[key] != .some(bytes) { bytesByFolder[key] = .some(bytes) }
            if let bytes, latest != bytes { latest = bytes }
        }
    }
}
