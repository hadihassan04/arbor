import AppKit
import ArborCore
import CryptoKit
import Foundation
import Observation

/// Keeps Arbor up to date from the GitHub releases of hadihassan04/arbor, without any dialogs.
///
/// Checks shortly after launch and every few hours. A release needs an `Arbor-<version>.zip`
/// (the zipped Arbor.app) attached. With "Automatically install updates" on (the default) the
/// zip downloads in the background and the new version replaces this one when Arbor quits;
/// the sidebar shows a restart button once it is ready. With it off, the sidebar shows a
/// download button instead and nothing downloads until it is clicked.
@MainActor @Observable
final class Updater {
    static let shared = Updater()

    static let repo = "hadihassan04/arbor"
    private static let checkInterval: TimeInterval = 6 * 60 * 60

    enum Phase: Equatable {
        case idle
        case checking
        /// A newer release exists and is waiting for the user to start the download.
        case available(AppRelease)
        case downloading(AppRelease, progress: Double)
        /// Unpacked, verified and waiting in `stagedApp` to replace this copy.
        case ready(AppRelease)
    }

    private(set) var phase: Phase = .idle
    private(set) var lastChecked: Date?
    private(set) var lastError: String?
    /// The download was started from the sidebar button, so its progress is shown there.
    private(set) var downloadIsManual = false

    let currentVersion = AppVersion(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") ?? AppVersion("0")!

    @ObservationIgnored private var stagedApp: URL?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var relaunchAfterInstall = false

    static var autoInstall: Bool { AppSettings.bool(.autoInstallUpdates, default: true) }

    /// Only a real Arbor.app in a folder we can write to can replace itself. Not `swift run`,
    /// not a copy running from the disk image or App Translocation, not a dev build in build/.
    let isSupported: Bool = {
        let app = Bundle.main.bundleURL
        let parent = app.deletingLastPathComponent()
        return app.pathExtension == "app"
            && !app.path.contains("/AppTranslocation/")
            && parent.lastPathComponent != "build"
            && FileManager.default.isWritableFile(atPath: parent.path)
    }()

    nonisolated private static var updatesFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Arbor/Updates", isDirectory: true)
    }

    private init() {}

