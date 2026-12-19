import AppKit
import ArborCore
import Darwin
import Foundation
import Observation
import Synchronization

// MARK: - Model

enum TransferKind: Sendable {
    case copy, move

    var verb: String { self == .copy ? "Copying" : "Moving" }
}

enum TransferRecordMode: Sendable {
    case standard, duplicate, none
}

/// One source → destination pair. `replace` means the existing item at
/// `destination` is moved to the Trash first (the user chose "Replace").
struct TransferJob: Sendable {
    let source: URL
    let destination: URL
    var replace = false
}

/// Thread-safe cancellation flag shared between the UI and a worker.
final class CancelFlag: Sendable {
    private let value = Atomic<Bool>(false)
    var isCancelled: Bool { value.load(ordering: .relaxed) }
    func cancel() { value.store(true, ordering: .relaxed) }
}

/// Progress snapshot sent from a worker to the main actor.
struct TransferProgress: Sendable {
    var totalBytes: Int64 = 0
    var doneBytes: Int64 = 0
    var doneItems = 0
    var currentName = ""
}

@MainActor @Observable
final class Transfer: Identifiable {
    enum Status: Equatable {
        case running, finished, cancelled
        case failed(String)
    }

    let id = UUID()
    let title: String
    let totalItems: Int
    /// `false` for work with no byte count (e.g. compressing): show an indeterminate bar.
    let measurable: Bool
    let started = Date()
    let cancelFlag = CancelFlag()

    var progress = TransferProgress()
    var status: Status = .running
    var finishedAt: Date?

    init(title: String, totalItems: Int, measurable: Bool = true) {
        self.title = title
        self.totalItems = totalItems
        self.measurable = measurable
    }

    var fraction: Double? {
        guard measurable else { return nil }
        if progress.totalBytes > 0 { return min(1, Double(progress.doneBytes) / Double(progress.totalBytes)) }
        return totalItems > 0 ? Double(progress.doneItems) / Double(totalItems) : nil
    }

    var bytesPerSecond: Double {
        let t = (finishedAt ?? Date()).timeIntervalSince(started)
        return t > 0.2 ? Double(progress.doneBytes) / t : 0
    }

    var isDone: Bool { status != .running }

    func cancel() { cancelFlag.cancel() }
}

/// All running and recently finished file operations. Shared by every window.
@MainActor @Observable
final class TransferManager {
    static let shared = TransferManager()

    private(set) var transfers: [Transfer] = []

    func clearFinished() { transfers.removeAll { $0.isDone } }
    func remove(_ t: Transfer) { transfers.removeAll { $0.id == t.id } }

    /// Runs copy/move jobs off the main thread with progress. Conflicts must already be resolved.
    @discardableResult
    func run(_ jobs: [TransferJob], kind: TransferKind, title: String? = nil,
             recordAs: TransferRecordMode = .standard) -> Transfer? {
        guard !jobs.isEmpty else { return nil }
        let name = jobs.count == 1 ? "“\(jobs[0].source.lastPathComponent)”" : "\(jobs.count) items"
        let dest = jobs[0].destination.deletingLastPathComponent().lastPathComponent
        let t = Transfer(title: title ?? "\(kind.verb) \(name) to “\(dest)”", totalItems: jobs.count)
        transfers.append(t)
        let flag = t.cancelFlag
        Task.detached(priority: .userInitiated) {
            let sink = ProgressSink { p in Task { @MainActor in t.progress = p } }
            let result = FileTransferEngine.execute(jobs, kind: kind, flag: flag, sink: sink)
            await MainActor.run {
                t.progress = sink.last
                let recorded = self.recordTransfer(result.succeeded, kind: kind, mode: recordAs)
                self.complete(t, errors: result.errors, handedOffToTrail: recorded && result.errors.isEmpty && !t.cancelFlag.isCancelled)
            }
        }
        return t
    }

    /// Runs arbitrary background work (e.g. compressing) as an indeterminate transfer.
    @discardableResult
    func runTask(title: String, onSuccess: (@MainActor () -> Void)? = nil,
                 work: @escaping @Sendable (CancelFlag) throws -> Void) -> Transfer {
        let t = Transfer(title: title, totalItems: 1, measurable: false)
        transfers.append(t)
        let flag = t.cancelFlag
        Task.detached(priority: .userInitiated) {
            var errors: [String] = []
            do { try work(flag) } catch { errors.append(error.localizedDescription) }
            await MainActor.run {
                let succeeded = errors.isEmpty && !t.cancelFlag.isCancelled
                if succeeded { onSuccess?() }
                self.complete(t, errors: errors, handedOffToTrail: succeeded && onSuccess != nil)
            }
        }
        return t
    }

