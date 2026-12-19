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
    @AppStorage(AppSettings.Key.showFolderSizeInHeader.rawValue) private var showFolderSize = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var isActive: Bool { model.activePane == pane.id }

    private var viewModeTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if pane.isFilterVisible {
                filterField
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            ZStack {
                switch pane.viewMode {
                case .list:
                    columnHeaders.transition(.opacity)
                case .icons:
                    iconBar.transition(.opacity)
                }
            }
            .animation(ArborMotion.resolve(ArborMotion.viewSwitch, reduceMotion: reduceMotion), value: pane.viewMode)
            Divider()
            ZStack {
                content
            }
            .clipped()
            .animation(ArborMotion.resolve(ArborMotion.viewSwitch, reduceMotion: reduceMotion), value: pane.viewMode)
            .animation(ArborMotion.resolve(ArborMotion.viewSwitch, reduceMotion: reduceMotion), value: pane.largeListIcons)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(ArborMotion.resolve(ArborMotion.viewSwitch, reduceMotion: reduceMotion), value: pane.isFilterVisible)
        .paneCard(accent: model.color(of: pane.id), isActive: isActive, dropTargeted: paneDropTargeted)
        .simultaneousGesture(TapGesture().onEnded {
            model.activePane = pane.id
            if TrailManager.shared.isPopoverPresented {
                TrailManager.shared.dismissPopover()
            }
        })
        .contextMenu { PaneMenu(model: model, pane: pane) }
        .onDrop(of: [.fileURL], delegate: FileDropDelegate(destination: pane.url) { paneDropTargeted = $0 })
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
                    .contentTransition(.symbolEffect(.replace))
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
                    .contentTransition(.numericText())
                    .transition(.opacity)
            }
        }
        .animation(ArborMotion.micro, value: pane.filterText.isEmpty)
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
                    Image(systemName: pane.sort.ascending ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .contentTransition(.symbolEffect(.replace))
                        .transition(.opacity)
                }
            }
            .animation(ArborMotion.micro, value: pane.sort)
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    // MARK: Rows

    @ViewBuilder private var content: some View {
        if let error = pane.error {
            ContentUnavailableView("Can't Open Folder", systemImage: "lock", description: Text(error))
                .font(.caption)
                .transition(.opacity)
        } else if pane.visibleItems.isEmpty && !pane.isLoading {
            Text(pane.filterText.isEmpty ? "Empty folder" : "Nothing matches the filter")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
        } else if pane.viewMode == .icons {
            iconGrid
                .transition(viewModeTransition)
        } else {
            rows
                .transition(viewModeTransition)
        }
    }

    private var rows: some View {
        // Read once per render, not once per row.
        let branches = model.childBranchColors(of: pane.id)
        let rowHeight = pane.rowHeight
        let largeIcons = pane.largeListIcons
        let folderSizes = pane.folderSizes
        let selection = pane.selection
        let active = isActive
        let renaming = pane.renaming
        let drop = dropRow
        let cut = FileClipboard.cutItems
        return ScrollViewReader { proxy in
            followingCursor(proxy) {
                LazyVStack(spacing: 0) {
                    ForEach(pane.visibleItems) { item in
                        PaneRow(
                            item: item,
                            branch: branches(item),
                            height: rowHeight,
                            largeIcons: largeIcons,
                            size: item.size ?? folderSizes[item.url],
                            isSelected: selection.contains(item.url),
                            isActive: active,
                            isDropTarget: drop == item.url,
                            isCut: cut.contains(item.url),
                            isRenaming: renaming == item.url,
                            renameView: { AnyView(renameField(item).textFieldStyle(.plain)) },
                            interactions: { itemInteractions(item) }
                        )
                        .equatable()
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
            content().background(OverlayScrollers())
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
            pane.scrollY = y
        }
        .onChange(of: pane.cursor) { _, url in
            if let url { proxy.scrollTo(url) }
        }
        .onAppear { if let url = pane.cursor { proxy.scrollTo(url) } }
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
            .onAppear {
                renameText = item.name
                renameFocused = true
                selectRenameText(for: item)
            }
            .onChange(of: renameFocused) { _, focused in
                if focused { selectRenameText(for: item) }
            }
            .onSubmit { commitRename(item) }
            .onExitCommand { pane.renaming = nil }
    }

    /// Highlights the text inside the inline rename field (stem only for files with an extension).
    private func selectRenameText(for item: FileItem) {
        let name = item.name
        let isFolder = item.isFolder
        DispatchQueue.main.async {
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
            let length: Int
            if !isFolder, let dot = name.lastIndex(of: "."), dot != name.startIndex {
                length = name[..<dot].utf16.count
            } else {
                length = name.utf16.count
            }
            editor.setSelectedRange(NSRange(location: 0, length: length))
        }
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
            model.didRename(item.url, to: newURL)
            pane.selection = [newURL]
            pane.anchor = newURL
            pane.cursor = newURL
            pane.reload()
        }
    }
}

/// One list row in a folder pane. `Equatable` so selection, focus, drop or folder-size
/// changes only re-evaluate the affected row(s) instead of every visible row in the pane.
private struct PaneRow: View, Equatable {
    let item: FileItem
    let branch: Color?
    let height: CGFloat
    let largeIcons: Bool
    let size: Int64?
    let isSelected: Bool
    let isActive: Bool
    let isDropTarget: Bool
    let isCut: Bool
    let isRenaming: Bool
    let renameView: () -> AnyView
    let interactions: () -> ItemInteractions

    nonisolated static func == (a: PaneRow, b: PaneRow) -> Bool {
        if a.isRenaming || b.isRenaming { return false }
        return a.item == b.item && a.branch == b.branch && a.height == b.height
            && a.largeIcons == b.largeIcons && a.size == b.size
            && a.isSelected == b.isSelected && a.isActive == b.isActive
            && a.isDropTarget == b.isDropTarget && a.isCut == b.isCut
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                if largeIcons {
                    FileThumbnail(item: item, size: Metrics.largeRowHeight - 6)
                } else {
                    FileIcon(url: item.url, modified: item.dateModified, size: 16)
                }
                if isRenaming {
                    renameView()
                } else {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(size.map(Formatters.size) ?? "--")
                .frame(width: 70, alignment: .trailing)
                .foregroundStyle(isSelected ? .primary : .secondary)
            Text(item.dateModified.map(Formatters.date) ?? "")
                .frame(width: 130, alignment: .leading).padding(.leading, 10)
                .foregroundStyle(isSelected ? .primary : .secondary)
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
        .opacity(isCut ? 0.45 : 1)
        .background {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
                    .padding(.horizontal, 4)
            } else if isSelected {
                RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(isActive ? 0.85 : 0.35))
                    .padding(.horizontal, 4)
            } else if let branch {
                RoundedRectangle(cornerRadius: 5).fill(branch.opacity(0.28)).padding(.horizontal, 4)
            }
        }
        .foregroundStyle(isSelected && isActive ? Color.white : Color.primary)
        .modifier(interactions())
    }
}

