import AppKit
import ArborCore
import SwiftUI

/// One folder on the canvas: header, optional filter, then either column headers and
/// rows (list mode) or a size bar and a thumbnail grid (icon mode, see PaneIconsView.swift).
struct PaneView: View {
    let model: CanvasModel
    @Bindable var pane: PaneState
    @ViewState var renameText = ""
    @FocusState var renameFocused: Bool
    /// Folder row currently under a drag, or the pane itself while a drag hovers its background.
    @ViewState var dropRow: URL?
    @ViewState private var paneDropTargeted = false
    /// The pointer is over the pane: its overlay scroll bars fade in (see OverlayScrollers).
    @ViewState var hovered = false
    @AppStorage(AppSettings.Key.showFolderSizeInHeader.rawValue) private var showFolderSize = false

    var isActive: Bool { model.activePane == pane.id }

    var body: some View {
        VStack(spacing: 0) {
            header
            if pane.isFilterVisible { filterField }
            switch pane.viewMode {
            case .list: columnHeaders
            case .icons: iconBar
            }
            Divider()
            content
        }
        .paneCard(accent: model.color(of: pane.id), isActive: isActive, dropTargeted: paneDropTargeted)
        .onHover { hovered = $0 }
        .simultaneousGesture(TapGesture().onEnded { model.activePane = pane.id })
        .contextMenu { PaneMenu(model: model, pane: pane) }
        .onDrop(of: [.fileURL], delegate: FileDropDelegate(destination: pane.url) { paneDropTargeted = $0 })
        .background(PaneWindowBridge(model: model))
        .onChange(of: pane.selection) {
            if isActive { QuickLook.reloadIfVisible() }
            model.selectionChanged(in: pane)
        }
        .onChange(of: isActive) { _, active in if active { QuickLook.reloadIfVisible() } }
    }

    // MARK: Header

