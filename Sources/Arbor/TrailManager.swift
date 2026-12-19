import AppKit
import ArborCore
import Foundation
import Observation

/// Manages the Trail of file operations, floating Undo toast lifecycle, and safe undo/redo execution.
@MainActor @Observable
final class TrailManager {
    static let shared = TrailManager()

    private(set) var history = TrailHistory()
    private(set) var activeToast: TrailEntry?
    private(set) var toastJustUndone = false
    private(set) var busyEntryID: UUID?
    var isPopoverPresented = false

    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var isHoveringToast = false
    @ObservationIgnored private var popoverDismissTask: Task<Void, Never>?
    @ObservationIgnored private var isHoveringPopover = false

    private init() {}

    var entries: [TrailEntry] { history.entries }
    var latestUndoable: TrailEntry? { history.latestUndoable }
    var latestRedoable: TrailEntry? { history.latestRedoable }

    // MARK: - Recording

    @discardableResult
    func record(_ payload: OperationPayload) -> TrailEntry {
        let entry = history.record(payload)
        showToast(for: entry)
        if isPopoverPresented, !isHoveringPopover {
            schedulePopoverDismiss(after: 4.5)
        }
        return entry
    }

    func clearHistory() {
        history.clear()
        dismissToast()
        dismissPopover()
    }

    func dismissToast() {
        dismissTask?.cancel()
        dismissTask = nil
        activeToast = nil
        toastJustUndone = false
    }

    func setToastHovering(_ hovering: Bool) {
        isHoveringToast = hovering
        if hovering {
            dismissTask?.cancel()
            dismissTask = nil
        } else if activeToast != nil {
            scheduleDismiss(after: toastJustUndone ? 1.0 : 2.5)
        }
    }

    // MARK: - Trail Card Auto-Hide Lifecycle

    func togglePopover() {
        if isPopoverPresented {
            dismissPopover()
        } else {
            presentPopover(autoHideAfter: 5.0)
        }
    }

    func presentPopover(autoHideAfter seconds: Double = 4.5) {
        isPopoverPresented = true
        if !isHoveringPopover {
            schedulePopoverDismiss(after: seconds)
        }
    }

    func dismissPopover() {
        popoverDismissTask?.cancel()
        popoverDismissTask = nil
        isPopoverPresented = false
    }

    func setPopoverHovering(_ hovering: Bool) {
        isHoveringPopover = hovering
        if hovering {
            popoverDismissTask?.cancel()
            popoverDismissTask = nil
        } else if isPopoverPresented {
            schedulePopoverDismiss(after: 2.5)
        }
    }

    private func schedulePopoverDismiss(after seconds: Double) {
        popoverDismissTask?.cancel()
        popoverDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, !self.isHoveringPopover else { return }
            self.isPopoverPresented = false
        }
    }

    private func showToast(for entry: TrailEntry) {
        toastJustUndone = false
        activeToast = entry
        if !isHoveringToast {
            scheduleDismiss(after: 6.0)
        }
    }

    private func scheduleDismiss(after seconds: Double) {
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, !self.isHoveringToast else { return }
            self.activeToast = nil
            self.toastJustUndone = false
        }
    }

    // MARK: - Undo / Redo

    func undoLatest() {
        guard let entry = latestUndoable else { return }
        undo(entry)
    }

    func redoLatest() {
        guard let entry = latestRedoable else { return }
        redo(entry)
    }

    func undo(_ entry: TrailEntry) {
        guard entry.canUndo, busyEntryID == nil else { return }
        busyEntryID = entry.id
        let payload = entry.payload
        Task.detached(priority: .userInitiated) {
            let errors = TrailExecutor.undo(payload)
            await MainActor.run {
                self.busyEntryID = nil
                if let first = errors.first {
                    let message = errors.count == 1 ? first : "\(first) (+\(errors.count - 1) more)"
                    FileOps.present(TrailError.operationFailed(message))
                } else {
                    self.history.markUndone(entry.id)
                    if self.activeToast?.id == entry.id {
                        self.toastJustUndone = true
                        self.scheduleDismiss(after: 1.2)
                    }
                    if self.isPopoverPresented, !self.isHoveringPopover {
                        self.schedulePopoverDismiss(after: 3.5)
                    }
                }
            }
        }
    }

    func redo(_ entry: TrailEntry) {
        guard entry.canRedo, busyEntryID == nil else { return }
        busyEntryID = entry.id
        let payload = entry.payload
        Task.detached(priority: .userInitiated) {
            let (updatedPayload, errors) = TrailExecutor.redo(payload)
            await MainActor.run {
                self.busyEntryID = nil
                if let first = errors.first {
                    let message = errors.count == 1 ? first : "\(first) (+\(errors.count - 1) more)"
                    FileOps.present(TrailError.operationFailed(message))
                } else {
                    self.history.markRedone(entry.id, updatedPayload: updatedPayload)
                    if self.isPopoverPresented, !self.isHoveringPopover {
                        self.schedulePopoverDismiss(after: 3.5)
                    }
                }
            }
        }
    }
}

