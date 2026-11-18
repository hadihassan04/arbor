import AppKit
import SwiftUI

struct SidebarLocation: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let title: String
    let symbol: String
}

enum SidebarSources {
    static func favorites() -> [SidebarLocation] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var out = [SidebarLocation(url: home, title: fm.displayName(atPath: home.path), symbol: "house")]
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
                out.append(SidebarLocation(url: u, title: fm.displayName(atPath: u.path), symbol: symbol))
            }
        }
        out.append(SidebarLocation(url: URL(fileURLWithPath: "/Applications"), title: "Applications", symbol: "square.grid.2x2"))
        return out
    }

    static func locations() -> [SidebarLocation] {
        let fm = FileManager.default
        var out: [SidebarLocation] = []
        let icloud = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if fm.fileExists(atPath: icloud.path) {
            out.append(SidebarLocation(url: icloud, title: "iCloud Drive", symbol: "icloud"))
        }
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsRemovableKey, .volumeIsInternalKey]
        let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        for v in volumes {
            let values = try? v.resourceValues(forKeys: Set(keys))
            let name = values?.volumeLocalizedName ?? v.lastPathComponent
            let symbol = (values?.volumeIsInternal ?? true) ? "internaldrive" : "externaldrive"
            out.append(SidebarLocation(url: v, title: name, symbol: symbol))
        }
        let trash = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        out.append(SidebarLocation(url: trash, title: "Trash", symbol: "trash"))
        return out
    }
}

struct SidebarView: View {
    let model: CanvasModel
    @ViewState private var favorites = SidebarSources.favorites()
    @ViewState private var locations = SidebarSources.locations()

    var body: some View {
        List {
            Section("Open") {
                ForEach(model.graph.roots, id: \.self) { root in
                    if let pane = model.panes[root] {
                        HStack {
                            Label(pane.title, systemImage: "folder")
                            Spacer()
                            Button { model.close(root) } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless)
                                .help("Close this root and its branches")
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.activePane = root }
                    }
                }
            }
            Section("Favorites") {
                ForEach(favorites) { row($0) }
            }
            Section("Locations") {
                ForEach(locations) { row($0) }
            }
        }
        .listStyle(.sidebar)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            locations = SidebarSources.locations()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            locations = SidebarSources.locations()
        }
    }

    private func row(_ loc: SidebarLocation) -> some View {
        Label(loc.title, systemImage: loc.symbol)
            .contentShape(Rectangle())
            .onTapGesture {
                let add = NSEvent.modifierFlags.contains(.command)
                model.openRoot(loc.url, replacing: !add)
            }
            .help(add: loc.url.path)
    }
}

private extension View {
    func help(add text: String) -> some View { help(Text(text)) }
}
