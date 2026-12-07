import AppKit
import ArborCore
import Observation

/// Saved workspaces (workspaces.json) shown in the sidebar.
@MainActor @Observable
final class WorkspaceLibrary {
    static let shared = WorkspaceLibrary()

    private(set) var items: [WorkspaceSnapshot]
    @ObservationIgnored private let store = WorkspaceStore.standard

    private init() { items = WorkspaceStore.standard.load() }

    func add(_ snapshot: WorkspaceSnapshot) {
        items.append(snapshot)
        persist()
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].name = name
        persist()
    }

    func replace(_ id: UUID, with snapshot: WorkspaceSnapshot) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i] = snapshot
        } else {
            items.append(snapshot)
        }
        persist()
    }

    func delete(_ id: UUID) {
        items.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        do { try store.save(items) } catch { NSLog("Arbor: could not save workspaces: \(error)") }
    }
}

/// Modal text prompt used for naming workspaces.
@MainActor
func promptForName(title: String, message: String, initial: String = "", confirm: String = "Save") -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: confirm)
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.stringValue = initial
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let name = field.stringValue.trimmingCharacters(in: .whitespaces)
    return name.isEmpty ? nil : name
}
