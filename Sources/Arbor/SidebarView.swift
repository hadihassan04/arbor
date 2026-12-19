import AppKit
import ArborCore
import Observation
import SwiftUI

struct SidebarLocation: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let title: String
    let symbol: String
    /// External, removable and network volumes: shown with an Eject button.
    var ejectable = false
    /// A favorite the user added (can be removed again).
    var userAdded = false
}

enum SidebarSources {
    static func favorites() -> [SidebarLocation] {
        let fm = FileManager.default
        func place(_ u: URL, _ symbol: String, userAdded: Bool = false) -> SidebarLocation {
            SidebarLocation(url: u, title: fm.displayName(atPath: u.path), symbol: symbol, userAdded: userAdded)
        }
        var out = [place(fm.homeDirectoryForCurrentUser, "house")]
        let dirs: [(FileManager.SearchPathDirectory, String)] = [
            (.desktopDirectory, "menubar.dock.rectangle"),
            (.documentDirectory, "doc"),
            (.downloadsDirectory, "arrow.down.circle"),
            (.picturesDirectory, "photo"),
            (.moviesDirectory, "film"),
            (.musicDirectory, "music.note"),
        ]
        for (d, symbol) in dirs {
            if let u = fm.urls(for: d, in: .userDomainMask).first, fm.fileExists(atPath: u.path) {
                out.append(place(u, symbol))
            }
        }
        out.append(SidebarLocation(url: URL(fileURLWithPath: "/Applications"), title: "Applications", symbol: "square.grid.2x2"))
        let builtIn = Set(out.map(\.url.standardizedFileURL))
        for path in userFavoritePaths() {
            let u = URL(fileURLWithPath: path).standardizedFileURL
            guard !builtIn.contains(u) else { continue }
            out.append(place(u, "folder", userAdded: true))
        }
        return out
    }

    static func userFavoritePaths() -> [String] {
        AppSettings.paths(.favoritePaths)
    }

    static func locations() -> [SidebarLocation] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var out: [SidebarLocation] = []
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if fm.fileExists(atPath: icloud.path) {
            out.append(SidebarLocation(url: icloud, title: "iCloud Drive", symbol: "icloud"))
        }
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsRemovableKey, .volumeIsInternalKey,
                                      .volumeIsEjectableKey, .volumeIsRootFileSystemKey]
        let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        for v in volumes {
            let values = try? v.resourceValues(forKeys: Set(keys))
            let name = values?.volumeLocalizedName ?? v.lastPathComponent
            let symbol = (values?.volumeIsInternal ?? true) ? "internaldrive" : "externaldrive"
            let ejectable = !(values?.volumeIsRootFileSystem ?? false)
                && ((values?.volumeIsEjectable ?? false) || (values?.volumeIsRemovable ?? false) || !(values?.volumeIsInternal ?? true))
            out.append(SidebarLocation(url: v, title: name, symbol: symbol, ejectable: ejectable))
        }
        let trash = home.appendingPathComponent(".Trash")
        out.append(SidebarLocation(url: trash, title: "Trash", symbol: "trash"))
        return out
    }
}

/// Favorites and Locations, read once and refreshed when a volume mounts or unmounts.
/// (Building them touches the disk, so it must not happen on every sidebar render.)
@MainActor @Observable
final class SidebarStore {
    static let shared = SidebarStore()

    private(set) var favorites = SidebarSources.favorites()
    private(set) var locations = SidebarSources.locations()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    func isFavorite(_ url: URL) -> Bool {
        let u = url.standardizedFileURL
        return favorites.contains { $0.url.standardizedFileURL == u }
    }

    func addFavorite(_ url: URL) {
        guard !isFavorite(url) else { return }
        saveFavorites(SidebarSources.userFavoritePaths() + [url.standardizedFileURL.path])
    }

    func removeFavorite(_ url: URL) {
        let path = url.standardizedFileURL.path
        saveFavorites(SidebarSources.userFavoritePaths().filter { $0 != path })
    }

    private func saveFavorites(_ paths: [String]) {
        UserDefaults.standard.set(paths.joined(separator: "\n"), forKey: AppSettings.Key.favoritePaths.rawValue)
        favorites = SidebarSources.favorites()
    }

    private init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { SidebarStore.shared.locations = SidebarSources.locations() }
            })
        }
    }
}

