import AppKit
import ArborCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            AppearanceSettings()
                .tabItem { Label("Appearance", systemImage: "rectangle.3.group") }
            SearchSettings()
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            PrivacySettings()
                .frame(width: 580, height: 330)
                .tabItem { Label("Privacy", systemImage: "lock.shield") }
        }
    }
}

/// Grey explanatory line under a control.
private struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @AppStorage(AppSettings.Key.restoreLastSession.rawValue) private var restore = true
    @AppStorage(AppSettings.Key.startMode.rawValue) private var startMode = StartMode.home.rawValue
    @AppStorage(AppSettings.Key.startPath.rawValue) private var startPath = ""
    @AppStorage(AppSettings.Key.folderClickReplaces.rawValue) private var clickReplaces = false
    @AppStorage(AppSettings.Key.openInFinderInstead.rawValue) private var openInFinder = false
    @AppStorage(AppSettings.Key.autoInstallUpdates.rawValue) private var autoInstall = true
    @ViewState private var viewer = GeneralSettings.lookupViewer()
    @ViewState private var viewerStatus = ""

    var body: some View {
        Form {
            Section {
                Picker("When Arbor opens", selection: $restore) {
                    Text("Reopen my last session").tag(true)
                    Text("Start with a fresh canvas").tag(false)
                }
                .pickerStyle(.radioGroup)
                Caption(restore
                    ? "Your panes, zoom and layout come back as you left them."
                    : "Arbor opens one pane, at the folder below.")
                Picker("Fresh canvases start in", selection: $startMode) {
                    ForEach(StartMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if startMode == StartMode.custom.rawValue {
                    LabeledContent("Folder") { startFolderPicker }
                }
                Caption("Used when you start fresh and for New Workspace in the sidebar.")
            }

            Section {
                Picker("Clicking a folder or file", selection: $clickReplaces) {
                    Text("Opens it in a new pane, next to the others").tag(false)
                    Text("Replaces the panes already opened beside it").tag(true)
                }
                .pickerStyle(.radioGroup)
                Caption("Hold \u{2325} Option while clicking to do the other one.")
            }

            Section("Folders opened from other apps") {
                LabeledContent("Default folder viewer") {
                    HStack(spacing: 6) {
                        if let url = viewer.url { FileIcon(url: url, size: 16) }
                        Text(viewer.name).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Spacer()
                    Button("Use Finder") {
                        applyViewer(DefaultFolderHandler.finderURL, done: "Finder opens folders again.")
                    }
                    .disabled(viewer.isFinder)
                    Button("Use Arbor") {
                        applyViewer(Bundle.main.bundleURL, done: "Arbor now opens folders from other apps.")
                    }
                    .disabled(DefaultFolderHandler.isArbor || Bundle.main.bundleURL.pathExtension != "app")
                }
                if !viewerStatus.isEmpty { Caption(viewerStatus) }
                Toggle("Pass folders on to Finder instead", isOn: $openInFinder)
                Caption("For folders dropped on Arbor\u{2019}s Dock icon, sent from the Services menu or opened with an arbor:// link. The desktop, Trash and some system windows always use Finder.")
            }

            updatesSection
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 660)
    }

    private var updatesSection: some View {
        Section("Updates") {
            Toggle("Automatically install updates", isOn: $autoInstall)
                .onChange(of: autoInstall) { Updater.shared.autoInstallChanged() }
            Caption(autoInstall
                ? "New versions download in the background and install the next time you quit. A button in the sidebar lets you restart into one sooner."
                : "When a new version is out, a button in the sidebar downloads it. Nothing installs until you restart from that button.")
            UpdateStatusRow()
        }
    }

    private var startFolderPicker: some View {
        HStack(spacing: 8) {
            let url = startPath.isEmpty ? nil : URL(fileURLWithPath: startPath)
            let exists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            if let url, exists {
                FileIcon(url: url, size: 16)
                Text(FileManager.default.displayName(atPath: url.path))
                    .lineLimit(1).truncationMode(.middle)
                    .help(url.path)
            } else {
                Text(url == nil ? "None chosen, using Home" : "Folder not found, using Home")
                    .foregroundStyle(.secondary)
            }
            Button("Choose\u{2026}") { chooseStartFolder() }
        }
    }

    private func chooseStartFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { startPath = url.path }
    }

    private func applyViewer(_ app: URL, done: String) {
        DefaultFolderHandler.set(to: app) { error in
            viewerStatus = error.map { "Couldn\u{2019}t change it: \($0.localizedDescription)" } ?? done
            viewer = Self.lookupViewer()
        }
    }

    private struct Viewer { var url: URL?; var name: String; var isFinder: Bool }

    private static func lookupViewer() -> Viewer {
        guard let url = DefaultFolderHandler.current() else { return Viewer(url: nil, name: "Unknown", isFinder: false) }
        let name = (FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension
        let isFinder = url.standardizedFileURL.path == DefaultFolderHandler.finderURL.standardizedFileURL.path
        return Viewer(url: url, name: name, isFinder: isFinder)
    }
}

// MARK: - Appearance

private enum AppearanceDefaults {
    static let paneWidth = 420.0
    static let density = RowDensity.regular.rawValue
    static let lineWidth = 2.5
}

private struct AppearanceSettings: View {
    @AppStorage(AppSettings.Key.paneWidth.rawValue) private var paneWidth = AppearanceDefaults.paneWidth
    @AppStorage(AppSettings.Key.rowDensity.rawValue) private var density = AppearanceDefaults.density
    @AppStorage(AppSettings.Key.lineWidth.rawValue) private var lineWidth = AppearanceDefaults.lineWidth
    @AppStorage(AppSettings.Key.branchColors.rawValue) private var branchColors = true
    @AppStorage(AppSettings.Key.showBranchLines.rawValue) private var showLines = true
    @AppStorage(AppSettings.Key.showHiddenByDefault.rawValue) private var showHidden = false
    @AppStorage(AppSettings.Key.showFolderSizeInHeader.rawValue) private var showFolderSize = false
    @Bindable private var prefs = ViewPrefs.shared

    private var rowDensity: RowDensity { RowDensity(rawValue: density) ?? .regular }

    var body: some View {
        Form {
            Section {
                AppearancePreview(
                    paneWidth: paneWidth, rowHeight: rowDensity.rowHeight, largeIcons: prefs.largeListIcons,
                    viewMode: prefs.viewMode, thumbnail: prefs.thumbnailSize,
                    lineWidth: lineWidth, showLines: showLines, branchColors: branchColors)
                    .listRowInsets(EdgeInsets())
            }

            Section("Panes") {
                Picker("Show folders as", selection: $prefs.viewMode) {
                    Label("List", systemImage: "list.bullet").tag(PaneViewMode.list)
                    Label("Icons", systemImage: "square.grid.2x2").tag(PaneViewMode.icons)
                }
                .pickerStyle(.segmented)
                if prefs.viewMode == .icons {
                    LabeledContent("Icon size") {
                        HStack(spacing: 8) {
                            Image(systemName: "photo").font(.system(size: 9)).foregroundStyle(.secondary)
                            Slider(value: $prefs.thumbnailSize, in: IconGrid.thumbnailRange)
                            Image(systemName: "photo").font(.system(size: 14)).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Picker("Row spacing", selection: $density) {
                        ForEach(RowDensity.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Large icons with previews", isOn: $prefs.largeListIcons)
                }
                LabeledContent("Pane width") {
                    HStack(spacing: 8) {
                        Slider(value: $paneWidth, in: 300...640, step: 10)
                        Text("\(Int(paneWidth)) pt").monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                }
                Toggle("Show folder size next to its name", isOn: $showFolderSize)
                Toggle("Show hidden files", isOn: $showHidden)
                Caption("For new windows. The eye button in the toolbar switches the current one. Panes you resized by hand keep their size.")
            }

            Section("Branch lines") {
                Toggle("Show lines between panes", isOn: $showLines)
                LabeledContent("Thickness") {
                    HStack(spacing: 8) {
                        Slider(value: $lineWidth, in: 1...6, step: 0.5)
                        Text(String(format: "%.1f pt", lineWidth)).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                }
                .disabled(!showLines)
                Toggle("Give each branch its own colour", isOn: $branchColors)
                Caption("Each folder you open from the first pane starts a new colour, and the folders opened from it share that colour.")
            }

            HStack {
                Spacer()
                Button("Restore Defaults") { restoreDefaults() }
                    .disabled(isDefault)
            }
            .listRowBackground(Color.clear)
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 680)
    }

    private var isDefault: Bool {
        paneWidth == AppearanceDefaults.paneWidth && density == AppearanceDefaults.density
            && lineWidth == AppearanceDefaults.lineWidth && branchColors && showLines && !showHidden
            && prefs.viewMode == .list && prefs.thumbnailSize == IconGrid.defaultThumbnail && !prefs.largeListIcons
    }

    private func restoreDefaults() {
        paneWidth = AppearanceDefaults.paneWidth
        density = AppearanceDefaults.density
        lineWidth = AppearanceDefaults.lineWidth
        branchColors = true
        showLines = true
        showHidden = false
        prefs.viewMode = .list
        prefs.thumbnailSize = IconGrid.defaultThumbnail
        prefs.largeListIcons = false
    }
}

/// A piece of canvas drawn the way Arbor draws it at 50 % zoom: a pane, the folder opened
/// from it, and the branch line between them, so each setting shows its real effect.
struct AppearancePreview: View {
    let paneWidth: Double
    let rowHeight: CGFloat
    let largeIcons: Bool
    let viewMode: PaneViewMode
    let thumbnail: Double
    let lineWidth: Double
    let showLines: Bool
    let branchColors: Bool

    private static let zoom: CGFloat = 0.5
    private static let gap: CGFloat = 80

    private var listRowHeight: CGFloat { largeIcons ? max(rowHeight, Metrics.largeRowHeight) : rowHeight }
    private var width: CGFloat {
        viewMode == .icons ? max(CGFloat(paneWidth), Metrics.iconPaneWidth) : CGFloat(paneWidth)
    }

    private func color(branch: Int) -> Color {
        guard branchColors else { return Color.secondary }
        let c = BranchPalette.color(for: branch)
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b)
    }

    var body: some View {
        let parent = PreviewPane(title: "Projects", folder: true, items: PreviewItem.parent, highlighted: 0,
                                 highlight: color(branch: 1), accent: color(branch: 0), width: width,
                                 rowHeight: listRowHeight, largeIcons: largeIcons, viewMode: viewMode,
                                 thumbnail: thumbnail)
        let child = PreviewPane(title: "Arbor", folder: true, items: PreviewItem.child, highlighted: nil,
                                highlight: nil, accent: color(branch: 1), width: width,
                                rowHeight: listRowHeight, largeIcons: largeIcons, viewMode: viewMode,
                                thumbnail: thumbnail)
        let parentTop: CGFloat = 0
        let childTop: CGFloat = 26
        let from = CGPoint(x: width, y: parentTop + parent.anchorY(index: 0))
        let to = CGPoint(x: width + Self.gap, y: childTop + Metrics.headerHeight / 2)
        let fullWidth = width * 2 + Self.gap
        let fullHeight = max(parent.height, childTop + child.height) + 6   // + shadow

        let canvas = ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                guard showLines else { return }
                // Same curve and on-screen thickness as CanvasBackground at this zoom.
                var p = Path()
                p.move(to: from)
                let dx = max(40, (to.x - from.x) * 0.5)
                p.addCurve(to: to, control1: CGPoint(x: from.x + dx, y: from.y), control2: CGPoint(x: to.x - dx, y: to.y))
                let screenWidth = max(1.0, lineWidth * Double(Self.zoom))
                ctx.stroke(p, with: .color(color(branch: 1)),
                           style: StrokeStyle(lineWidth: screenWidth / Self.zoom, lineCap: .round))
            }
            .frame(width: fullWidth, height: fullHeight)
            parent.offset(y: parentTop)
            child.offset(x: width + Self.gap, y: childTop)
        }
        .frame(width: fullWidth, height: fullHeight, alignment: .topLeading)
        .scaleEffect(Self.zoom, anchor: .topLeading)
        .frame(width: fullWidth * Self.zoom, height: fullHeight * Self.zoom, alignment: .topLeading)

        // The card takes the form's width and the panes' height; the panes sit in an overlay
        // so wide ones (icon view, wide panes) run off the edge like the canvas does instead
        // of widening the window.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: fullHeight * Self.zoom + 32)
            .overlay(alignment: .topLeading) { canvas.padding(.leading, 18).padding(.top, 16) }
            .background(PreviewGround())
            .clipped()
        .animation(.easeOut(duration: 0.2), value: viewMode)
        .animation(.easeOut(duration: 0.2), value: fullHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of a pane and the folder opened from it")
    }
}

/// The dotted canvas ground behind the preview.
private struct PreviewGround: View {
    var body: some View {
        Canvas { ctx, size in
            let spacing: CGFloat = 12
            let tile = DotTile.image(spacing: spacing, radius: 0.8)
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .tiledImage(tile, origin: CGPoint(x: -spacing / 2, y: -spacing / 2),
                                       sourceRect: CGRect(x: 0, y: 0, width: 1, height: 1), scale: 1))
        }
        .background(Color(nsColor: .arborCanvas))
    }
}

struct PreviewItem: Identifiable {
    let id = UUID()
    let name: String
    let type: UTType
    let size: String
    let date: String

    var isFolder: Bool { type == .folder }

    /// Sample rows, sized and dated with the same formatters as real panes.
    private static func file(_ name: String, _ type: UTType, bytes: Int64, daysAgo: Double) -> PreviewItem {
        PreviewItem(name: name, type: type, size: Formatters.size(bytes),
                    date: Formatters.date(Date().addingTimeInterval(-daysAgo * 86_400)))
    }
    private static func folder(_ name: String, daysAgo: Double) -> PreviewItem {
        PreviewItem(name: name, type: .folder, size: "--", date: Formatters.date(Date().addingTimeInterval(-daysAgo * 86_400)))
    }

    static let parent: [PreviewItem] = [
        folder("Arbor", daysAgo: 0),
        folder("Photos", daysAgo: 22),
        file("Budget 2026.numbers", UTType("com.apple.iwork.numbers.sffnumbers") ?? .spreadsheet, bytes: 214_000, daysAgo: 27),
        file("Trip to Lisbon.jpg", .jpeg, bytes: 3_400_000, daysAgo: 71),
        file("Notes.txt", .plainText, bytes: 2_000, daysAgo: 82),
    ]
    static let child: [PreviewItem] = [
        folder("Sources", daysAgo: 0),
        file("Package.swift", .swiftSource, bytes: 540, daysAgo: 6),
        file("README.md", UTType(filenameExtension: "md") ?? .plainText, bytes: 4_000, daysAgo: 1),
    ]
}

/// A folder pane drawn with the same metrics and styling as PaneView.
private struct PreviewPane: View {
    let title: String
    let folder: Bool
    let items: [PreviewItem]
    let highlighted: Int?
    let highlight: Color?
    let accent: Color
    let width: CGFloat
    let rowHeight: CGFloat
    let largeIcons: Bool
    let viewMode: PaneViewMode
    let thumbnail: Double

    private var grid: IconGrid { IconGrid(width: width, thumbnail: thumbnail) }
    private var listTop: CGFloat { Metrics.headerHeight + Metrics.columnHeaderHeight + 1 }

    /// Where a branch line leaves the pane for `index` (pane coordinates).
    func anchorY(index: Int) -> CGFloat {
        switch viewMode {
        case .list: listTop + CGFloat(index) * rowHeight + rowHeight / 2
        case .icons: listTop + grid.thumbnailMidY(index)
        }
    }

    /// Full pane height, as PaneView sizes a pane by default.
    var height: CGFloat { listTop + contentHeight }

    private var contentHeight: CGFloat {
        switch viewMode {
        case .list: CGFloat(items.count) * rowHeight + 6
        case .icons: grid.contentHeight(count: min(items.count, grid.columns)) + 1
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(nsImage: PreviewIcons.icon(.folder)).resizable().frame(width: 18, height: 18)
                Text(title).font(.headline).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: Metrics.headerHeight)
            HStack(spacing: 0) {
                Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                if viewMode == .list {
                    Text("Size").frame(width: 70, alignment: .trailing)
                    Text("Date Modified").frame(width: 130, alignment: .leading).padding(.leading, 10)
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(height: Metrics.columnHeaderHeight)
            Divider()
            Group {
                switch viewMode {
                case .list: listRows
                case .icons: iconRow
                }
            }
            .frame(height: contentHeight, alignment: .top)
            .clipped()
        }
        .frame(width: width)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(0.55), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }

    private var listRows: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                HStack(spacing: 0) {
                    HStack(spacing: 6) {
                        let side: CGFloat = largeIcons ? Metrics.largeRowHeight - 6 : 16
                        Image(nsImage: PreviewIcons.icon(item.type)).resizable().frame(width: side, height: side)
                        Text(item.name).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(item.size).frame(width: 70, alignment: .trailing).foregroundStyle(.secondary)
                    Text(item.date).frame(width: 130, alignment: .leading).padding(.leading, 10)
                        .foregroundStyle(.secondary).lineLimit(1)
                    Group {
                        if item.isFolder {
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: 10)
                }
                .font(.system(size: 12))
                .monospacedDigit()
                .padding(.horizontal, 10)
                .frame(height: rowHeight)
                .background {
                    if i == highlighted, let highlight {
                        RoundedRectangle(cornerRadius: 5).fill(highlight.opacity(0.28)).padding(.horizontal, 4)
                    }
                }
            }
        }
    }

    private var iconRow: some View {
        let g = grid
        return HStack(alignment: .top, spacing: IconGrid.spacing) {
            ForEach(Array(items.prefix(g.columns).enumerated()), id: \.element.id) { i, item in
                VStack(spacing: 3) {
                    Image(nsImage: PreviewIcons.icon(item.type)).resizable().aspectRatio(contentMode: .fit)
                        .frame(width: g.thumbnail, height: g.thumbnail)
                        .padding(IconGrid.thumbnailInset)
                        .background {
                            if i == highlighted, let highlight {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(highlight.opacity(0.28))
                            }
                        }
                    Text(item.name).font(.system(size: 11)).lineLimit(2).multilineTextAlignment(.center)
                        .padding(.horizontal, 4)
                }
                .frame(width: g.cellWidth, height: g.cellHeight, alignment: .top)
            }
        }
        .padding(IconGrid.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Finder icons for the preview's file types, fetched once.
@MainActor
private enum PreviewIcons {
    private static var cache: [String: NSImage] = [:]
    static func icon(_ type: UTType) -> NSImage {
        if let hit = cache[type.identifier] { return hit }
        let image = NSWorkspace.shared.icon(for: type)
        cache[type.identifier] = image
        return image
    }
}

// MARK: - Search

private struct SearchSettings: View {
    @AppStorage(AppSettings.Key.indexInBackground.rawValue) private var enabled = true
    @AppStorage(AppSettings.Key.indexRoots.rawValue) private var rootsText = ""
    @ViewState private var selected: String?
    @ViewState private var showTips = false
    private let search = SearchController.shared

    private var roots: [String] { rootsText.split(separator: "\n").map(String.init) }

    var body: some View {
        Form {
            Section {
                Toggle("Keep a search index", isOn: $enabled)
                    .onChange(of: enabled) { search.restart() }
                Caption("Arbor keeps a list of the file names on this Mac so the search field in the toolbar finds files as you type. It stays on this Mac.")
                LabeledContent("Status") {
                    HStack(spacing: 8) {
                        statusLabel
                        Button("Rebuild") { search.rebuild() }
                            .disabled(!enabled)
                            .help("Throw the index away and build it again")
                    }
                }
            }

            Section {
                if roots.isEmpty {
                    HStack(spacing: 6) {
                        FileIcon(url: FileManager.default.homeDirectoryForCurrentUser, size: 16)
                        Text("Home folder")
                        Text("(default)").foregroundStyle(.secondary)
                    }
                } else {
                    List(roots, id: \.self, selection: $selected) { path in
                        HStack(spacing: 6) {
                            FileIcon(url: URL(fileURLWithPath: path), size: 16)
                            Text(FileManager.default.displayName(atPath: path)).lineLimit(1)
                            Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .frame(minHeight: 72, maxHeight: 110)
                }
                HStack {
                    Spacer()
                    Button("Remove") { remove() }
                        .disabled(selected == nil || roots.isEmpty)
                    Button("Add Folder\u{2026}") { add() }
                }
            } header: {
                Text("Folders to search")
            } footer: {
                skippedNote
            }

            Section {
                DisclosureGroup("Search tips", isExpanded: $showTips) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        tip("invoice", "names containing \u{201C}invoice\u{201D}")
                        tip(".pdf", "PDF files")
                        tip(">100mb", "files bigger than 100 MB")
                        tip("in:~/Documents", "only inside Documents")
                        tip("modified:<7d", "changed in the last 7 days")
                        tip("/folder", "only folders")
                    }
                    .padding(.top, 6)
                    Caption("Mix them: \u{201C}report .pdf modified:<30d\u{201D}.")
                        .padding(.top, 4)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 470)
    }

    @ViewBuilder private var statusLabel: some View {
        switch search.state {
        case .off:
            Label(enabled ? "Waiting to start" : "Off", systemImage: "pause.circle")
                .foregroundStyle(.secondary)
        case .indexing(let n):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Indexing\u{2026} \(n.formatted()) files").foregroundStyle(.secondary).monospacedDigit()
            }
        case .ready(let n):
            Label("\(n.formatted()) files, up to date", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .lineLimit(2)
        }
    }

    private var skippedNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Always skipped: the Library folder, hidden files, the inside of apps, and developer folders such as node_modules, .git and build caches.")
            if !FullDiskAccess.isGranted {
                Text("Desktop, Documents, Downloads, Pictures, Movies, Music and cloud drives are also skipped until Arbor has Full Disk Access (see Privacy).")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tip(_ query: String, _ meaning: String) -> some View {
        GridRow {
            Text(query).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Text(meaning).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        var all = roots
        for u in panel.urls where !all.contains(u.path) { all.append(u.path) }
        rootsText = all.joined(separator: "\n")
        search.restart()
    }

    private func remove() {
        guard let s = selected else { return }
        rootsText = roots.filter { $0 != s }.joined(separator: "\n")
        selected = nil
        search.restart()
    }
}

/// Which version is running, what the last check found, and a Check Now button.
private struct UpdateStatusRow: View {
    private let updater = Updater.shared

    var body: some View {
        LabeledContent("Arbor \(updater.currentVersion.description)") {
            HStack(spacing: 8) {
                Text(status).foregroundStyle(.secondary).lineLimit(1)
                Button("Check Now") { updater.check() }
                    .disabled(!updater.isSupported || busy)
            }
        }
    }

    private var busy: Bool {
        switch updater.phase {
        case .checking, .downloading: true
        default: false
        }
    }

    private var status: String {
        guard updater.isSupported else { return "Updates need Arbor in your Applications folder" }
        switch updater.phase {
        case .checking: return "Checking\u{2026}"
        case .available(let r): return "\(r.version) is available"
        case .downloading(let r, let p): return "Downloading \(r.version)\u{2026} \(Int(p * 100))%"
        case .ready(let r): return "\(r.version) is ready to install"
        case .idle:
            if let e = updater.lastError { return "Couldn\u{2019}t check: \(e)" }
            guard let d = updater.lastChecked else { return "Not checked yet" }
            return "Up to date, checked \(d.formatted(.relative(presentation: .named)))"
        }
    }
}