    private func recordTransfer(_ succeeded: [FileMove], kind: TransferKind, mode: TransferRecordMode) -> Bool {
        guard !succeeded.isEmpty, mode != .none else { return false }
        switch (kind, mode) {
        case (.move, _):
            TrailManager.shared.record(.move(succeeded))
        case (.copy, .duplicate):
            TrailManager.shared.record(.duplicate(sources: succeeded.map(\.source), destinations: succeeded.map(\.destination)))
        case (.copy, .standard):
            TrailManager.shared.record(.copy(sources: succeeded.map(\.source), destinations: succeeded.map(\.destination)))
        case (_, .none):
            return false
        }
        return true
    }

    private func complete(_ t: Transfer, errors: [String], handedOffToTrail: Bool = false) {
        t.finishedAt = Date()
        if t.cancelFlag.isCancelled {
            t.status = .cancelled
        } else if let first = errors.first {
            t.status = .failed(errors.count == 1 ? first : "\(first) (+\(errors.count - 1) more)")
        } else {
            t.status = .finished
        }
        if handedOffToTrail, t.status == .finished {
            remove(t)
            return
        }
        // Successful operations fade out on their own; failures stay until dismissed.
        if t.status == .finished || t.status == .cancelled {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                self?.remove(t)
            }
        }
    }
}

/// Throttles progress reports to ~10 per second.
final class ProgressSink: @unchecked Sendable {
    private let lock = NSLock()
    private var lastSent: CFAbsoluteTime = 0
    private var _last = TransferProgress()
    private let send: @Sendable (TransferProgress) -> Void

    init(_ send: @escaping @Sendable (TransferProgress) -> Void) { self.send = send }

    var last: TransferProgress { lock.withLock { _last } }

    func report(_ p: TransferProgress, force: Bool = false) {
        let now = CFAbsoluteTimeGetCurrent()
        let shouldSend: Bool = lock.withLock {
            _last = p
            guard force || now - lastSent > 0.1 else { return false }
            lastSent = now
            return true
        }
        if shouldSend { send(p) }
    }
}

// MARK: - Engine

enum TransferError: LocalizedError {
    case posix(String, Int32)

    var errorDescription: String? {
        switch self {
        case let .posix(name, code): "Couldn't copy “\(name)”: \(String(cString: strerror(code)))"
        }
    }
}

/// Copying and moving, run on a background thread.
enum FileTransferEngine {
    struct Result: Sendable {
        var succeeded: [FileMove] = []
        var errors: [String] = []
    }

    /// Returns succeeded moves/copies and user-facing error messages (empty on success).
    static func execute(_ jobs: [TransferJob], kind: TransferKind, flag: CancelFlag, sink: ProgressSink) -> Result {
        let fm = FileManager.default
        var result = Result()
        var progress = TransferProgress()
        var copyJobs: [TransferJob] = []

        func makeRoom(_ job: TransferJob) throws -> URL? {
            if job.replace, exists(job.destination) {
                var trashed: NSURL?
                try fm.trashItem(at: job.destination, resultingItemURL: &trashed)
                return trashed as URL?
            }
            return nil
        }

        // Moves on the same volume are renames: instant, no byte progress needed.
        for job in jobs {
            if kind == .move, sameVolume(job.source, job.destination.deletingLastPathComponent()) {
                do {
                    let replaced = try makeRoom(job)
                    try fm.moveItem(at: job.source, to: job.destination)
                    result.succeeded.append(FileMove(source: job.source, destination: job.destination, replacedTrashURL: replaced))
                } catch {
                    result.errors.append(error.localizedDescription)
                }
                progress.doneItems += 1
                sink.report(progress)
            } else {
                copyJobs.append(job)
            }
        }
        guard !copyJobs.isEmpty else { sink.report(progress, force: true); return result }

        let sizes = copyJobs.map { size(of: $0.source, flag: flag) }
        progress.totalBytes = sizes.reduce(0, +)
        sink.report(progress, force: true)

        var base: Int64 = 0
        for (job, jobSize) in zip(copyJobs, sizes) {
            if flag.isCancelled { break }
            progress.currentName = job.source.lastPathComponent
            do {
                let replaced = try makeRoom(job)
                try copy(job.source, to: job.destination, flag: flag) { copiedInJob in
                    progress.doneBytes = base + min(copiedInJob, jobSize)
                    sink.report(progress)
                }
                if kind == .move, !flag.isCancelled {
                    try fm.removeItem(at: job.source)
                }
                if !flag.isCancelled {
                    result.succeeded.append(FileMove(source: job.source, destination: job.destination, replacedTrashURL: replaced))
                }
            } catch {
                if flag.isCancelled {
                    try? fm.removeItem(at: job.destination) // drop the partial copy
                    break
                }
                result.errors.append(error.localizedDescription)
            }
            base += jobSize
            progress.doneBytes = base
            progress.doneItems += 1
            sink.report(progress)
        }
        sink.report(progress, force: true)
        return result
    }

