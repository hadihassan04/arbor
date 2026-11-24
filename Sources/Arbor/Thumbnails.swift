import AppKit
import ArborCore
import QuickLookThumbnailing
import SwiftUI

/// Identifies one generated thumbnail: a file version at a pixel size.
struct ThumbnailKey: Hashable, Sendable {
    let url: URL
    let modified: Date?
    /// Requested edge length in pixels, rounded up to a bucket so a size slider
    /// doesn't create a new thumbnail for every point.
    let pixels: Int
    /// NSCache key, built once (views look the thumbnail up on every render).
    fileprivate let cacheKey: String

    init(url: URL, modified: Date?, points: CGFloat, scale: CGFloat) {
        self.url = url
        self.modified = modified
        let px = max(16, points * max(scale, 1))
        pixels = Int((px / Self.bucket).rounded(.up) * Self.bucket)
        cacheKey = "\(url.path)|\(modified?.timeIntervalSinceReferenceDate ?? 0)|\(pixels)"
    }

    private static let bucket: CGFloat = 64
}

/// Generates file thumbnails with Quick Look, off the main thread, and caches them in
/// memory by (url, modification date, pixel size). Files Quick Look has no thumbnail
/// for are remembered too, so they aren't asked for again; views show the file's
/// Finder icon for those.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private final class Entry {
        let image: NSImage?
        init(_ image: NSImage?) { self.image = image }
    }

    private let cache: NSCache<NSString, Entry> = {
        let c = NSCache<NSString, Entry>()
        c.countLimit = 3000
        c.totalCostLimit = 300 * 1024 * 1024
        return c
    }()

    /// A finished lookup: `.some(nil)` means "no thumbnail, use the icon".
    func cached(_ key: ThumbnailKey) -> NSImage?? {
        cache.object(forKey: key.cacheKey as NSString).map { $0.image }
    }

    /// The thumbnail for `key`, generating it if needed. Returns nil when Quick Look
    /// has none, or when the calling task was cancelled (e.g. the cell scrolled away).
    func thumbnail(for key: ThumbnailKey) async -> NSImage? {
        if let hit = cached(key) { return hit }
        let image = await Self.generate(key)
        // A cancelled request comes back empty; don't remember that as "no thumbnail".
        if image == nil && Task.isCancelled { return nil }
        let cost = image.map { $0.bytesPerRow * $0.height } ?? 64
        cache.setObject(Entry(image.map { NSImage(cgImage: $0, size: .zero) }), forKey: key.cacheKey as NSString, cost: cost)
        return cached(key) ?? nil
    }

    /// Drops everything (e.g. on memory pressure; NSCache also evicts by itself).
    func removeAll() { cache.removeAllObjects() }

    /// Asks Quick Look for a real thumbnail (not a generic icon). The request is cancelled
    /// along with the calling task.
    private nonisolated static func generate(_ key: ThumbnailKey) async -> CGImage? {
        let side = CGFloat(key.pixels)
        let request = QLThumbnailGenerator.Request(
            fileAt: key.url, size: CGSize(width: side, height: side), scale: 1,
            representationTypes: .thumbnail)
        let box = UncheckedBox(request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
                // Quick Look calls this exactly once, also with an error when cancelled.
                QLThumbnailGenerator.shared.generateBestRepresentation(for: box.value) { rep, _ in
                    cont.resume(returning: rep?.cgImage)
                }
            }
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(box.value)
        }
    }
}

/// Carries a non-Sendable Quick Look request into the cancellation handler.
private final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// A file's thumbnail at `size` points, fitted into a square. Shows the Finder icon
/// right away and swaps in the Quick Look thumbnail when it arrives. The request runs
/// only while the view is on screen: lazy stacks/grids remove off-screen views, which
/// cancels their task.
struct FileThumbnail: View {
    let item: FileItem
    let size: CGFloat
    @Environment(\.displayScale) private var displayScale
    /// Last thumbnail delivered to this view (kept while a new size loads, to avoid flicker).
    @ViewState private var loaded: (url: URL, image: NSImage?)?

    /// Folders and packages (apps, bundles) show their icon; their Quick Look
    /// "thumbnail" is that icon anyway, and custom folder icons only come from NSWorkspace.
    private var wantsThumbnail: Bool { !item.isDirectory }

    private var key: ThumbnailKey {
        ThumbnailKey(url: item.url, modified: item.dateModified, points: size, scale: displayScale)
    }

    var body: some View {
        content
            .frame(width: size, height: size)
            .task(id: wantsThumbnail ? key : nil) {
                guard wantsThumbnail else { return }
                let key = self.key
                if let hit = ThumbnailCache.shared.cached(key) { loaded = (key.url, hit); return }
                let image = await ThumbnailCache.shared.thumbnail(for: key)
                guard !Task.isCancelled else { return }
                loaded = (key.url, image)
            }
    }

    @ViewBuilder private var content: some View {
        if let image = currentImage {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: max(2, size / 40), style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: max(2, size / 40), style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.18), radius: size > 40 ? 2 : 0.5, y: size > 40 ? 1 : 0)
                .padding(size > 40 ? 3 : 1)
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        }
    }

    /// The thumbnail to show now: from the cache for the exact size if present,
    /// otherwise the last one delivered for this file.
    private var currentImage: NSImage? {
        guard wantsThumbnail else { return nil }
        if let hit = ThumbnailCache.shared.cached(key) { return hit }
        if let loaded, loaded.url == item.url { return loaded.image }
        return nil
    }
}