/// Process-wide cache of Finder icons keyed by (path, modification date).
/// Prevents `LazyVStack`/`LazyVGrid` recycling from repeatedly hitting disk & Launch Services.
@MainActor
enum FileIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 2000
        return c
    }()

    static func icon(for url: URL, modified: Date? = nil) -> NSImage {
        let key = (modified.map { "\(url.path)|\($0.timeIntervalSinceReferenceDate)" } ?? url.path) as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(image, forKey: key)
        return image
    }
}

/// A file's Finder icon. Backed by `FileIconCache` and `Equatable` so re-renders and
/// scroll recycling don't hit disk or Launch Services repeatedly.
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
            Image(nsImage: FileIconCache.icon(for: url, modified: modified))
                .resizable().frame(width: size, height: size)
        }
    }
}

/// Cached formatters for file rows, status bar and previews (avoids allocating a new
/// formatter on every row render).
@MainActor
enum Formatters {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    private static let todayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    private static let fullFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private static var todayStart: TimeInterval = 0
    private static var tomorrowStart: TimeInterval = 0

    static func size(_ bytes: Int64) -> String {
        byteFormatter.string(fromByteCount: bytes)
    }

    static func date(_ d: Date) -> String {
        let now = Date.timeIntervalSinceReferenceDate
        if now >= tomorrowStart || now < todayStart {
            let start = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: now))
            todayStart = start.timeIntervalSinceReferenceDate
            tomorrowStart = Calendar.current.date(byAdding: .day, value: 1, to: start)?.timeIntervalSinceReferenceDate
                ?? (todayStart + 86_400)
        }
        let t = d.timeIntervalSinceReferenceDate
        if t >= todayStart && t < tomorrowStart {
            return "Today " + todayFormatter.string(from: d)
        }
        return fullFormatter.string(from: d)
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
        background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(accent.opacity(isActive || dropTargeted ? 1 : 0.55),
                                  lineWidth: dropTargeted ? 4 : isActive ? 2.5 : 1.5)
                    .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(isActive ? 0.26 : 0.14), radius: isActive ? 6 : 3, y: isActive ? 2 : 1)
            .animation(ArborMotion.micro, value: isActive)
            .animation(ArborMotion.micro, value: dropTargeted)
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
