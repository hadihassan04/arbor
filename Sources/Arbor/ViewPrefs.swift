import ArborCore
import Foundation
import Observation

/// How every folder pane shows its contents: list or icons, and the icon size.
/// One app-wide choice, remembered across launches.
@MainActor @Observable
final class ViewPrefs {
    static let shared = ViewPrefs()

    var viewMode: PaneViewMode {
        didSet { if oldValue != viewMode { defaults.set(viewMode.rawValue, forKey: Key.viewMode.rawValue) } }
    }
    /// Thumbnail edge length in icon mode (points), kept inside `IconGrid.thumbnailRange`.
    var thumbnailSize: Double {
        didSet {
            let clamped = IconGrid.clampThumbnail(thumbnailSize)
            if clamped != thumbnailSize { thumbnailSize = clamped; return }
            defaults.set(thumbnailSize, forKey: Key.thumbnailSize.rawValue)
        }
    }
    /// Taller list rows showing small thumbnails.
    var largeListIcons: Bool {
        didSet { defaults.set(largeListIcons, forKey: Key.largeListIcons.rawValue) }
    }

    /// Jumps to the next smaller (-1) or larger (+1) size preset.
    func stepThumbnailSize(by direction: Int) {
        let sizes = ThumbnailSizePreset.allCases.map(\.rawValue)
        let current = thumbnailSize
        let next = direction > 0 ? sizes.first { $0 > current + 0.5 } : sizes.last { $0 < current - 0.5 }
        thumbnailSize = next ?? (direction > 0 ? IconGrid.thumbnailRange.upperBound : IconGrid.thumbnailRange.lowerBound)
    }

    private typealias Key = AppSettings.Key
    @ObservationIgnored private let defaults = UserDefaults.standard

    private init() {
        viewMode = PaneViewMode(rawValue: AppSettings.string(.viewMode, default: "")) ?? .list
        thumbnailSize = IconGrid.clampThumbnail(AppSettings.double(.thumbnailSize, default: IconGrid.defaultThumbnail))
        largeListIcons = AppSettings.bool(.largeListIcons, default: false)
    }
}
