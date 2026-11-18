import AppKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            AppearanceSettings().tabItem { Label("Appearance", systemImage: "paintpalette") }
            DefaultManagerSettings().tabItem { Label("Default File Manager", systemImage: "folder.badge.gearshape") }
            IndexSettings().tabItem { Label("Index", systemImage: "magnifyingglass") }
            PrivacySettings().tabItem { Label("Privacy", systemImage: "lock.shield") }
        }
        .frame(width: 500, height: 340)
    }
}

private struct GeneralSettings: View {
    @AppStorage(AppSettings.Key.startMode.rawValue) private var startMode = StartMode.home.rawValue
    @AppStorage(AppSettings.Key.startPath.rawValue) private var startPath = ""
    @AppStorage(AppSettings.Key.showHiddenByDefault.rawValue) private var showHidden = false
    @AppStorage(AppSettings.Key.restoreLastSession.rawValue) private var restore = true
    @AppStorage(AppSettings.Key.openInFinderInstead.rawValue) private var openInFinder = false

    var body: some View {
        Form {
            Picker("Start folder", selection: $startMode) {
                ForEach(StartMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            if startMode == StartMode.custom.rawValue {
                LabeledContent("Folder") {
                    HStack {
                        Text(startPath.isEmpty ? "None" : startPath)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…") { chooseFolder() }
                    }
                }
            }
            Toggle("Show hidden files by default", isOn: $showHidden)
            Toggle("Restore last session at launch (and save it while running)", isOn: $restore)
            Toggle("Open folders in Finder instead", isOn: $openInFinder)
            Text("Applies to folders sent to Arbor from outside (Dock, Services, arbor:// links).")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { startPath = url.path }
    }
}

private struct AppearanceSettings: View {
    @AppStorage(AppSettings.Key.paneWidth.rawValue) private var paneWidth = 420.0
    @AppStorage(AppSettings.Key.rowDensity.rawValue) private var density = RowDensity.regular.rawValue
    @AppStorage(AppSettings.Key.lineWidth.rawValue) private var lineWidth = 2.5
    @AppStorage(AppSettings.Key.branchColors.rawValue) private var branchColors = true

    var body: some View {
        Form {
            LabeledContent("Pane width") {
                HStack {
                    Slider(value: $paneWidth, in: 300...640, step: 10)
                    Text("\(Int(paneWidth)) pt").monospacedDigit().frame(width: 60, alignment: .trailing)
                }
            }
            Picker("Row density", selection: $density) {
                ForEach(RowDensity.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            LabeledContent("Line width") {
                HStack {
                    Slider(value: $lineWidth, in: 1...6, step: 0.5)
                    Text(String(format: "%.1f pt", lineWidth)).monospacedDigit().frame(width: 60, alignment: .trailing)
                }
            }
            Toggle("Colour each branch", isOn: $branchColors)
            Button("Reset to Defaults") {
                paneWidth = 420; density = RowDensity.regular.rawValue; lineWidth = 2.5; branchColors = true
            }
        }
        .formStyle(.grouped)
    }
}

private struct DefaultManagerSettings: View {
    @ViewState private var currentName = DefaultManagerSettings.lookup()
    @ViewState private var status = ""

    var body: some View {
        Form {
            LabeledContent("Current folder viewer", value: currentName)
            HStack {
                Button("Make Arbor the Default Folder Viewer") {
                    apply(Bundle.main.bundleURL, label: "Arbor is now the default folder viewer.")
                }
                .disabled(DefaultFolderHandler.isArbor || Bundle.main.bundleURL.pathExtension != "app")
                Button("Restore Finder") {
                    apply(DefaultFolderHandler.finderURL, label: "Finder restored as the default folder viewer.")
                }
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
            Text("""
                Finder itself cannot be fully replaced on macOS. The desktop, Trash, AirDrop and some system \
                dialogs keep using Finder. Third-party file managers work the same way: they become the \
                handler for "open this folder" requests from other apps.
                """)
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private func apply(_ app: URL, label: String) {
        DefaultFolderHandler.set(to: app) { error in
            status = error.map { "Could not change the default: \($0.localizedDescription)" } ?? label
            currentName = Self.lookup()
        }
    }

    private static func lookup() -> String {
        guard let url = DefaultFolderHandler.current() else { return "Unknown" }
        return FileManager.default.displayName(atPath: url.path)
    }
}

private struct IndexSettings: View {
    @AppStorage(AppSettings.Key.indexInBackground.rawValue) private var indexInBackground = false
    @AppStorage(AppSettings.Key.indexRoots.rawValue) private var rootsText = ""
    @ViewState private var selected: String?

    private var roots: [String] { rootsText.split(separator: "\n").map(String.init) }

    var body: some View {
        Form {
            Toggle("Index in background", isOn: $indexInBackground)
            Section("Indexed folders") {
                List(roots, id: \.self, selection: $selected) { Text($0).lineLimit(1).truncationMode(.middle) }
                    .frame(minHeight: 90)
                HStack {
                    Button("Add Folder…") { add() }
                    Button("Remove") {
                        if let s = selected { rootsText = roots.filter { $0 != s }.joined(separator: "\n"); selected = nil }
                    }
                    .disabled(selected == nil)
                }
            }
            Text("Search indexing is built separately; these settings are stored for it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        var all = roots
        for u in panel.urls where !all.contains(u.path) { all.append(u.path) }
        rootsText = all.joined(separator: "\n")
    }
}