    /// Recursive copy via `copyfile(3)`: clones on APFS, keeps metadata/xattrs,
    /// copies symlinks as links, and reports byte progress for real data copies.
    static func copy(_ src: URL, to dst: URL, flag: CancelFlag, progress: (Int64) -> Void) throws {
        try withoutActuallyEscaping(progress) { progress in
            let ctx = CopyContext(flag: flag, progress: progress)
            let state = copyfile_state_alloc()
            defer { copyfile_state_free(state) }
            let callback: copyfile_callback_t = { what, stage, state, src, _, raw in
                guard let raw else { return COPYFILE_CONTINUE }
                let c = Unmanaged<CopyContext>.fromOpaque(raw).takeUnretainedValue()
                if c.flag.isCancelled { return COPYFILE_QUIT }
                // A recursive copy that skips an item it can't read or write still returns 0,
                // so a move would delete a source that wasn't fully copied. Note the first such
                // error and keep going, so the rest still copies; `copy` throws once copyfile
                // returns. Not counted: extended attributes (some volumes can't store them) and
                // sockets and FIFOs, which can't be copied at all and were always left behind.
                if stage == COPYFILE_ERR, what != COPYFILE_COPY_XATTR, c.failure == 0 {
                    let code = errno
                    if !(src.map(FileTransferEngine.isSocketOrFIFO) ?? false) { c.failure = code == 0 ? EIO : code }
                }
                if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                    var copied: off_t = 0
                    copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                    c.current = Int64(copied)
                    c.progress(c.finished + c.current)
                } else if what == COPYFILE_RECURSE_FILE, stage == COPYFILE_FINISH {
                    c.finished += c.current
                    c.current = 0
                }
                return COPYFILE_CONTINUE
            }
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
            let unmanaged = Unmanaged.passRetained(ctx)
            defer { unmanaged.release() }
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), unmanaged.toOpaque())
            let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_NOFOLLOW_SRC)
            if copyfile(src.path, dst.path, state, flags) != 0 {
                let code = errno
                if flag.isCancelled { throw CancellationError() }
                throw TransferError.posix(src.lastPathComponent, code)
            }
            if ctx.failure != 0 { throw TransferError.posix(src.lastPathComponent, ctx.failure) }
        }
    }

    private static func isSocketOrFIFO(_ path: UnsafePointer<CChar>) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        let type = st.st_mode & S_IFMT
        return type == S_IFSOCK || type == S_IFIFO
    }

    private final class CopyContext {
        let flag: CancelFlag
        let progress: (Int64) -> Void
        var finished: Int64 = 0
        var current: Int64 = 0
        /// errno of the first item copyfile reported as failed, or 0.
        var failure: Int32 = 0
        init(flag: CancelFlag, progress: @escaping (Int64) -> Void) {
            self.flag = flag
            self.progress = progress
        }
    }

    /// Total byte size of a file or folder tree (symlinks not followed).
    static func size(of url: URL, flag: CancelFlag) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return 0 }
        if v.isSymbolicLink == true || v.isDirectory != true { return Int64(v.fileSize ?? 0) }
        return FolderSizer.size(of: url, isCancelled: { flag.isCancelled }) ?? 0
    }

    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let ka = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let kb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let ka, let kb else { return false }
        return ka.isEqual(kb)
    }

    /// True if something (including a dangling symlink) exists at `url`.
    static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }
}

// MARK: - Naming

enum FileNaming {
    /// "name 2.ext", "name 3.ext", … (Finder's "Keep Both").
    /// `taken` lets a batch avoid names it is about to create.
    static func keepBothURL(for url: URL, taken: Set<String> = []) -> URL {
        numbered(url, first: 2, taken: taken) { base, n in "\(base) \(n)" }
    }

    /// "name copy.ext", "name copy 2.ext", … (Finder's "Duplicate").
    static func duplicateURL(for url: URL, taken: Set<String> = []) -> URL {
        numbered(url, first: 1, taken: taken) { base, n in n == 1 ? "\(base) copy" : "\(base) copy \(n)" }
    }

    /// Picks the first unused URL in `folder` by trying `make(base, n)` for `n = first, first + 1, …`.
    static func uniqueURL(in folder: URL, base: String, ext: String, first: Int = 1,
                          taken: Set<String> = [], make: (String, Int) -> String) -> URL {
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        var n = first
        while true {
            let candidate = folder.appendingPathComponent(make(base, n) + suffix)
            if !taken.contains(candidate.path), !FileTransferEngine.exists(candidate) { return candidate }
            n += 1
        }
    }

