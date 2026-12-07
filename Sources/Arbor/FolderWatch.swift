import Dispatch
import Foundation

/// Watches one folder for changes to its direct contents (files added, removed,
/// renamed) using a kqueue-backed dispatch source on an `O_EVTONLY` descriptor.
/// Bursts of events are coalesced: `onChange` fires once, `debounce` after the last event.
///
/// The descriptor is closed when the watcher is deallocated or `stop()` is called.
final class FolderWatcher: @unchecked Sendable {
    // All mutable state below is only touched on `queue` (or in init/deinit).
    private static let sharedQueue = DispatchQueue(label: "arbor.folder-watch", qos: .utility)
    private let path: String
    private let debounce: DispatchTimeInterval
    private let onChange: @Sendable () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var stopped = false

    init(url: URL, debounce: DispatchTimeInterval = .milliseconds(150), onChange: @escaping @Sendable () -> Void) {
        self.path = url.path
        self.debounce = debounce
        self.onChange = onChange
        Self.sharedQueue.async { [weak self] in self?.start() }
    }

    deinit {
        pending?.cancel()
        source?.cancel()
    }

    func stop() {
        Self.sharedQueue.async { [weak self] in
            guard let self else { return }
            stopped = true
            pending?.cancel()
            source?.cancel()
            source = nil
        }
    }

    private func start() {
        guard !stopped else { return }
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .link, .extend, .attrib],
            queue: Self.sharedQueue
        )
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            handle(src.data)
        }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }

    private func handle(_ event: DispatchSource.FileSystemEvent) {
        if event.contains(.delete) || event.contains(.rename) {
            // The folder itself moved or vanished: the descriptor now tracks the
            // old inode. Re-open the path (fails quietly if it's gone).
            source?.cancel()
            source = nil
            start()
        }
        pending?.cancel()
        let callback = onChange
        let work = DispatchWorkItem { callback() }
        pending = work
        Self.sharedQueue.asyncAfter(deadline: .now() + debounce, execute: work)
    }
}
