import CoreGraphics
import Foundation

/// UserDefaults keys for everything in the Settings window. Views use `@AppStorage(AppSettings.Key.x.rawValue)`;
/// non-view code reads through the helpers below.
enum AppSettings {
    enum Key: String {
        // General
        case startMode              // StartMode.rawValue: where fresh canvases start
        case startPath              // custom start folder
        case showHiddenByDefault
        case restoreLastSession     // reopen (and keep saving) the last session at launch
        case openInFinderInstead
        case folderClickReplaces    // plain click on a folder replaces the pane's other branches
        case showBranchLines
        case favoritePaths          // folders the user added to Favorites, newline-separated
        case autoInstallUpdates     // download updates in the background and install them on quit
        // Appearance
        case paneWidth
        case rowDensity             // RowDensity.rawValue
        case lineWidth
        case branchColors
        // Pane view (ViewPrefs)
        case viewMode               // PaneViewMode.rawValue
        case thumbnailSize
        case largeListIcons
        case showFolderSizeInHeader // total size of the folder next to its name in the pane header
        // Index (placeholder, consumed by the index engine)
        case indexInBackground
        case indexRoots             // newline-separated paths
    }

    static func bool(_ key: Key, default d: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key.rawValue) as? Bool ?? d
    }

    static func double(_ key: Key, default d: Double) -> Double {
        UserDefaults.standard.object(forKey: key.rawValue) as? Double ?? d
    }

    static func string(_ key: Key, default d: String) -> String {
        UserDefaults.standard.string(forKey: key.rawValue) ?? d
    }

    /// A newline-separated list of paths.
    static func paths(_ key: Key) -> [String] {
        string(key, default: "").split(separator: "\n").map(String.init)
    }

    static var restoreLastSession: Bool { bool(.restoreLastSession, default: true) }
    static var openInFinderInstead: Bool { bool(.openInFinderInstead, default: false) }
    static var folderClickReplaces: Bool { bool(.folderClickReplaces, default: false) }
    static var indexInBackground: Bool { bool(.indexInBackground, default: true) }

    /// One-time moves of settings from older versions. Run at launch, before anything reads them.
    static func migrate() {
        let d = UserDefaults.standard
        // "Start folder: Last session" became "When Arbor opens: Reopen last session".
        if d.string(forKey: Key.startMode.rawValue) == "lastSession" {
            d.set(true, forKey: Key.restoreLastSession.rawValue)
            d.set(StartMode.home.rawValue, forKey: Key.startMode.rawValue)
        }
    }

    static var indexRoots: [String] { paths(.indexRoots) }

    /// Folder a fresh canvas starts at (home, or the custom path if it still exists).
    static func startFolder() -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard StartMode(rawValue: string(.startMode, default: StartMode.home.rawValue)) == .custom else { return home }
        let path = string(.startPath, default: "")
        var isDir: ObjCBool = false
        if !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            return URL(fileURLWithPath: path)
        }
        return home
    }
}

/// Where a fresh canvas starts (launch without session restore, New Workspace).
enum StartMode: String, CaseIterable, Identifiable {
    case home, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "Home folder"
        case .custom: "Another folder"
        }
    }
}

enum RowDensity: String, CaseIterable, Identifiable {
    case compact, regular, roomy
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var rowHeight: CGFloat {
        switch self {
        case .compact: 18
        case .regular: 22
        case .roomy: 28
        }
    }
    static var current: RowDensity {
        RowDensity(rawValue: AppSettings.string(.rowDensity, default: RowDensity.regular.rawValue)) ?? .regular
    }
}