    private var header: some View {
        let isRoot = model.graph[pane.id]?.parent == nil
        return HStack(spacing: 6) {
            Button { model.close(pane.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.paneHeader).focusable(false)
                .help(isRoot ? "Close this folder and the panes opened from it" : "Close pane")
            if isRoot {
                Button { model.goUp(pane.id) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.paneHeader).focusable(false)
                    .help("Enclosing folder")
            }
            Spacer(minLength: 0)
            FileIcon(url: pane.url, size: 18)
            Text(pane.title).font(.headline).lineLimit(1).truncationMode(.middle)
            if showFolderSize, let total = pane.totalSize {
                Text("(\(Formatters.size(total)))")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
            }
            Spacer(minLength: 0)
            Button { pane.isFilterVisible.toggle(); if !pane.isFilterVisible { pane.filterText = "" } } label: {
                Image(systemName: "magnifyingglass")
                    .symbolVariant(pane.filterText.isEmpty ? .none : .circle.fill)
            }
            .buttonStyle(.paneHeader).focusable(false)
            .help("Search this folder")
            if isRoot {
                // Balances the second button on the left so the title stays centred.
                Button {} label: { Image(systemName: "chevron.up") }.buttonStyle(.paneHeader).focusable(false).hidden()
            }
            // The status bar already shows the item count; here it only earns its place
            // while a search hides some of the folder.
            if !pane.filterText.isEmpty {
                Text("\(pane.visibleItems.count) of \(pane.items.count)")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Metrics.headerHeight)
        .paneDragHandle(model: model, id: pane.id)
    }

    private var filterField: some View {
        TextField("Search: name  .pdf  >10mb  <500kb  /folder", text: $pane.filterText)
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .padding(.horizontal, 8)
            .frame(height: Metrics.filterHeight)
    }

    // MARK: Columns

    private var columnHeaders: some View {
        HStack(spacing: 0) {
            columnButton(.name).frame(maxWidth: .infinity, alignment: .leading)
            columnButton(.size).frame(width: 70, alignment: .trailing)
            columnButton(.dateModified).frame(width: 130, alignment: .leading).padding(.leading, 10)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: Metrics.columnHeaderHeight)
    }

    func columnButton(_ key: SortKey, title: String? = nil) -> some View {
        Button { pane.sort.toggle(key) } label: {
            HStack(spacing: 2) {
                Text(title ?? key.title).lineLimit(1)
                if pane.sort.key == key {
                    Image(systemName: pane.sort.ascending ? "chevron.up" : "chevron.down").font(.caption2)
                }
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    // MARK: Rows

    @ViewBuilder private var content: some View {
        if let error = pane.error {
            ContentUnavailableView("Can't Open Folder", systemImage: "lock", description: Text(error))
                .font(.caption)
        } else if pane.visibleItems.isEmpty && !pane.isLoading {
            Text(pane.filterText.isEmpty ? "Empty folder" : "Nothing matches the filter")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if pane.viewMode == .icons {
            iconGrid
        } else {
            rows
        }
    }

    private var rows: some View {
        // Read once per render, not once per row.
        let branches = model.childBranchColors(of: pane.id)
        let rowHeight = pane.rowHeight
        let largeIcons = pane.largeListIcons
        let folderSizes = pane.folderSizes
        return ScrollViewReader { proxy in
            followingCursor(proxy) {
                LazyVStack(spacing: 0) {
                    ForEach(pane.visibleItems) { item in
                        row(item, branch: branches(item), height: rowHeight, largeIcons: largeIcons, size: item.size ?? folderSizes[item.url])
                            .id(item.url)
                    }
                }
                .padding(.bottom, 4)
            }
        }
    }

    /// The scroll view of rows or icons: records its offset (branch lines follow it) and
    /// keeps the keyboard cursor visible (minimal scroll).
    func followingCursor(_ proxy: ScrollViewProxy, @ViewBuilder content: () -> some View) -> some View {
        ScrollView(.vertical) {
            content().background(OverlayScrollers(flash: hovered))
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
            pane.scrollY = y
        }
        .onChange(of: pane.cursor) { _, url in
            if let url { proxy.scrollTo(url) }
        }
        .onAppear { if let url = pane.cursor { proxy.scrollTo(url) } }
    }

    private func row(_ item: FileItem, branch: Color?, height: CGFloat, largeIcons: Bool, size: Int64?) -> some View {
        let selected = pane.selection.contains(item.url)
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                if largeIcons {
                    FileThumbnail(item: item, size: Metrics.largeRowHeight - 6)
                } else {
                    FileIcon(url: item.url, modified: item.dateModified, size: 16)
                }
                if pane.renaming == item.url {
                    renameField(item).textFieldStyle(.plain)
                } else {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(size.map(Formatters.size) ?? "--")
                .frame(width: 70, alignment: .trailing)
                .foregroundStyle(selected ? .primary : .secondary)
            Text(item.dateModified.map(Formatters.date) ?? "")
                .frame(width: 130, alignment: .leading).padding(.leading, 10)
                .foregroundStyle(selected ? .primary : .secondary)
            if item.isFolder {
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).frame(width: 10)
            } else {
                Spacer().frame(width: 10)
            }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(.horizontal, 10)
        .frame(height: height)
        .opacity(FileClipboard.cutItems.contains(item.url) ? 0.45 : 1)
        .background {
            if dropRow == item.url {
                RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
                    .padding(.horizontal, 4)
            } else if selected {
                RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(isActive ? 0.85 : 0.35))
                    .padding(.horizontal, 4)
            } else if let branch {
                RoundedRectangle(cornerRadius: 5).fill(branch.opacity(0.28)).padding(.horizontal, 4)
            }
        }
        .foregroundStyle(selected && isActive ? Color.white : Color.primary)
        .modifier(itemInteractions(item))
    }

    /// Click, double-click, drag, context menu and folder drop target: shared by rows and icons.
    func itemInteractions(_ item: FileItem) -> ItemInteractions {
        ItemInteractions(
            item: item, dropRow: $dropRow,
            open: { open(item) }, click: { click(item) }, beginDrag: { beginDrag(item) },
            menu: { ItemMenu(model: model, pane: pane, item: item, startRename: { startRename(item) }) })
    }

    /// Inline name editor for `item` (style it at the call site).
    func renameField(_ item: FileItem) -> some View {
        TextField("Name", text: $renameText)
            .focused($renameFocused)
            .onAppear { renameText = item.name; renameFocused = true }
            .onSubmit { commitRename(item) }
            .onExitCommand { pane.renaming = nil }
    }

    /// Drags the whole selection if the row is part of it, otherwise just the row.
    private func beginDrag(_ item: FileItem) {
        guard !FileDragSource.shared.isDragging, pane.renaming == nil else { return }
        if !pane.selection.contains(item.url) {
            pane.click(item, command: false, shift: false)
        }
        model.activePane = pane.id
        FileDragSource.shared.begin(pane.selectedItems.map(\.url))
    }

    private func click(_ item: FileItem) {
        let flags = NSEvent.modifierFlags
        model.activePane = pane.id
        takeKeyFocus()
        let command = flags.contains(.command), shift = flags.contains(.shift)
        pane.click(item, command: command, shift: shift)
        // Plain click opens a folder, or a file's preview, as a new pane next to its siblings
        // and ⌥-click replaces the unpinned siblings (swapped by the "Clicking a folder or file"
        // setting). ⌘/⇧-click only select. Arrow keys keep updating one preview instead
        // (selectionChanged), so stepping through a folder doesn't open a pane per file.
        guard !command, !shift else { return }
        let replace = AppSettings.folderClickReplaces != flags.contains(.option)
        if item.isFolder {
            model.openFolder(item, from: pane.id, pin: !replace)
        } else {
            model.openPreview(item.url, from: pane.id, pin: !replace)
        }
    }

    /// Ends editing in any text field (e.g. the filter) or list (the sidebar) so that
    /// arrow keys, space and type-to-select go to the panes after a row click.
    private func takeKeyFocus() {
        guard pane.renaming == nil, let window = NSApp.keyWindow else { return }
        switch window.firstResponder {
        case is NSText, is NSTableView, is NSCollectionView: window.makeFirstResponder(nil)
        default: break
        }
    }

    private func open(_ item: FileItem) {
        if item.isFolder {
            model.openFolder(item, from: pane.id, pin: true)
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    private func startRename(_ item: FileItem) {
        renameText = item.name
        pane.renaming = item.url
    }

    private func commitRename(_ item: FileItem) {
        defer { pane.renaming = nil }
        let newName = renameText.trimmingCharacters(in: .whitespaces)
        guard !newName.isEmpty, newName != item.name else { return }
        let newURL = item.url.deletingLastPathComponent().appendingPathComponent(newName)
        FileOps.rename(item.url, to: newName) {
            pane.selection = [newURL]
            pane.anchor = newURL
            pane.cursor = newURL
            pane.reload()
        }
    }
}

/// A file's Finder icon. Only asks NSWorkspace again when the file (or its modification
/// date) changes, not each time the row around it re-renders (selection, focus, drop
/// highlight): `icon(forFile:)` touches the disk and Launch Services.
struct FileIcon: View {
    let url: URL
    var modified: Date? = nil
    let size: CGFloat

    var body: some View {
        Icon(url: url, modified: modified, size: size).equatable()
    }

    private struct Icon: View, Equatable {
        let url: URL
        let modified: Date?
        let size: CGFloat

        var body: some View {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().frame(width: size, height: size)
        }
    }
}

enum Formatters {
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func date(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) {
            return "Today " + d.formatted(date: .omitted, time: .shortened)
        }
        return d.formatted(date: .numeric, time: .shortened)
    }
}

/// Gestures and menus every item view (row or icon) gets.
struct ItemInteractions: ViewModifier {
    let item: FileItem
    @Binding var dropRow: URL?
    let open: () -> Void
    let click: () -> Void
    let beginDrag: () -> Void
    let menu: () -> ItemMenu

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { open() }
            .simultaneousGesture(TapGesture(count: 1).onEnded { click() })
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in beginDrag() })
            .contextMenu { menu() }
            .modifier(FolderDropTarget(item: item, targeted: $dropRow))
    }
}

extension View {
    /// Rounded card behind a folder or preview pane, outlined in its branch colour.
    func paneCard(accent: Color, isActive: Bool, dropTargeted: Bool = false) -> some View {
        background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(accent.opacity(isActive || dropTargeted ? 1 : 0.55),
                                  lineWidth: dropTargeted ? 4 : isActive ? 2.5 : 1.5)
            )
            .shadow(color: .black.opacity(isActive ? 0.22 : 0.12), radius: 3, y: 1)
    }
}

/// Makes folder rows accept drops into that folder (highlighting the row).
private struct FolderDropTarget: ViewModifier {
    let item: FileItem
    @Binding var targeted: URL?

    func body(content: Content) -> some View {
        if item.isFolder {
            content.onDrop(of: [.fileURL], delegate: FileDropDelegate(destination: item.url) { on in
                if on { targeted = item.url } else if targeted == item.url { targeted = nil }
            })
        } else {
            content
        }
    }
}
