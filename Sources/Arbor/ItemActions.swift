import AppKit
import ArborCore
import SwiftUI
import UniformTypeIdentifiers

/// Finder-style item actions: Open in Finder, Open With, Duplicate, Make Alias, Compress.
extension FileOps {
    /// Opens the folder itself in a Finder window (unlike `reveal`, which selects it in its parent).
    static func openInFinder(_ folder: URL) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
    }

    /// Apps that can open `url`, default app first.
    static func applications(toOpen url: URL) -> [URL] {
        let all = NSWorkspace.shared.urlsForApplications(toOpen: url)
        let def = NSWorkspace.shared.urlForApplication(toOpen: url)
        var seen = Set<String>()
        return ([def].compactMap { $0 } + all).filter { seen.insert($0.path).inserted }
    }

    static func open(_ urls: [URL], with app: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { Task { @MainActor in present(error) } }
        }
    }

    /// "name copy.ext", "name copy 2.ext", … next to each item, copied in the background.
    static func duplicate(_ urls: [URL]) {
        guard let first = urls.first else { return }
        var taken = Set<String>()
        let jobs = urls.map { url in
            let dest = FileNaming.duplicateURL(for: url, taken: taken)
            taken.insert(dest.path)
            return TransferJob(source: url, destination: dest)
        }
        TransferManager.shared.run(jobs, kind: .copy, title: jobs.count == 1
            ? "Duplicating “\(first.lastPathComponent)”" : "Duplicating \(jobs.count) items",
            recordAs: .duplicate)
    }

    /// Finder alias files ("name alias") next to each item.
    static func makeAlias(_ urls: [URL]) {
        var sources: [URL] = []
        var created: [URL] = []
        for url in urls {
            let dest = FileNaming.uniqueURL(in: url.deletingLastPathComponent(), base: url.lastPathComponent, ext: "") { base, n in
                n == 1 ? "\(base) alias" : "\(base) alias \(n)"
            }
            if perform({
                let data = try url.bookmarkData(options: .suitableForBookmarkFile,
                                                includingResourceValuesForKeys: nil, relativeTo: nil)
                try URL.writeBookmarkData(data, to: dest)
            }) {
                sources.append(url)
                created.append(dest)
            }
        }
        if !created.isEmpty {
            TrailManager.shared.record(.alias(sources: sources, created: created))
        }
    }

    /// Zips with `ditto` in the background: one item → "name.zip"; several → "Archive.zip"
    /// containing them at its top level (Finder's behaviour).
    static func compress(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let single = urls.count == 1
        let base = single ? first.lastPathComponent : "Archive"
        let target = FileNaming.uniqueURL(in: first.deletingLastPathComponent(), base: base, ext: "zip") { base, n in
            n == 1 ? base : "\(base) \(n)"
        }
        let title = "Compressing " + (single ? "“\(base)”" : "\(urls.count) items")
        TransferManager.shared.runTask(title: title, onSuccess: {
            TrailManager.shared.record(.compress(sources: urls, archive: target))
        }) { flag in
            if single {
                try Ditto.run(["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, target.path], output: target, flag: flag)
                return
            }
            // Stage clones of the items in a temp folder so they sit at the archive root.
            let fm = FileManager.default
            let stage = fm.temporaryDirectory.appendingPathComponent("arbor-zip-\(UUID().uuidString)")
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stage) }
            for url in urls {
                try FileTransferEngine.copy(url, to: stage.appendingPathComponent(url.lastPathComponent), flag: flag) { _ in }
            }
            try Ditto.run(["-c", "-k", "--sequesterRsrc", stage.path, target.path], output: target, flag: flag)
        }
    }
}

enum Ditto {
    /// Written once by the reader before `drained.leave()`, read after `drained.wait()`.
    private final class StderrBox: @unchecked Sendable { var data = Data() }

    /// Runs /usr/bin/ditto synchronously (call off the main thread); removes `output` if cancelled.
    static func run(_ args: [String], output: URL, flag: CancelFlag) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        try p.run()
        // Read stderr while ditto runs: it writes a line per unreadable file, and once the
        // pipe's buffer (64 KB) fills, ditto blocks on the write and never exits.
        let stderr = StderrBox()
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            stderr.data = err.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }
        while p.isRunning {
            if flag.isCancelled {
                p.terminate()
                p.waitUntilExit()
                drained.wait()
                try? FileManager.default.removeItem(at: output)
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        drained.wait()
        guard p.terminationStatus != 0 else { return }
        let msg = String(data: stderr.data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        throw NSError(domain: "Arbor", code: Int(p.terminationStatus), userInfo: [
            NSLocalizedDescriptionKey: msg.isEmpty ? "Compressing failed." : msg,
        ])
    }
}

/// "Open With ▸" submenu: apps that can open the clicked item, default first.
struct OpenWithMenu: View {
    let targets: [URL]
    let item: FileItem

    var body: some View {
        let apps = FileOps.applications(toOpen: item.url)
        Menu("Open With") {
            ForEach(Array(apps.enumerated()), id: \.element) { i, app in
                Button {
                    FileOps.open(targets, with: app)
                } label: {
                    Label {
                        Text(FileManager.default.displayName(atPath: app.path) + (i == 0 ? " (default)" : ""))
                    } icon: {
                        Image(nsImage: FileIconCache.icon(for: app))
                    }
                }
                if i == 0, apps.count > 1 { Divider() }
            }
            if apps.isEmpty { Text("No Applications") }
            Divider()
            Button("Other…") { chooseApp() }
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let app = panel.url else { return }
        FileOps.open(targets, with: app)
    }
}
