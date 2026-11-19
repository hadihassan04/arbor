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
        Button("Rename") { startRename() }
        Button("Duplicate") { FileOps.duplicate(targets) }
        Button("Make Alias") { FileOps.makeAlias(targets) }
        Button(targets.count == 1 ? "Compress “\(item.name)”" : "Compress \(targets.count) Items") {
            FileOps.compress(targets)
        }
        Button("Move to Trash") { FileOps.trash(targets) { pane.reload() } }
        Divider()
        if item.isFolder {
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
        Button("New Folder") { if FileOps.newFolder(in: pane.url) != nil { pane.reload() } }
        Button("Refresh") { pane.reload() }
        Divider()
        Button("Enclosing Folder") { model.goUp(pane.id) }
        Button("Open in Finder") { FileOps.openInFinder(pane.url) }
        Button("Show in Finder") { FileOps.reveal([pane.url]) }
        Button("Copy Path") { FileOps.copyPaths([pane.url]) }
        Divider()
        PaneViewMenu(pane: pane)
        if model.isResized(pane.id) {
            Divider()
            Button("Reset Size") { model.resetSize(pane.id) }
        }
        if model.graph[pane.id]?.parent != nil {
            Divider()
            Button("Close Pane") { model.close(pane.id) }
        }
    }
}

/// View mode and icon size choices for a pane (checkmarked items).
struct PaneViewMenu: View {
    let pane: PaneState

    var body: some View {
        Toggle("View as List", isOn: modeBinding(.list))
        Toggle("View as Icons", isOn: modeBinding(.icons))
        if pane.viewMode == .icons {
            Menu("Icon Size") {
                ForEach(ThumbnailSizePreset.allCases, id: \.self) { preset in
                    Toggle(preset.title, isOn: Binding(
                        get: { abs(pane.thumbnailSize - preset.rawValue) < 0.5 },
                        set: { _ in pane.thumbnailSize = preset.rawValue }))
                }
            }
        } else {
            Toggle("Large Icons", isOn: Binding(get: { pane.largeListIcons }, set: { pane.largeListIcons = $0 }))
        }
    }

    private func modeBinding(_ mode: PaneViewMode) -> Binding<Bool> {
        Binding(get: { pane.viewMode == mode }, set: { if $0 { pane.viewMode = mode } })
    }
}

/// Menu-bar commands. They act on the focused window's canvas.
struct ArborCommands: Commands {
    @FocusedValue(\.canvasModel) private var model
    @FocusedValue(\.canvasSize) private var size

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open") {
                if let m = model, let p = m.active { KeyboardActions.openSelection(in: p, model: m) }
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(model?.active?.selection.isEmpty ?? true)

            Button("New Folder") {
                if let p = model?.active, FileOps.newFolder(in: p.url) != nil { p.reload() }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(model?.active == nil)

            Button("Close Pane") { if let id = model?.activePane { model?.close(id) } }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(model?.activePane == nil)
        }
        CommandGroup(after: .pasteboard) {
            Button("Move to Trash") {
                if let p = model?.active { FileOps.trash(p.selectedItems.map(\.url)) { p.reload() } }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(model?.active?.selection.isEmpty ?? true)
        }
        CommandMenu("Canvas") {
            Button("Zoom In") { model?.zoomIn() }.keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { model?.zoomOut() }.keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { model?.resetZoom() }.keyboardShortcut("0", modifiers: .command)
            Button("Fit to Window") { if let size { model?.fitToWindow(size) } }
                .keyboardShortcut("9", modifiers: .command)
            Button("Arrange Automatically") {
                if let size { withAnimation(.smooth) { model?.arrangeAutomatically(in: size) } }
            }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(model?.isManuallyArranged != true)
            Divider()
            Button("View as List") { model?.active?.viewMode = .list }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(model?.active == nil)
            Button("View as Icons") { model?.active?.viewMode = .icons }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(model?.active == nil)
            Button("Filter Active Pane") { model?.active?.isFilterVisible.toggle() }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Toggle Preview Pane") {
                if let m = model, let p = m.active { m.togglePreview(for: p) }
                else if let m = model, let id = m.activePane, m.previews[id] != nil { m.close(id) }
            }
            .disabled(model?.activePane == nil)
            Button("Refresh") { model?.active?.reload() }.keyboardShortcut("r", modifiers: .command)
            Button("Enclosing Folder") { if let id = model?.activePane { model?.goUp(id) } }
                .keyboardShortcut(.upArrow, modifiers: .command)
            Divider()
            Button("Close All Panes") { model?.closeAll() }
        }
    }
}
