import AppKit
import SwiftUI

@main
struct ArborApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Before any window or model reads settings.
        AppSettings.migrate()
    }

    var body: some Scene {
        WindowGroup("Arbor", id: "main") {
            ContentView()
                .frame(minWidth: 720, minHeight: 480)
                .containerBackground(for: .window) {
                    ArborWindowGround()
                }
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .handlesExternalEvents(matching: [])
        .commands { ArborCommands() }

        Settings { SettingsView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = ServicesProvider()
    private var saveTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (`swift run`) rather than a bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        NSApp.servicesProvider = services
        SearchController.shared.startIfEnabled()
        NSUpdateDynamicServices()
        AccessGuide.shared.previewIfRequested()
        Updater.shared.start()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { AppRouter.shared.saveSession() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppRouter.shared.saveSession()
        FolderSizeStore.saveNow()
        Updater.shared.installOnQuit()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        AppRouter.shared.open(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
