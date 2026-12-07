import ArborCore
import Foundation

/// Folder sizes are measured only for folders and packages inside open panes, one at a time
/// per pane, off the main thread. Results go into a cache shared by all panes, so reopening a
/// folder or showing it in a second pane doesn't walk it again. Each pane runs a
/// directory-level FSEvents stream over its folder; a change anywhere inside marks the
/// affected sizes stale, and they are measured again once a cool-down passes that grows with
/// how long their last walk took (see `FolderSizeCache.dueDate`).
///
/// The cache is saved to disk (a couple of seconds after the last change, and on quit), so
/// sizes show at once after a relaunch. Saved sizes count as stale and are checked again in
/// the background, so they update quietly instead of loading in front of you.
@MainActor enum FolderSizeStore {
    static var cache = load()

    nonisolated private static let maxSaved = 20_000
    private static var pendingSave: Task<Void, Never>?

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Arbor", isDirectory: true)
        return dir.appendingPathComponent("folder-sizes.json")
    }

    private static func load() -> FolderSizeCache {
        guard let data = try? Data(contentsOf: fileURL),
              var saved = try? JSONDecoder().decode(FolderSizeCache.self, from: data) else { return FolderSizeCache() }
        saved.markAllChanged()
        return saved
    }

    /// Stores a measurement and saves the cache within a few seconds. Only measurements are
    /// saved: staleness isn't, since everything loaded from disk counts as stale anyway.
    static func record(_ bytes: Int64, for folder: URL, measuredAt: Date, duration: TimeInterval) {
        cache.store(bytes, for: folder, measuredAt: measuredAt, duration: duration)
        guard pendingSave == nil else { return }
        pendingSave = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            pendingSave = nil
            let snapshot = cache
            let url = fileURL
            Task.detached(priority: .utility) { write(encode(snapshot), to: url) }
        }
    }

    /// Writes any pending measurements synchronously (on quit, when a background write may not get to run).
    static func saveNow() {
        guard let task = pendingSave else { return }
        task.cancel()
        pendingSave = nil
        write(encode(cache), to: fileURL)
    }

    nonisolated private static func encode(_ snapshot: FolderSizeCache) -> Data? {
        var copy = snapshot
        copy.prune(keeping: maxSaved)
        return try? JSONEncoder().encode(copy)
    }

    nonisolated private static func write(_ data: Data?, to url: URL) {
        guard let data else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// The pane's measuring task. Cancelled when the pane retargets, or when the pane is released
/// (this box is released with it), which stops a walk in progress.
final class SizeJob: @unchecked Sendable {
    // Only touched on the main actor.
    var task: Task<Void, Never>?
    var generation = 0
    var isWaiting = false
    /// Measuring is held back until the Full Disk Access decision (see AccessGate).
    var waitingForAccess = false

    func cancel() {
        task?.cancel()
        task = nil
        generation += 1
        isWaiting = false
    }

    deinit { task?.cancel() }
}

extension PaneState {
    private enum SizingStep {
        case measure(URL)
        case wait(TimeInterval)
    }

    /// Folders and packages whose size this pane shows, visible rows first, deduplicated.
    /// Symlinks are left out: their target is measured where it lives.
    private var foldersToSize: [URL] {
        let skipped = Self.protectedPaths(outside: url)
        var seen: Set<URL> = []
        var result: [URL] = []
        func consider(_ item: FileItem) {
            guard item.isDirectory, !item.isSymlink, seen.insert(item.url).inserted else { return }
            if skipped.isEmpty || !Self.isInside(item.url.standardizedFileURL.path, skipped) {
                result.append(item.url)
            }
        }
        visibleItems.forEach(consider)
        items.forEach(consider)
        return result
    }

    /// Without Full Disk Access, reading Desktop, Documents, Music and the other protected
    /// folders makes macOS ask for each one. Measuring must not cause those prompts, so it
    /// leaves them out, except the protected folder this pane is already in (the user opened it).
    static func protectedPaths(outside root: URL) -> Set<String> {
        guard !AccessGate.shared.granted else { return [] }
        let rootPath = root.standardizedFileURL.path
        return Set(FullDiskAccess.protectedPaths.filter { !isInside(rootPath, [$0]) })
    }

    private static func isInside(_ path: String, _ folders: Set<String>) -> Bool {
        folders.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Stops measuring and watching, e.g. before the volume is ejected.
    func stopFolderSizes() {
        sizeJob.cancel()
        sizeWatcher?.stop()
        sizeWatcher = nil
    }

    func watchFolderSizes() {
        sizeWatcher?.stop()
        let root = url
        let canonical = url.canonicalFileURL.path
        let watcher = FileWatcher(directoriesUnder: [root]) { [weak self] dirs in
            Task { @MainActor in self?.contentsChanged(dirs, root: root, canonicalRoot: canonical) }
        }
        watcher.start()
        sizeWatcher = watcher
    }

    private func contentsChanged(_ dirs: [String], root: URL, canonicalRoot: String) {
        guard root == url else { return }
        for dir in dirs {
            if let changed = FolderSizer.relocate(dir, from: canonicalRoot, to: root) {
                FolderSizeStore.cache.invalidate(changed)
            }
        }
        refreshFolderSizes()
    }

    /// Shows cached sizes for this pane's folders and measures the ones that are missing or stale.
    func refreshFolderSizes() {
        // Nothing reads the disk behind the Full Disk Access sheet: the walk would set off
        // the very prompts the sheet is there to avoid.
        guard AccessGate.shared.isOpen else {
            if !sizeJob.waitingForAccess {
                sizeJob.waitingForAccess = true
                AccessGate.shared.whenOpen { [weak self] in
                    self?.sizeJob.waitingForAccess = false
                    self?.refreshFolderSizes()
                }
            }
            return
        }
        let cache = FolderSizeStore.cache
        var known: [URL: Int64] = [:]
        for folder in foldersToSize {
            if let entry = cache.entry(for: folder) { known[folder] = entry.bytes }
        }
        if known != folderSizes { setFolderSizes(known) }

        // A task waiting out a cool-down may have new work due sooner: restart it.
        if sizeJob.task != nil, sizeJob.isWaiting { sizeJob.cancel() }
        guard sizeJob.task == nil else { return }
        let generation = sizeJob.generation
        let root = url
        let skipped = Self.protectedPaths(outside: root)
        sizeJob.task = Task { [weak self] in
            while !Task.isCancelled {
                guard let step = self?.nextSizingStep() else { break }
                switch step {
                case .wait(let seconds):
                    if let job = self?.sizeJob, job.generation == generation { job.isWaiting = true }
                    try? await Task.sleep(for: .seconds(seconds))
                    if let job = self?.sizeJob, job.generation == generation { job.isWaiting = false }
                case .measure(let folder):
                    let started = Date()
                    let walk = Task.detached(priority: .utility) { FolderSizer.size(of: folder, skipping: skipped) }
                    let bytes = await withTaskCancellationHandler { await walk.value } onCancel: { walk.cancel() }
                    guard let bytes, !Task.isCancelled else { break }
                    FolderSizeStore.record(bytes, for: folder, measuredAt: started, duration: Date().timeIntervalSince(started))
                    guard let pane = self, pane.url == root else { break }
                    if pane.folderSizes[folder] != bytes {
                        var sizes = pane.folderSizes
                        sizes[folder] = bytes
                        pane.setFolderSizes(sizes)
                    }
                }
            }
            if let self, self.sizeJob.generation == generation { self.sizeJob.task = nil }
        }
    }

    private func setFolderSizes(_ sizes: [URL: Int64]) {
        folderSizes = sizes
        if sort.key == .size { recompute() }
    }

    /// The next folder to measure, or how long until a stale one is due; nil when all are current.
    private func nextSizingStep() -> SizingStep? {
        let cache = FolderSizeStore.cache
        let now = Date()
        var soonest: Date?
        for folder in foldersToSize {
            guard let due = cache.dueDate(for: folder) else { continue }
            if due <= now { return .measure(folder) }
            soonest = min(soonest ?? due, due)
        }
        return soonest.map { .wait($0.timeIntervalSince(now)) }
    }
}
