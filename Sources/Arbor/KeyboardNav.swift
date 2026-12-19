import AppKit
import ArborCore
import Quartz

extension PaneWindowController {
    /// Whether key-downs should drive the panes: not while typing in a text field
    /// or while another list (e.g. the sidebar) has keyboard focus.
    private func panesHaveKeyFocus(in window: NSWindow) -> Bool {
        switch window.firstResponder {
        case is NSText, is NSTableView, is NSCollectionView: false
        default: true
        }
    }

    /// Returns true if the event was consumed.
    func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let window, let model else { return false }
        // While the Quick Look panel is key, ↑/↓ still move the selection behind it.
        if event.window is QLPreviewPanel {
            guard NSApp.mainWindow === window else { return false }
            if event.keyCode == KeyCode.space { QuickLook.toggle(); return true }
            return handlePreviewKey(event)
        }
        guard event.window === window, window.attachedSheet == nil,
              panesHaveKeyFocus(in: window) else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if let key = event.charactersIgnoringModifiers?.lowercased(), key == "z" {
            if mods == [.command], TrailManager.shared.latestUndoable != nil {
                TrailManager.shared.undoLatest()
                return true
            }
            if mods == [.command, .shift], TrailManager.shared.latestRedoable != nil {
                TrailManager.shared.redoLatest()
                return true
            }
        }
        if let preview = model.activePreview { return handlePreviewPaneKey(event, preview: preview, model: model) }
        guard let pane = model.active else { return false }
        let shift = mods.contains(.shift)
        let command = mods.contains(.command)
        let plain = mods.subtracting(.shift).isEmpty
        // In icon mode arrows move in the grid; ⇧ extends the selection in all four directions.
        let icons = pane.viewMode == .icons
        var handled = true

