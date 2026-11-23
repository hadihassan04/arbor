import AppKit

/// Without Xcode we can't build an Icon Composer `.icon`, so the Dock icon follows the system
/// appearance at runtime instead: Daylight artwork in light mode, Night (the bundle icon) in dark.
/// Finder and the Applications folder keep showing the Night icon.
@MainActor
final class AppIconSwitcher {
    private var observation: NSKeyValueObservation?
    private var night: NSImage?
    private let daylight: NSImage? = Bundle.main.url(forResource: "AppIcon-Daylight", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    func start() {
        guard daylight != nil else { return }
        night = NSApp.applicationIconImage
        apply()
        observation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.apply() }
        }
    }

    private func apply() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSApp.applicationIconImage = dark ? night : daylight
    }
}