// MARK: - Errors

enum TrailError: LocalizedError {
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case let .operationFailed(msg): msg
        }
    }
}

// MARK: - File-system execution

/// Performs reverse (undo) and forward (redo) file operations off the main thread.
/// Never permanently deletes user files: created items are moved to Trash instead.
enum TrailExecutor {
    static func undo(_ payload: OperationPayload) -> [String] {
        let fm = FileManager.default
        var errors: [String] = []

        switch payload {
        case let .move(pairs):
            for pair in pairs.reversed() {
                if let err = moveBack(from: pair.destination, to: pair.source, fm: fm) {
                    errors.append(err)
                    continue
                }
                if let replaced = pair.replacedTrashURL, FileTransferEngine.exists(replaced),
                   !FileTransferEngine.exists(pair.destination) {
                    try? fm.moveItem(at: replaced, to: pair.destination)
                }
            }

        case let .copy(_, destinations),
             let .duplicate(_, destinations),
             let .alias(_, destinations):
            for url in destinations.reversed() {
                guard FileTransferEngine.exists(url) else { continue }
                do {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                } catch {
                    errors.append(error.localizedDescription)
                }
            }

        case let .rename(from, to):
            if let err = moveBack(from: to, to: from, fm: fm) {
                errors.append(err)
            }

        case let .trash(pairs):
            for pair in pairs.reversed() {
                if let err = moveBack(from: pair.destination, to: pair.source, fm: fm) {
                    errors.append(err)
                }
            }

        case let .newFolder(url):
            if FileTransferEngine.exists(url) {
                do {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                } catch {
                    errors.append(error.localizedDescription)
                }
            }

        case let .newFolderWithSelection(folder, moved):
            for pair in moved.reversed() {
                if let err = moveBack(from: pair.destination, to: pair.source, fm: fm) {
                    errors.append(err)
                }
            }
            if errors.isEmpty, FileTransferEngine.exists(folder) {
                let contents = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
                do {
                    if contents.isEmpty {
                        try fm.removeItem(at: folder)
                    } else {
                        try fm.trashItem(at: folder, resultingItemURL: nil)
                    }
                } catch {
                    errors.append(error.localizedDescription)
                }
            }

        case let .compress(_, archive):
            if FileTransferEngine.exists(archive) {
                do {
                    try fm.trashItem(at: archive, resultingItemURL: nil)
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
        }

        return errors
    }

    static func redo(_ payload: OperationPayload) -> (OperationPayload?, [String]) {
        let fm = FileManager.default
        var errors: [String] = []

        switch payload {
        case let .move(pairs):
            for pair in pairs {
                if let err = moveBack(from: pair.source, to: pair.destination, fm: fm) {
                    errors.append(err)
                }
            }
            return (nil, errors)

        case let .rename(from, to):
            if let err = moveBack(from: from, to: to, fm: fm) {
                errors.append(err)
            }
            return (nil, errors)

        case let .trash(pairs):
            var updated: [FileMove] = []
            for pair in pairs {
                guard FileTransferEngine.exists(pair.source) else {
                    errors.append("“\(pair.source.lastPathComponent)” could not be found.")
                    continue
                }
                do {
                    var resulting: NSURL?
                    try fm.trashItem(at: pair.source, resultingItemURL: &resulting)
                    let dest = (resulting as URL?) ?? pair.destination
                    updated.append(FileMove(source: pair.source, destination: dest))
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            return (updated.isEmpty ? nil : .trash(updated), errors)

        case let .newFolderWithSelection(folder, moved):
            do {
                if !FileTransferEngine.exists(folder) {
                    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                }
                for pair in moved {
                    if let err = moveBack(from: pair.source, to: pair.destination, fm: fm) {
                        errors.append(err)
                    }
                }
            } catch {
                errors.append(error.localizedDescription)
            }
            return (nil, errors)

        default:
            return (nil, [])
        }
    }

    /// Moves `current` back to `target`, supporting both same-volume rename and cross-volume copy+remove.
    private static func moveBack(from current: URL, to target: URL, fm: FileManager) -> String? {
        guard FileTransferEngine.exists(current) else {
            return "“\(current.lastPathComponent)” is no longer at its previous location."
        }
        guard !FileTransferEngine.exists(target) else {
            return "An item named “\(target.lastPathComponent)” already exists in “\(target.deletingLastPathComponent().lastPathComponent)”."
        }
        let parent = target.deletingLastPathComponent()
        guard FileTransferEngine.exists(parent) else {
            return "Folder “\(parent.lastPathComponent)” no longer exists."
        }
        do {
            if FileTransferEngine.sameVolume(current, parent) {
                try fm.moveItem(at: current, to: target)
            } else {
                let flag = CancelFlag()
                try FileTransferEngine.copy(current, to: target, flag: flag) { _ in }
                try fm.removeItem(at: current)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