struct SidebarView: View {
    let model: CanvasModel
    private let library = WorkspaceLibrary.shared
    private let store = SidebarStore.shared
    @Environment(WindowChromeState.self) private var chrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let activeRootURL = activeRoot.flatMap { model.graph[$0]?.url.standardizedFileURL }
        List {
            Section("Workspaces") {
                ForEach(library.items) { ws in
                    SidebarRow(title: ws.name, symbol: "square.stack.3d.up",
                               isCurrent: model.workspaceName == ws.name) {
                        model.restore(ws)
                    }
                    .help("Restore the canvas saved as \u{201C}\(ws.name)\u{201D}")
                    .contextMenu {
                        Button("Restore") { model.restore(ws) }
                        Button("Rename…") {
                            if let n = promptForName(title: "Rename Workspace", message: "", initial: ws.name, confirm: "Rename") {
                                library.rename(ws.id, to: n)
                            }
                        }
                        Button("Replace with Current Canvas") {
                            var snap = model.snapshot(name: ws.name, id: ws.id)
                            snap.date = Date()
                            library.replace(ws.id, with: snap)
                        }
                        Divider()
                        Button("Delete", role: .destructive) { library.delete(ws.id) }
                    }
                }
                SidebarRow(title: "Save Workspace…", symbol: "square.and.arrow.down", secondary: true) {
                    saveCurrent()
                }
                .help("Save the panes on the canvas so you can come back to them")
                SidebarRow(title: "New Workspace", symbol: "plus.square", secondary: true) {
                    model.newWorkspace()
                }
                .help("Start a fresh canvas")
            }
            Section("Open") {
                ForEach(model.graph.roots, id: \.self) { root in
                    if let pane = model.panes[root] {
                        SidebarRow(title: pane.title, symbol: "folder", isCurrent: root == activeRoot,
                                   onClose: { model.close(root) }) {
                            model.activePane = root
                        }
                        .help(pane.url.path)
                    }
                }
                SidebarRow(title: "Open Folder…", symbol: "folder.badge.plus", secondary: true) {
                    openFolder()
                }
                .help("Open a folder as another root on the canvas")
            }
            Section("Favorites") {
                ForEach(store.favorites) { row($0, current: activeRootURL) }
            }
            Section("Locations") {
                ForEach(store.locations) { row($0, current: activeRootURL) }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(chrome.isFullScreen ? .hidden : .automatic)
        .background {
            if chrome.isFullScreen {
                FrostedChromeGround()
                    .ignoresSafeArea()
            }
        }
        .animation(ArborMotion.resolve(ArborMotion.viewSwitch, reduceMotion: reduceMotion), value: model.graph.roots)
        .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
            UpdateButton()
                .animation(.spring(duration: 0.35, bounce: 0.2), value: Updater.shared.phase)
        }
    }

    /// The root of the branch the active pane belongs to.
    private var activeRoot: PaneID? {
        guard let id = model.activePane else { return nil }
        return model.graph.ancestors(of: id).first ?? id
    }

    private func saveCurrent() {
        guard let name = promptForName(title: "Save Workspace", message: "Name for the current canvas:",
                                       initial: model.workspaceName ?? "") else { return }
        library.add(model.snapshot(name: name))
        model.workspaceName = name
    }

    private func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { model.openRoot(url, replacing: false) }
    }

    private func row(_ loc: SidebarLocation, current: URL?) -> some View {
        let eject: (() -> Void)? = loc.ejectable ? { model.eject(loc.url, name: loc.title) } : nil
        return SidebarRow(title: loc.title, symbol: loc.symbol, isCurrent: current == loc.url.standardizedFileURL,
                          onEject: eject) {
            model.showRoot(loc.url)
        }
        .help("\(loc.url.path)\nClick to open it as another tree on the canvas.")
        .contextMenu {
            Button("Open in New Pane") { model.openRoot(loc.url, replacing: false) }
            Divider()
            if FileClipboard.canPaste {
                Button("Paste Into \u{201C}\(loc.title)\u{201D}") { FileClipboard.paste(into: loc.url) }
                Divider()
            }
            Button("Open in Finder") { FileOps.openInFinder(loc.url) }
            Button("Copy Path") { FileOps.copyPaths([loc.url]) }
            if loc.userAdded {
                Divider()
                Button("Remove from Favorites") { store.removeFavorite(loc.url) }
            }
            if let eject {
                Divider()
                Button("Eject \u{201C}\(loc.title)\u{201D}", action: eject)
            }
        }
    }
}

/// One sidebar row: icon and title with hover, press and "showing now" states, and an
/// optional close button that appears on hover.
struct SidebarRow: View {
    let title: String
    let symbol: String
    var isCurrent = false
    /// Commands (Save…, New) rather than places: drawn in the secondary colour.
    var secondary = false
    var onClose: (() -> Void)? = nil
    /// Volumes that can be ejected show a permanent eject button, as in Finder.
    var onEject: (() -> Void)? = nil
    let action: () -> Void

    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .frame(width: 18)
                Text(title)
                    .foregroundStyle(secondary ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(secondary ? .tail : .middle)
                Spacer(minLength: 4)
                if let onClose, hovered || isCurrent {
                    SidebarIconButton(symbol: "xmark", help: "Close this folder and the panes opened from it", action: onClose)
                        .accessibilityLabel("Close")
                        .transition(.opacity)
                }
                if let onEject {
                    SidebarIconButton(symbol: "eject.fill", help: "Eject \u{201C}\(title)\u{201D}", action: onEject)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowStyle(isCurrent: isCurrent, hovered: hovered))
        .onHover { h in
            withAnimation(h ? .easeOut(duration: 0.1) : .easeOut(duration: 0.22)) { hovered = h }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
    }
}

/// Fill behind a sidebar row: tinted when it is the place shown now, a light wash on
/// hover, a deeper one while pressed (press darkens at once, release fades).
struct SidebarRowStyle: ButtonStyle {
    let isCurrent: Bool
    let hovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Self.fill(current: isCurrent, hovered: hovered, pressed: configuration.isPressed))
            }
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.985 : 1.0)
            .animation(ArborMotion.micro, value: isCurrent)
            .animation(configuration.isPressed ? nil : .easeOut(duration: 0.16), value: configuration.isPressed)
    }

    static func fill(current: Bool, hovered: Bool, pressed: Bool) -> Color {
        if current { return Color.accentColor.opacity(pressed ? 0.30 : hovered ? 0.24 : 0.18) }
        if pressed { return Color.primary.opacity(0.13) }
        if hovered { return Color.primary.opacity(0.065) }
        return .clear
    }
}

/// Small trailing icon button in a sidebar row, with its own hover circle.
private struct SidebarIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(hovered ? .primary : .secondary)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color.primary.opacity(hovered ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovered = h } }
        .help(help)
    }
}
