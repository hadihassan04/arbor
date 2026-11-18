import AppKit
import SwiftUI

/// Full Disk Access: one grant in System Settings instead of a prompt per protected
/// folder (Desktop, Documents, Downloads, cloud storage, other apps' data, …).
/// macOS has no API to request it; the user toggles it in Privacy & Security.
@MainActor
enum FullDiskAccess {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// Probes files that are only readable with Full Disk Access.
    static var isGranted: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let probes = [
            "\(home)/Library/Application Support/com.apple.TCC/TCC.db",
            "\(home)/Library/Safari/CloudTabs.db",
            "\(home)/Library/Containers/com.apple.stocks",
        ]
        for path in probes where FileManager.default.fileExists(atPath: path) {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            if isDir.boolValue {
                if (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil { return true }
            } else if let h = FileHandle(forReadingAtPath: path) {
                try? h.close()
                return true
            }
            return false // probe exists but is unreadable: not granted
        }
        return false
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
                    Button("Open Settings…") { FullDiskAccess.openSettings() }
                        .buttonStyle(.borderedProminent)
                    Button { dismissed = true } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Hide (available later in Settings › Privacy)")
                }
                .padding(12)
                .frame(maxWidth: 720)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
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
                    Button("Open Privacy Settings…") { FullDiskAccess.openSettings() }
                    Button("Show Arbor in Finder") { FullDiskAccess.revealApp() }
                    Button("Check Again") { granted = FullDiskAccess.isGranted }
                }
                Text("In System Settings › Privacy & Security › Full Disk Access, turn on Arbor (or drag it into the list with +). macOS may ask you to quit and reopen Arbor.")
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
