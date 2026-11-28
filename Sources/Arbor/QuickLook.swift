import AppKit
import ArborCore
import Quartz
import SwiftUI

/// One per window. Sits in the responder chain right after the window, so it is
/// reached no matter which view is first responder. It:
/// - controls the Quick Look panel for the active pane's selection,
/// - answers `selectAll:` for the active pane,
/// - watches key-downs in its window and turns them into pane navigation
///   (see KeyboardNav.swift), skipping them while a text field or list has focus.
@MainActor
final class PaneWindowController: NSResponder {
    weak var model: CanvasModel?
    private(set) weak var window: NSWindow?
    private var keyMonitor: Any?
    private var closeObserver: NSObjectProtocol?
    /// Type-to-select buffer and the time of the last typed character.
    var typeBuffer = ""
    var lastTypeTime = Date.distantPast

    /// Strong references: AppKit does not retain `nextResponder`, so without this
    /// the controller (and its key monitor) would be deallocated immediately.
    private static var registry: [ObjectIdentifier: PaneWindowController] = [:]

    static func controller(for window: NSWindow?) -> PaneWindowController? {
        window.flatMap { registry[ObjectIdentifier($0)] }
    }

    /// The controller of the main (or key) window.
    static var current: PaneWindowController? {
        controller(for: NSApp.mainWindow) ?? controller(for: NSApp.keyWindow) ?? registry.values.first
    }

    /// Finds this window's controller or creates one, and (re)inserts it into the
    /// responder chain. SwiftUI may reset the window's `nextResponder`, so this
    /// runs whenever a pane appears and again before Quick Look opens.
    static func install(in window: NSWindow, model: CanvasModel) {
        let c: PaneWindowController
        if let existing = registry[ObjectIdentifier(window)] {
            c = existing
            c.model = model
        } else {
            c = PaneWindowController()
            c.model = model
            c.window = window
            registry[ObjectIdentifier(window)] = c
            c.startMonitoring()
        }
        c.insertIntoChain()
    }

    func insertIntoChain() {
        guard let window else { return }
        var r: NSResponder? = window.nextResponder
        while let cur = r {
            if cur === self { return }
            r = cur.nextResponder
        }
        nextResponder = window.nextResponder
        window.nextResponder = self
    }

    private func startMonitoring() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handleKeyDown(event) ?? false }
            return consumed ? nil : event
        }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopMonitoring() }
        }
    }

    private func stopMonitoring() {
        if let window { Self.registry[ObjectIdentifier(window)] = nil }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        if QuickLook.isVisible, QLPreviewPanel.shared().dataSource === self { QLPreviewPanel.shared().orderOut(nil) }
    }

    // MARK: Responder actions

    override func selectAll(_ sender: Any?) {
        model?.active?.selectAll()
        QuickLook.reloadIfVisible()
    }

    // Edit ▸ Copy / Cut / Paste when no text field has focus (the keys go through KeyboardNav).
    @objc func copy(_ sender: Any?) { if let p = model?.active { FileClipboard.copy(p.selectedItems.map(\.url)) } }
    @objc func cut(_ sender: Any?) { if let p = model?.active { FileClipboard.cut(p.selectedItems.map(\.url)) } }
    @objc func paste(_ sender: Any?) { if let p = model?.active { FileClipboard.paste(into: p.url) } }

    override func responds(to aSelector: Selector!) -> Bool {
        if aSelector == #selector(selectAll(_:)) {
            return MainActor.assumeIsolated { model?.active != nil }
        }
        if aSelector == #selector(copy(_:)) || aSelector == #selector(cut(_:)) {
            return MainActor.assumeIsolated { !(model?.active?.selection.isEmpty ?? true) }
        }
        if aSelector == #selector(paste(_:)) {
            return MainActor.assumeIsolated { model?.active != nil && FileClipboard.canPaste }
        }
        return super.responds(to: aSelector)
    }

    // MARK: Quick Look panel control

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            if panel.dataSource === self { panel.dataSource = nil }
            if panel.delegate === self { panel.delegate = nil }
        }
    }

    var previewURLs: [URL] {
        if let preview = model?.activePreview { return [preview.url] }
        return model?.active?.selectedItems.map(\.url) ?? []
    }
}

extension PaneWindowController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let urls = previewURLs
        return urls.indices.contains(index) ? urls[index] as NSURL : nil
    }

    /// Key presses while the panel itself is key: ↑/↓ move the pane selection.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        return handlePreviewKey(event)
    }

    /// Zooms the preview out of the selected row's icon area (approximate: the window centre).
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        .zero
    }

    /// ↑/↓ (⇧ extends) move the active pane's selection and refresh the preview;
    /// in icon mode ←/→ too, and ↑/↓ move by a grid row.
    @discardableResult
    func handlePreviewKey(_ event: NSEvent) -> Bool {
        guard let model, let pane = model.active else { return false }
        let extend = event.modifierFlags.contains(.shift)
        if pane.viewMode == .icons {
            let direction: IconGrid.Direction
            switch event.keyCode {
            case KeyCode.up: direction = .up
            case KeyCode.down: direction = .down
            case KeyCode.left: direction = .left
            case KeyCode.right: direction = .right
            default: return false
            }
            KeyboardActions.moveInGrid(pane, model: model, direction, extend: extend)
            QuickLook.reloadIfVisible()
            return true
        }
        switch event.keyCode {
        case KeyCode.up: pane.moveSelection(by: -1, extend: extend)
        case KeyCode.down: pane.moveSelection(by: 1, extend: extend)
        default: return false
        }
        QuickLook.reloadIfVisible()
        return true
    }
}

enum KeyCode {
    static let returnKey: UInt16 = 36
    static let enter: UInt16 = 76
    static let tab: UInt16 = 48
    static let space: UInt16 = 49
    static let escape: UInt16 = 53
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126
    static let home: UInt16 = 115
    static let end: UInt16 = 119
    static let pageUp: UInt16 = 116
    static let pageDown: UInt16 = 121
}

@MainActor
enum QuickLook {
    static var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    /// Space bar: opens the panel for the active pane's selection, or closes it.
    static func toggle() {
        if isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        } else {
            present()
        }
    }

    /// Opens the panel. The responder chain is the normal route for panel control,
    /// but SwiftUI can rewire it, so the data source is also attached directly.
    static func present() {
        guard let c = PaneWindowController.current, !c.previewURLs.isEmpty else { return }
        c.insertIntoChain()
        let panel = QLPreviewPanel.shared()!
        panel.dataSource = c
        panel.delegate = c
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Shows the panel for `urls` of `pane` (context menu): selects them first.
    static func show(_ urls: [URL], in pane: PaneState, model: CanvasModel) {
        model.activePane = pane.id
        if !urls.allSatisfy(pane.selection.contains) {
            pane.selection = Set(urls)
            pane.cursor = urls.first
        }
        if isVisible { reloadIfVisible() } else { present() }
    }

    static func reloadIfVisible() {
        guard isVisible else { return }
        let panel = QLPreviewPanel.shared()!
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
    }
}

/// Invisible view that installs the window's `PaneWindowController`.
/// Placed in the background of each pane; installing is idempotent per window.
struct PaneWindowBridge: NSViewRepresentable {
    let model: CanvasModel

    func makeNSView(context: Context) -> BridgeView {
        let v = BridgeView()
        v.model = model
        return v
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.model = model
    }

    final class BridgeView: NSView {
        weak var model: CanvasModel?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window, let model { PaneWindowController.install(in: window, model: model) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
