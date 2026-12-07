import CoreServices
import Foundation

/// FSEvents wrapper. Events are coalesced by the stream `latency`.
///
/// Note: FSEvents reports real paths (`/private/var/...`), so pass resolved paths for roots under symlinks.
public final class FileWatcher: @unchecked Sendable {
    private final class Box {
        let deliver: @Sendable ([(path: String, flags: UInt32)]) -> Void
        init(_ d: @escaping @Sendable ([(path: String, flags: UInt32)]) -> Void) { deliver = d }
    }

    private static let sharedQueue = DispatchQueue(label: "arbor.filewatcher", qos: .utility)

    private let paths: [String]
    private let latency: TimeInterval
    private let box: Box
    private let lock = NSLock()
    private let fileEvents: Bool
    private var stream: FSEventStreamRef?

    private init(paths: [URL], latency: TimeInterval, fileEvents: Bool = true,
                 deliverTo deliver: @escaping @Sendable ([(path: String, flags: UInt32)]) -> Void) {
        self.paths = paths.map { $0.canonicalFileURL.path }
        self.latency = latency
        self.fileEvents = fileEvents
        self.box = Box(deliver)
    }

    /// Directory-level stream: `handler` receives the paths of directories whose direct contents
    /// changed anywhere under `paths` (canonical paths, no trailing slash). Far fewer events than
    /// file-level streams, since the system coalesces them per directory.
    public convenience init(directoriesUnder paths: [URL], latency: TimeInterval = 1, handler: @escaping @Sendable ([String]) -> Void) {
        self.init(paths: paths, latency: latency, fileEvents: false, deliverTo: { events in
            let dirs = events.map { $0.path.count > 1 && $0.path.hasSuffix("/") ? String($0.path.dropLast()) : $0.path }
            if !dirs.isEmpty { handler(dirs) }
        })
    }

    /// `handler` receives the set of directories whose contents changed (parents of changed items;
    /// the directory itself when the system asks for a subtree rescan). Called on a background queue.
    public convenience init(paths: [URL], latency: TimeInterval = 0.3, handler: @escaping @Sendable (Set<URL>) -> Void) {
        self.init(paths: paths, latency: latency, deliverTo: { events in
            var dirs = Set<URL>()
            for e in events {
                let url = URL(fileURLWithPath: e.path)
                if e.flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 {
                    dirs.insert(url)
                } else {
                    dirs.insert(url.deletingLastPathComponent())
                }
            }
            if !dirs.isEmpty { handler(dirs) }
        })
    }

    /// `itemHandler` receives the set of changed file/folder URLs themselves.
    public convenience init(paths: [URL], latency: TimeInterval = 0.3, itemHandler: @escaping @Sendable (Set<URL>) -> Void) {
        self.init(paths: paths, latency: latency, deliverTo: { events in
            let urls = Set(events.map { URL(fileURLWithPath: $0.path) })
            if !urls.isEmpty { itemHandler(urls) }
        })
    }

    deinit { stop() }

    /// Starts the stream. Returns false if it could not be created. Calling twice is a no-op.
    @discardableResult
    public func start() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if stream != nil { return true }
        var ctx = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(box).toOpaque(), retain: nil,
            release: { info in if let info { Unmanaged<Box>.fromOpaque(info).release() } },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let cfPaths = unsafeBitCast(eventPaths, to: CFArray.self)
            guard let list = cfPaths as? [String] else { return }
            var events: [(path: String, flags: UInt32)] = []
            events.reserveCapacity(count)
            for i in 0..<min(count, list.count) { events.append((list[i], eventFlags[i])) }
            box.deliver(events)
        }
        var flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        if fileEvents { flags |= UInt32(kFSEventStreamCreateFlagFileEvents) }
        guard let s = FSEventStreamCreate(
            nil, callback, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags
        ) else {
            Unmanaged.passUnretained(box).release()
            return false
        }
        FSEventStreamSetDispatchQueue(s, Self.sharedQueue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            return false
        }
        stream = s
        return true
    }

    public func stop() {
        lock.lock(); defer { lock.unlock() }
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }
}