    private static func numbered(_ url: URL, first: Int, taken: Set<String>, make: (String, Int) -> String) -> URL {
        let folder = url.deletingLastPathComponent()
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map {
            ($0.isDirectory ?? false) && !($0.isPackage ?? false)
        } ?? false
        let ext = isDir ? "" : url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        return uniqueURL(in: folder, base: base, ext: ext, first: first, taken: taken, make: make)
    }
}

// MARK: - Conflicts & drop planning

@MainActor
enum Transfers {
    /// Copies or moves `sources` into `folder`, Finder-style:
    /// same volume → move, other volume → copy; ⌥ forces copy, ⌘ forces move.
    /// Name conflicts are asked about; nothing is overwritten silently.
    static func drop(_ sources: [URL], into folder: URL, modifiers: NSEvent.ModifierFlags) {
        let folder = folder.standardizedFileURL
        var copies: [TransferJob] = [], moves: [TransferJob] = []
        var plan: [(URL, TransferKind)] = []
        for src in sources.map(\.standardizedFileURL) {
            guard isValid(src, into: folder) else { continue }
            let kind = operation(for: src, into: folder, modifiers: modifiers)
            // Moving into the folder it's already in does nothing (Finder ignores it).
            if kind == .move, src.deletingLastPathComponent().standardizedFileURL.path == folder.path { continue }
            plan.append((src, kind))
        }
        guard let resolved = resolveConflicts(plan.map { ($0.0, folder.appendingPathComponent($0.0.lastPathComponent), $0.1) })
        else { return }
        for (job, kind) in resolved {
            if kind == .copy { copies.append(job) } else { moves.append(job) }
        }
        TransferManager.shared.run(moves, kind: .move)
        TransferManager.shared.run(copies, kind: .copy)
    }

    /// The operation a drop would perform (also used for the drag cursor badge).
    static func operation(for src: URL, into folder: URL, modifiers: NSEvent.ModifierFlags) -> TransferKind {
        if modifiers.contains(.option) { return .copy }
        if modifiers.contains(.command) { return .move }
        return FileTransferEngine.sameVolume(src, folder) ? .move : .copy
    }

    /// Rejects dropping a folder into itself or one of its descendants.
    static func isValid(_ src: URL, into folder: URL) -> Bool {
        let s = src.standardizedFileURL.path, f = folder.standardizedFileURL.path
        return f != s && !f.hasPrefix(s.hasSuffix("/") ? s : s + "/")
    }

    enum Choice { case keepBoth, replace, skip }

    /// Asks the user about each destination that already exists.
    /// Returns nil if the user stopped the whole operation.
    static func resolveConflicts(_ planned: [(source: URL, destination: URL, kind: TransferKind)])
        -> [(TransferJob, TransferKind)]? {
        var out: [(TransferJob, TransferKind)] = []
        var taken = Set<String>()
        var applyAll: Choice?
        let conflictCount = planned.filter { FileTransferEngine.exists($0.destination) }.count
        var remaining = conflictCount
        for item in planned {
            var job = TransferJob(source: item.source, destination: item.destination)
            let conflict = FileTransferEngine.exists(item.destination) || taken.contains(item.destination.path)
            if conflict {
                let choice: Choice
                if let applyAll {
                    choice = applyAll
                } else {
                    guard let (c, all) = ask(item.source, item.destination, kind: item.kind, more: remaining > 1) else { return nil }
                    choice = c
                    if all { applyAll = c }
                }
                remaining -= 1
                switch choice {
                case .skip: continue
                case .replace:
                    // Replacing an item with itself would destroy it.
                    if item.source.standardizedFileURL.path == item.destination.standardizedFileURL.path { continue }
                    job.replace = true
                case .keepBoth:
                    job = TransferJob(source: item.source, destination: FileNaming.keepBothURL(for: item.destination, taken: taken))
                }
            }
            taken.insert(job.destination.path)
            out.append((job, item.kind))
        }
        return out
    }

    private static func ask(_ src: URL, _ dst: URL, kind: TransferKind, more: Bool) -> (Choice, Bool)? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "An item named “\(dst.lastPathComponent)” already exists in “\(dst.deletingLastPathComponent().lastPathComponent)”."
        alert.informativeText = "Do you want to replace it with the one you’re \(kind == .copy ? "copying" : "moving")?"
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Stop")
        alert.buttons[3].keyEquivalent = "\u{1b}"
        if more {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Apply to all"
        }
        let r = alert.runModal()
        let all = alert.suppressionButton?.state == .on
        switch r {
        case .alertFirstButtonReturn: return (.keepBoth, all)
        case .alertSecondButtonReturn: return (.replace, all)
        case .alertThirdButtonReturn: return (.skip, all)
        default: return nil
        }
    }
}