    func start() {
        // A previous update's leftovers (or a staged copy that is no longer newer).
        try? FileManager.default.removeItem(at: Self.updatesFolder)
        guard isSupported else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.check() }
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { _ in
            MainActor.assumeIsolated { Updater.shared.check() }
        }
    }

    // MARK: Checking

    func check() {
        guard isSupported, task == nil else { return }
        if case .downloading = phase { return }
        let previous = phase
        if case .idle = phase { phase = .checking }
        task = Task {
            defer { task = nil }
            do {
                let release = try await Self.fetchLatest(currentVersion: currentVersion)
                lastChecked = Date()
                lastError = nil
                guard let release, release.version > currentVersion else {
                    if case .checking = phase { phase = .idle }
                    return
                }
                if case .ready(let staged) = previous, staged.version >= release.version {
                    phase = previous
                    return
                }
                phase = .available(release)
                if Self.autoInstall { await download(release, manual: false) }
            } catch {
                lastChecked = Date()
                lastError = error.localizedDescription
                phase = previous == .checking ? .idle : previous
            }
        }
    }

    /// The setting was switched on while a release was waiting: fetch it now.
    func autoInstallChanged() {
        if Self.autoInstall, case .available(let r) = phase, task == nil {
            task = Task { defer { task = nil }; await download(r, manual: false) }
        }
    }

    private static func fetchLatest(currentVersion: AppVersion) async throws -> AppRelease? {
        // ARBOR_UPDATE_FEED points at another releases/latest-shaped JSON, for testing.
        let feed = ProcessInfo.processInfo.environment["ARBOR_UPDATE_FEED"].flatMap(URL.init(string:))
        var req = URLRequest(url: feed ?? URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Arbor/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }   // no releases yet
        guard status == 200 else { throw UpdateError("GitHub answered \(status)") }
        return AppRelease.parse(githubJSON: data)
    }

    // MARK: Downloading

    /// Sidebar button: start the download the user asked for.
    func downloadNow() {
        guard case .available(let r) = phase, task == nil else { return }
        task = Task { defer { task = nil }; await download(r, manual: true) }
    }

    private func download(_ release: AppRelease, manual: Bool) async {
        downloadIsManual = manual
        phase = .downloading(release, progress: 0)
        do {
            let app = try await Self.fetchAndStage(release) { p in
                Task { @MainActor in
                    let u = Updater.shared
                    if case .downloading(let r, _) = u.phase, r == release { u.phase = .downloading(r, progress: p) }
                }
            }
            stagedApp = app
            phase = .ready(release)
        } catch {
            lastError = error.localizedDescription
            // Try again at the next check; until then the user can start it by hand.
            phase = .available(release)
        }
        downloadIsManual = false
    }

    /// Downloads the release zip, checks it, unpacks it and checks the app inside.
    /// Runs off the main actor; returns the unpacked Arbor.app.
    nonisolated private static func fetchAndStage(_ release: AppRelease,
                                                  progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let fm = FileManager.default
        let folder = updatesFolder.appendingPathComponent(release.version.description, isDirectory: true)
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = folder.appendingPathComponent("Arbor.zip")

        try await FileDownload(from: release.archiveURL, to: zip, progress: progress).run()

        if let expected = release.archiveSHA256 {
            let digest = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            guard hex == expected else { throw UpdateError("The download didn\u{2019}t match its checksum") }
        }

        let unpacked = folder.appendingPathComponent("unpacked", isDirectory: true)
        try await runTool("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        try? fm.removeItem(at: zip)
        let items = try fm.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
        guard let app = items.first(where: { $0.pathExtension == "app" }),
              let bundle = Bundle(url: app),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              let v = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init),
              v == release.version
        else { throw UpdateError("The download doesn\u{2019}t contain Arbor \(release.version)") }
        // Catches a damaged or tampered bundle (the signature seals every file).
        try await runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        // URLSession doesn't quarantine, but strip it in case something else added it.
        try? await runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        return app
    }

    nonisolated private static func runTool(_ path: String, _ args: [String]) async throws {
        try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                throw UpdateError("\((path as NSString).lastPathComponent) failed (\(p.terminationStatus))")
            }
        }.value
    }

    // MARK: Installing

    /// Sidebar button: quit, swap in the new version and open it again.
    func restartToUpdate() {
        guard case .ready = phase else { return }
        relaunchAfterInstall = true
        NSApp.terminate(nil)
    }

    /// Called from `applicationWillTerminate`. Hands the swap to a small shell script that waits
    /// for this process to exit, so the bundle isn't replaced while it is still running.
    /// Without "Automatically install updates" a staged update only installs through the button.
    func installOnQuit() {
        guard case .ready = phase, let staged = stagedApp,
              relaunchAfterInstall || Self.autoInstall else { return }
        let script = """
        pid="$1"; new="$2"; dest="$3"; relaunch="$4"
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        old="$dest.old-$$"
        if mv "$dest" "$old"; then
          if mv "$new" "$dest"; then rm -rf "$old"; else mv "$old" "$dest"; fi
        fi
        rm -rf "$(dirname "$(dirname "$new")")"
        [ "$relaunch" = 1 ] && open "$dest"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "arbor-update",
                       String(ProcessInfo.processInfo.processIdentifier), staged.path,
                       Bundle.main.bundleURL.path, relaunchAfterInstall ? "1" : "0"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// One file download with byte progress, saved to `destination`.
private final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let source: URL
    private let destination: URL
    private let progress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?
    private var lastReported = -1.0

    init(from source: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.source = source
        self.destination = destination
        self.progress = progress
    }

    func run() async throws {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            continuation = c
            session.downloadTask(with: source).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        if p - lastReported >= 0.01 || p >= 1 { lastReported = p; progress(p) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is deleted when this returns, so move it now.
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { moveError = UpdateError("The download failed (\(status))"); return }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch { moveError = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let e = error ?? moveError { continuation?.resume(throwing: e) } else { continuation?.resume() }
        continuation = nil
    }
}
