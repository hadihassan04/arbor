import AppKit
import ArborCore
import SwiftUI

/// Context menu for a row.
struct ItemMenu: View {
    let model: CanvasModel
    let pane: PaneState
    let item: FileItem
    let startRename: () -> Void

    /// Acts on the whole selection if the clicked row is part of it.
    private var targets: [URL] {
        pane.selection.contains(item.url) ? pane.selectedItems.map(\.url) : [item.url]
    }

    var body: some View {
        if item.isFolder {
            Button("Open as New Pane") { model.openFolder(item, from: pane.id, pin: true) }
            Button("Open Replacing Other Panes") { model.openFolder(item, from: pane.id, pin: false) }
            Button("Open as Root") { model.openRoot(item.url, replacing: false) }
        } else {
            Button("Open") { NSWorkspace.shared.open(item.url) }
            Button("Preview in Pane") { model.openPreview(item.url, from: pane.id) }
        }
        OpenWithMenu(targets: targets, item: item)
        Button("Quick Look") { QuickLook.show(targets, in: pane, model: model) }
        Divider()
        Button("Copy") { FileClipboard.copy(targets) }
        Button("Cut") { FileClipboard.cut(targets) }
        if item.isFolder, FileClipboard.canPaste {
            Button("Paste Into “\(item.name)”") { FileClipboard.paste(into: item.url) }
        }
        Divider()
        Button("New Folder with Selection (\(targets.count) \(targets.count == 1 ? "Item" : "Items"))") {
            if let folder = FileOps.newFolderWithSelection(targets, in: pane.url) {
                model.openNewFolder(folder, from: pane)
            }
        }
        Divider()
        Button("Rename") { startRename() }
        Button("Duplicate") { FileOps.duplicate(targets) }
        Button("Make Alias") { FileOps.makeAlias(targets) }
        Button(targets.count == 1 ? "Compress “\(item.name)”" : "Compress \(targets.count) Items") {
            FileOps.compress(targets)
        }
        Button("Move to Trash") { FileOps.trash(targets) { pane.reload() } }
        Divider()
        if item.isFolder {
            FavoriteToggle(url: item.url)
            Button("Open in Finder") { FileOps.openInFinder(item.url) }
        }
        Button("Show in Finder") { FileOps.reveal(targets) }
        Button("Copy Path") { FileOps.copyPaths(targets) }
    }
}

/// Context menu for empty space in a pane.
struct PaneMenu: View {
    let model: CanvasModel
    let pane: PaneState

    var body: some View {
        Button("New Folder") {
            if let folder = FileOps.newFolder(in: pane.url) { model.openNewFolder(folder, from: pane) }
        }
        Button(FileClipboard.isCut ? "Move Items Here" : "Paste") { FileClipboard.paste(into: pane.url) }
            .disabled(!FileClipboard.canPaste)
        Menu("Sort By") { SortMenuItems(pane: pane) }
        Button("Refresh") { pane.reload() }
        Divider()
        FavoriteToggle(url: pane.url)
        Divider()
        Button("Enclosing Folder") { model.goUp(pane.id) }
        Button("Open in Finder") { FileOps.openInFinder(pane.url) }
        Button("Show in Finder") { FileOps.reveal([pane.url]) }
        Button("Copy Path") { FileOps.copyPaths([pane.url]) }
        if model.isResized(pane.id) {
            Divider()
            Button("Reset Size") { model.resetSize(pane.id) }
        }
        Divider()
        Button("Close Pane") { model.close(pane.id) }
    }
}

/// "Add to Favorites" / "Remove from Favorites" for a folder (built-in favorites can't be removed).
struct FavoriteToggle: View {
    let url: URL
    private let store = SidebarStore.shared

    var body: some View {
        if let fav = store.favorites.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
            if fav.userAdded { Button("Remove from Favorites") { store.removeFavorite(url) } }
        } else {
            Button("Add to Favorites") { store.addFavorite(url) }
        }
    }
}

/// List/Icons and icon size for every pane (checkmarked items), in the View menu.
struct ViewModeMenuItems: View {
    @Bindable var prefs = ViewPrefs.shared

