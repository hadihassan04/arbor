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
              panesHaveKeyFocus(in: window), model.active != nil else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == KeyCode.space, mods.isEmpty {
            QuickLook.toggle()
            return true
        }
        return false
    }
}