        switch event.keyCode {
        case KeyCode.space where mods.isEmpty:
            QuickLook.toggle()
        case KeyCode.down where command && !shift:
            KeyboardActions.openSelection(in: pane, model: model)
        case KeyCode.up where plain, KeyCode.down where plain:
            if icons {
                KeyboardActions.moveInGrid(pane, model: model, event.keyCode == KeyCode.up ? .up : .down, extend: shift)
            } else {
                pane.moveSelection(by: event.keyCode == KeyCode.up ? -1 : 1, extend: shift)
            }
        case KeyCode.home where plain, KeyCode.up where mods == [.option]:
            pane.selectFirst()
        case KeyCode.end where plain, KeyCode.down where mods == [.option]:
            pane.selectLast()
        case KeyCode.pageUp where plain, KeyCode.pageDown where plain:
            if icons {
                KeyboardActions.pageInGrid(pane, model: model, down: event.keyCode == KeyCode.pageDown, extend: shift)
            } else {
                pane.moveSelection(by: event.keyCode == KeyCode.pageUp ? -10 : 10, extend: shift)
            }
        case KeyCode.right where icons && plain:
            // Move right; past the end of a row → opens the selected folder to the right, like in the list.
            if KeyboardActions.moveInGrid(pane, model: model, .right, extend: shift) == .rightEdge, !shift {
                openFolderToTheRight(from: pane, model: model)
            }
        case KeyCode.left where icons && plain:
            // Move left; from the first column → back to the parent pane, like in the list.
            if KeyboardActions.moveInGrid(pane, model: model, .left, extend: shift) == .leftEdge, !shift,
               let parent = model.graph[pane.id]?.parent {
                model.activePane = parent
            }
        case KeyCode.right where mods.isEmpty:
            openFolderToTheRight(from: pane, model: model)
        case KeyCode.left where mods.isEmpty:
            if let parent = model.graph[pane.id]?.parent { model.activePane = parent } else { handled = false }
        case KeyCode.returnKey where mods.isEmpty, KeyCode.enter where mods.isEmpty:
            if pane.selection.count == 1, let url = pane.selection.first { pane.renaming = url } else { handled = false }
        case KeyCode.escape where mods.isEmpty:
            if QuickLook.isVisible {
                QuickLook.toggle()
            } else if TrailManager.shared.isPopoverPresented {
                TrailManager.shared.dismissPopover()
            } else if !pane.filterText.isEmpty || pane.isFilterVisible {
                pane.filterText = ""
                pane.isFilterVisible = false
            } else {
                pane.clearSelection()
            }
        default:
            let key = event.charactersIgnoringModifiers?.lowercased()
            if mods == [.command], key == "a" {
                pane.selectAll()
            } else if mods == [.command], key == "c" || key == "x" {
                let urls = pane.selectedItems.map(\.url)
                if urls.isEmpty { handled = false } else if key == "c" { FileClipboard.copy(urls) } else { FileClipboard.cut(urls) }
            } else if mods == [.command] || mods == [.command, .option], key == "v" {
                // ⌘V copies (or moves what was cut); ⌥⌘V moves, as in Finder.
                if FileClipboard.canPaste { FileClipboard.paste(into: pane.url, forceMove: mods.contains(.option)) } else { handled = false }
            } else if mods.subtracting(.shift).isEmpty, let chars = event.characters, isTypeSelectable(chars) {
                typeSelect(chars, in: pane)
            } else {
                handled = false
            }
        }
        if handled { QuickLook.reloadIfVisible() }
        return handled
    }

    /// Keys while a preview pane is active. Everything not handled here goes to the
    /// preview's own view (PDF/text scrolling, media controls).
    private func handlePreviewPaneKey(_ event: NSEvent, preview: PreviewState, model: CanvasModel) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let parent = model.graph[preview.id]?.parent
        switch event.keyCode {
        case KeyCode.escape where mods.isEmpty:
            if QuickLook.isVisible { QuickLook.toggle(); return true }
            if TrailManager.shared.isPopoverPresented { TrailManager.shared.dismissPopover(); return true }
            model.close(preview.id)
            if let parent { model.activePane = parent }
        case KeyCode.space where mods.isEmpty:
            if !preview.togglePlayback() { QuickLook.toggle() }
        case KeyCode.left where mods.isEmpty:
            guard let parent else { return false }
            model.activePane = parent
        default:
            return false
        }
        return true
    }

    private func isTypeSelectable(_ chars: String) -> Bool {
        guard !chars.isEmpty else { return false }
        return chars.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) // function keys
        } && !(chars == " " && typeBuffer.isEmpty)
    }

    private func typeSelect(_ chars: String, in pane: PaneState) {
        let now = Date()
        if now.timeIntervalSince(lastTypeTime) > 1.0 { typeBuffer = "" }
        lastTypeTime = now
        typeBuffer += chars
        pane.typeSelect(typeBuffer)
    }

    /// → on a single selected folder: opens it as a child pane (or focuses the open one)
    /// and moves keyboard focus there, selecting its first row.
    private func openFolderToTheRight(from pane: PaneState, model: CanvasModel) {
        let items = pane.selectedItems
        guard items.count == 1, let item = items.first, item.isFolder else { return }
        model.openFolder(item, from: pane.id, pin: true)
        if let child = model.active, child.id != pane.id, child.selection.isEmpty {
            if child.visibleItems.isEmpty {
                child.selectFirstOnLoad = true
            } else {
                child.selectFirst()
            }
        }
    }
}

@MainActor
enum KeyboardActions {
    /// Arrow key in icon mode: moves the cursor one cell. Returns the step taken, so the
    /// caller can act on reaching the left/right edge.
    @discardableResult
    static func moveInGrid(_ pane: PaneState, model: CanvasModel, _ direction: IconGrid.Direction,
                           extend: Bool) -> IconGrid.Step? {
        let step = model.iconGrid(for: pane).step(from: pane.cursorIndex, direction, count: pane.visibleItems.count)
        if case .to(let i) = step { pane.moveCursor(to: i, extend: extend) }
        return step
    }

    /// Page Up/Down in icon mode: moves by about one screenful of rows.
    static func pageInGrid(_ pane: PaneState, model: CanvasModel, down: Bool, extend: Bool) {
        let grid = model.iconGrid(for: pane)
        let visible = model.paneSize(pane.id).height - Metrics.headerHeight - Metrics.columnHeaderHeight
        let rows = max(1, Int(visible / (grid.cellHeight + IconGrid.spacing)))
        if let i = grid.index(from: pane.cursorIndex, movingRows: down ? rows : -rows, count: pane.visibleItems.count) {
            pane.moveCursor(to: i, extend: extend)
        }
    }

    /// ⌘↓ / ⌘O: folders open as panes, files open in their default app.
    static func openSelection(in pane: PaneState, model: CanvasModel) {
        let items = pane.selectedItems
        for file in items where !file.isFolder { NSWorkspace.shared.open(file.url) }
        for folder in items where folder.isFolder {
            model.openFolder(folder, from: pane.id, pin: true)
        }
    }
}