    var body: some View {
        Toggle("as List", isOn: mode(.list)).keyboardShortcut("1", modifiers: .command)
        Toggle("as Icons", isOn: mode(.icons)).keyboardShortcut("2", modifiers: .command)
        Picker("Icon Size", selection: Binding(
            get: { ThumbnailSizePreset.allCases.first { abs($0.rawValue - prefs.thumbnailSize) < 0.5 } },
            set: { if let p = $0 { prefs.thumbnailSize = p.rawValue } })) {
            ForEach(ThumbnailSizePreset.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
        .disabled(prefs.viewMode != .icons)
        Toggle("Large Icons in List", isOn: $prefs.largeListIcons)
            .disabled(prefs.viewMode != .list)
        Divider()
    }

    private func mode(_ m: PaneViewMode) -> Binding<Bool> {
        Binding(get: { prefs.viewMode == m }, set: { if $0 { prefs.viewMode = m } })
    }
}

/// Sort options for a folder pane: key, direction, and folders-first toggle.
struct SortMenuItems: View {
    @Bindable var pane: PaneState

    var body: some View {
        ForEach(SortKey.allCases, id: \.self) { key in
            Toggle(key.title, isOn: Binding(
                get: { pane.sort.key == key },
                set: { _ in pane.sort.toggle(key) }
            ))
        }
        Divider()
        Toggle("Ascending", isOn: Binding(
            get: { pane.sort.ascending },
            set: { if $0 { pane.sort.ascending = true } }
        ))
        Toggle("Descending", isOn: Binding(
            get: { !pane.sort.ascending },
            set: { if $0 { pane.sort.ascending = false } }
        ))
        Divider()
        Toggle("Keep Folders on Top", isOn: $pane.sort.foldersFirst)
    }
}

/// Menu-bar commands. They act on the focused window's canvas.
struct ArborCommands: Commands {
    @FocusedValue(\.canvasModel) private var model
    @FocusedValue(\.canvasSize) private var size

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            ViewModeMenuItems()
            if let pane = model?.active {
                Menu("Sort By") { SortMenuItems(pane: pane) }
            } else {
                Menu("Sort By") {}.disabled(true)
            }
            Divider()
        }
        CommandGroup(after: .newItem) {
            Button("Open") {
                if let m = model, let p = m.active { KeyboardActions.openSelection(in: p, model: m) }
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(model?.active?.selection.isEmpty ?? true)

            Button("New Folder") {
                if let m = model, let p = m.active, let folder = FileOps.newFolder(in: p.url) {
                    m.openNewFolder(folder, from: p)
                }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(model?.active == nil)

            Button("New Folder with Selection") {
                if let m = model, let p = m.active,
                   let folder = FileOps.newFolderWithSelection(p.selectedItems.map(\.url), in: p.url) {
                    m.openNewFolder(folder, from: p)
                }
            }
            .keyboardShortcut("n", modifiers: [.control, .command])
            .disabled(model?.active?.selection.isEmpty ?? true)

            Button("Close Pane") { if let id = model?.activePane { model?.close(id) } }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(model?.activePane == nil)
        }
        CommandGroup(after: .undoRedo) {
            TrailUndoMenuItems()
        }
        CommandGroup(after: .pasteboard) {
            Button("Move to Trash") {
                if let p = model?.active { FileOps.trash(p.selectedItems.map(\.url)) { p.reload() } }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(model?.active?.selection.isEmpty ?? true)
        }
        CommandMenu("Canvas") {
            Button("Zoom In") { withAnimation(ArborMotion.camera) { model?.zoomIn() } }.keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { withAnimation(ArborMotion.camera) { model?.zoomOut() } }.keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { withAnimation(ArborMotion.camera) { model?.resetZoom() } }.keyboardShortcut("0", modifiers: .command)
            Button("Fit to Window") { if let size { withAnimation(ArborMotion.camera) { model?.fitToWindow(size) } } }
                .keyboardShortcut("9", modifiers: .command)
            Button("Arrange Automatically") {
                if let size { withAnimation(ArborMotion.camera) { model?.arrangeAutomatically(in: size) } }
            }
            .keyboardShortcut("l", modifiers: [.command, .option])
            .disabled(model?.isManuallyArranged != true)
            Divider()
            Button("Filter Active Pane") { model?.active?.isFilterVisible.toggle() }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Toggle Preview Pane") {
                guard let m = model else { return }
                if let p = m.active { m.togglePreview(for: p) }
                else if let id = m.activePane, m.previews[id] != nil { m.close(id) }
            }
            .disabled(model?.activePane == nil)
            Button("Refresh") { model?.active?.reload() }.keyboardShortcut("r", modifiers: .command)
            Button("Enclosing Folder") { if let id = model?.activePane { model?.goUp(id) } }
                .keyboardShortcut(.upArrow, modifiers: .command)
            Button("Show Trail") { TrailManager.shared.togglePopover() }
                .keyboardShortcut("y", modifiers: [.command, .shift])
            Divider()
            Button("Close All Panes") { model?.closeAll() }
        }
    }
}

/// Undo/Redo file operation items in the Edit menu (does not hijack ⌘Z while typing in text fields).
private struct TrailUndoMenuItems: View {
    var trail: TrailManager = .shared

    var body: some View {
        let undoTitle = trail.latestUndoable.map { "Undo \($0.kind.label)" } ?? "Undo File Operation"
        let redoTitle = trail.latestRedoable.map { "Redo \($0.kind.label)" } ?? "Redo File Operation"
        Button(undoTitle) { trail.undoLatest() }
            .disabled(trail.latestUndoable == nil || trail.busyEntryID != nil)
        Button(redoTitle) { trail.redoLatest() }
            .disabled(trail.latestRedoable == nil || trail.busyEntryID != nil)
    }
}
