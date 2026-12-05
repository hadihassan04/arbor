import AppKit
import SwiftUI

/// Full Disk Access: one grant in System Settings instead of a prompt per protected
/// folder (Desktop, Documents, Downloads, cloud storage, other apps' data, …).
/// macOS has no API to request it; the user toggles it in Privacy & Security.
@MainActor
enum FullDiskAccess {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// Probes a file only readable with Full Disk Access. Reading the user's TCC
    /// database fails silently without access (no prompt). Never probe other apps'
    /// containers or protected user folders here: that triggers consent prompts.
    static var isGranted: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for path in ["\(home)/Library/Application Support/com.apple.TCC/TCC.db",
                     "\(home)/Library/Safari/Bookmarks.plist"]
        where FileManager.default.fileExists(atPath: path) {
            guard let h = FileHandle(forReadingAtPath: path) else { return false }
            try? h.close()
            return true
        }
        return false
    }

    /// Folders whose listing triggers a macOS consent prompt without Full Disk Access.
    static var protectedFolders: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.lastPathComponent
        return ["\(home)/Desktop", "\(home)/Documents", "\(home)/Downloads", "\(home)/Library",
                "\(home)/Pictures", "\(home)/Movies", "\(home)/Music"]
    }

    /// Quits and reopens the app (macOS applies Full Disk Access to new processes).
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.7; /usr/bin/open \"$0\"", path]
        try? p.run()
        NSApp.terminate(nil)
    }

    static func openSettings() {
        NSWorkspace.shared.open(settingsURL)
    }

    /// Reveals the running app bundle so it can be dragged into the Full Disk Access list.
    static func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}

/// Dismissible banner over the canvas until Full Disk Access is granted.
struct FullDiskAccessBanner: View {
    @AppStorage("fullDiskAccessBannerDismissed") private var dismissed = false
    @ViewState private var granted = FullDiskAccess.isGranted
    @State private var buttonProbe = ScreenRectProbe()

    var body: some View {
        Group {
            if !granted && !dismissed {
                HStack(spacing: 10) {
                    Image(systemName: "lock.open.laptopcomputer").font(.title2).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Give Arbor access to all your files").font(.headline)
                        Text("Turn on Full Disk Access once and Arbor can open every folder, including cloud drives, without asking again.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Grant Access…") { AccessGuide.shared.start(from: buttonProbe.screenRect) }
                        .buttonStyle(.borderedProminent)
                        .background(ScreenRectReader(probe: buttonProbe))
                    Button { dismissed = true } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Hide (available later in Settings › Privacy)")
                }
                .padding(12)
                .frame(maxWidth: 720)
                .arborFloatingCard(cornerRadius: 12)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            granted = FullDiskAccess.isGranted
        }
    }
}

/// Settings tab.
struct PrivacySettings: View {
    @ViewState private var granted = FullDiskAccess.isGranted
    @AppStorage("fullDiskAccessBannerDismissed") private var bannerDismissed = false
    @State private var buttonProbe = ScreenRectProbe()

    var body: some View {
        Form {
            Section("Full Disk Access") {
                LabeledContent("Status") {
                    Label(granted ? "Granted" : "Not granted",
                          systemImage: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(granted ? .green : .orange)
                }
                Text("Without it, macOS asks separately for Desktop, Documents, Downloads, cloud drives and other apps' data, and some folders can't be opened at all. With it, Arbor can browse and index everything.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Grant Access…") { AccessGuide.shared.start(from: buttonProbe.screenRect) }
                        .background(ScreenRectReader(probe: buttonProbe))
                        .disabled(granted)
                    Button("Show Arbor in Finder") { FullDiskAccess.revealApp() }
                    Button("Check Again") { granted = FullDiskAccess.isGranted }
                }
                Text("Grant Access opens System Settings with Arbor’s icon beside it: drag the icon into the list. macOS may ask you to quit and reopen Arbor.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Show reminder banner", isOn: Binding(get: { !bannerDismissed }, set: { bannerDismissed = !$0 }))
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            granted = FullDiskAccess.isGranted
        }
    }
}

/// Holds back launch-time work that reads protected folders (session restore, the
/// background index) until the user grants Full Disk Access or chooses to continue
/// without it, so first launch shows one clear choice instead of a pile of prompts.
@MainActor @Observable
final class AccessGate {
    static let shared = AccessGate()

    private static let continueKey = "continueWithoutFullDiskAccess"
    private(set) var isOpen: Bool
    private(set) var granted: Bool
    private var waiters: [@MainActor () -> Void] = []
    private var pollTimer: Timer?

    private init() {
        let g = FullDiskAccess.isGranted
        granted = g
        isOpen = g || UserDefaults.standard.bool(forKey: Self.continueKey)
    }

    var needsDecision: Bool { !isOpen }

    /// Runs `work` now if the gate is open, otherwise once it opens.
    func whenOpen(_ work: @escaping @MainActor () -> Void) {
        if isOpen { work() } else { waiters.append(work) }
    }

    func continueWithout() {
        UserDefaults.standard.set(true, forKey: Self.continueKey)
        open()
    }

    func refresh() {
        granted = FullDiskAccess.isGranted
        if granted { open() }
    }

    /// Polls while the welcome sheet is up so it reacts as soon as access is granted.
    func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { AccessGate.shared.refresh() }
        }
    }

    private func open() {
        pollTimer?.invalidate(); pollTimer = nil
        guard !isOpen else { return }
        isOpen = true
        let w = waiters; waiters = []
        w.forEach { $0() }
    }
}

/// First-launch sheet: one decision about file access.
struct AccessWelcomeSheet: View {
    let gate = AccessGate.shared
    private let guide = AccessGuide.shared
    @State private var iconProbe = ScreenRectProbe()

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 80, height: 80)
                .background(ScreenRectReader(probe: iconProbe))
                // The icon has flown off to System Settings; leave its outline behind.
                .opacity(guide.isActive ? 0.25 : 1)
                .animation(.easeInOut(duration: 0.3), value: guide.isActive)
            Text("Let Arbor see all your files").font(.title2.bold())
            Text("macOS asks separately before an app can open Desktop, Documents, Downloads, cloud drives and other protected places. Turn on Full Disk Access once and Arbor can browse and search everything without those prompts.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Label("Click Grant Access. System Settings opens with Arbor’s icon next to it.", systemImage: "1.circle")
                Label("Drag the icon into the list.", systemImage: "2.circle")
                Label("If macOS offers Quit & Reopen, click it.", systemImage: "3.circle")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

            if guide.isActive {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for access…").font(.callout).foregroundStyle(.secondary)
                }
                .transition(.opacity)
            }

            HStack {
                Button("Continue Without") { guide.stop(); gate.continueWithout() }
                    .help("Arbor will skip protected folders in the index; macOS asks when you open one")
                Spacer()
                if guide.isActive {
                    Button("Relaunch Arbor") { FullDiskAccess.relaunch() }
                        .help("Already turned it on? macOS applies it when Arbor reopens")
                }
                Button(guide.isActive ? "Show Again" : "Grant Access") {
                    AccessGuide.shared.start(from: iconProbe.screenRect)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .animation(.easeInOut(duration: 0.2), value: guide.isActive)
        .onAppear { gate.startPolling() }
        .interactiveDismissDisabled()
    }
}
