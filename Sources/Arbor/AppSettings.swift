import CoreGraphics
import Foundation

/// UserDefaults keys for everything in the Settings window. Views use `@AppStorage(AppSettings.Key.x.rawValue)`;
/// non-view code reads through the helpers below.
enum AppSettings {
    enum Key: String {
        // General
        case startMode              // StartMode.rawValue
        case startPath              // custom start folder
        case showHiddenByDefault
        case restoreLastSession
        case openInFinderInstead
        // Appearance
        case paneWidth
        case rowDensity             // RowDensity.rawValue
        case lineWidth
        case branchColors
        // Pane view (ViewPrefs)
        case viewMode               // PaneViewMode.rawValue
        case thumbnailSize
        case largeListIcons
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

    static var restoreLastSession: Bool { bool(.restoreLastSession, default: true) }
    static var openInFinderInstead: Bool { bool(.openInFinderInstead, default: false) }

    static var indexRoots: [String] {
        string(.indexRoots, default: "").split(separator: "\n").map(String.init)
    }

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

enum StartMode: String, CaseIterable, Identifiable {
    case home, lastSession, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "Home folder"
        case .lastSession: "Last session"
        case .custom: "Custom folder"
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
