import AppKit
import ArborCore
import AVFoundation
import AVKit
import ImageIO
import Observation
import PDFKit
import QuickLookThumbnailing
import Quartz
import UniformTypeIdentifiers

/// Which system renderer shows a file (see docs/previews.md).
enum PreviewContentKind: Equatable {
    case image      // ImageIO thumbnail → SwiftUI Image
    case pdf        // PDFKit PDFView
    case media      // AVKit AVPlayerView
    case text       // NSTextView, first `textLimit` bytes
    case richText   // NSTextView with RTF/RTFD
    case quickLook  // QuickLookUI QLPreviewView (catch-all)

    /// Rendered by an AppKit view (as opposed to plain SwiftUI).
    var usesNSView: Bool { self != .image }
    /// Out-of-process or video layers: show a snapshot while the canvas zoom animates.
    var freezesWhileZooming: Bool { self == .media || self == .quickLook }

    /// Fast zero-I/O detection from filename extension alone; returns nil when sniffing
    /// or filesystem content type lookup is needed off the main thread.
    static func quickDetect(_ url: URL) -> PreviewContentKind? {
        let ext = url.pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return nil }
        return classify(type, allowSniff: false)
    }

    static func detect(_ url: URL) -> PreviewContentKind {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        guard let type else { return sniffText(url) ? .text : .quickLook }
        if let known = classify(type, allowSniff: true) { return known }
        if type.conforms(to: .propertyList), sniffText(url) { return .text }
        if type.conforms(to: .data), !type.conforms(to: .archive), sniffText(url) { return .text }
        return .quickLook
    }

    private static func classify(_ type: UTType, allowSniff: Bool) -> PreviewContentKind? {
        if type.conforms(to: .gif) { return .quickLook }          // QL animates GIFs
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .audiovisualContent) { return .media }
        if type.conforms(to: .rtf) || type.conforms(to: .rtfd) || type.conforms(to: .flatRTFD) { return .richText }
        if type.conforms(to: .html) { return .quickLook }
        if type.conforms(to: .text) || type.conforms(to: .sourceCode) || type.conforms(to: .json)
            || type.conforms(to: .xml) {
            return .text
        }
        return allowSniff ? nil : nil
    }

    /// True for small-ish files whose first 4 KB look like UTF-8 text (e.g. `Makefile`, `.env`).
    private static func sniffText(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: 4096), !data.isEmpty else { return false }
        if data.contains(0) { return false }
        return String(data: data, encoding: .utf8) != nil
            || String(data: data.dropLast(3), encoding: .utf8) != nil // cut mid-character
    }
}

/// Live state of one preview pane: what file it shows, loaded content, the cached
/// AppKit view and a static snapshot used while the live view is not shown.
@MainActor @Observable
final class PreviewState {
    /// Text is laid out eagerly (see `PreviewHost.Container`), so keep it modest.
    static let textLimit = 512 * 1024

    let id: PaneID
    private(set) var url: URL
    private(set) var title: String
    private(set) var kind: PreviewContentKind
    private(set) var isLoading = false
    private(set) var error: String?
    /// Image previews: the downsampled bitmap.
    private(set) var image: NSImage?
    /// Pixel size of an image (orientation applied), for the pane's aspect ratio.
    private(set) var pixelSize: CGSize?
    /// Shown instead of the live view (low zoom, zoom gesture, live-view cap).
    private(set) var snapshot: NSImage?
    /// Short description for the header: dimensions, page count, size.
    private(set) var info = ""
    /// Bumped whenever the live view was replaced, so the host re-parents it.
    private(set) var viewRevision = 0

    @ObservationIgnored private(set) var liveView: NSView?
    @ObservationIgnored private var pdfDocument: PDFDocument?
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var text: NSAttributedString?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(id: PaneID, url: URL) {
        self.id = id
        self.url = url
        self.title = FileManager.default.displayName(atPath: url.path)
        self.kind = PreviewContentKind.quickDetect(url) ?? .quickLook
        load(delay: false)
    }

    /// Shows another file in this pane (selection moved). Loads after a short debounce.
    func retarget(_ newURL: URL) {
        guard newURL.standardizedFileURL != url.standardizedFileURL else { return }
        url = newURL
        title = FileManager.default.displayName(atPath: newURL.path)
        let newKind = PreviewContentKind.quickDetect(newURL) ?? .quickLook
        if newKind != kind { dropLiveView() }
        kind = newKind
        pixelSize = nil
        if newKind != .image { image = nil }
        snapshot = nil
        error = nil
        load(delay: true)
    }

    func reload() {
        dropLiveView()
        load(delay: false)
    }

    /// Space on an audio/video preview. Returns false for other kinds.
    func togglePlayback() -> Bool {
        guard kind == .media, let player else { return false }
        if player.timeControlStatus == .paused { player.play() } else { player.pause() }
        return true
    }

    /// Releases everything heavy. Called when the pane closes.
    func teardown() {
        loadTask?.cancel()
        loadTask = nil
        generation += 1
        dropLiveView()
        image = nil
        snapshot = nil
    }

    // MARK: Loading

    private func load(delay: Bool) {
        loadTask?.cancel()
        generation += 1
        let gen = generation, target = url, guessedKind = PreviewContentKind.quickDetect(target)
        isLoading = true
        loadTask = Task { [weak self] in
            if delay {
                try? await Task.sleep(for: .milliseconds(120))
                if Task.isCancelled { return }
            }
            await self?.loadContent(target, guessedKind: guessedKind, generation: gen)
        }
    }

    private func isCurrent(_ gen: Int) -> Bool { gen == generation && !Task.isCancelled }

    private func loadContent(_ target: URL, guessedKind: PreviewContentKind?, generation gen: Int) async {
        // Resolve exact content kind and byte size off the main thread.
        let meta = await Task.detached(priority: .userInitiated) { () -> (PreviewContentKind, Int64?) in
            (guessedKind ?? PreviewContentKind.detect(target), Self.fileSize(target))
        }.value
        guard isCurrent(gen) else { return }
        let resolvedKind = meta.0
        if resolvedKind != kind {
            dropLiveView()
            kind = resolvedKind
        }
        let byteSize = meta.1
        info = byteSize.map(Formatters.size) ?? ""
        switch resolvedKind {
        case .image:
            let decoded = await Self.decodeImageWithSize(target)
            guard isCurrent(gen) else { return }
            if let loaded = decoded.image {
                image = loaded
                pixelSize = decoded.pixelSize ?? loaded.size
                if let s = pixelSize { info = "\(Int(s.width))×\(Int(s.height))  " + info }
            } else {
                fallBackToQuickLook()
            }
        case .pdf:
            let boxed = await Task.detached(priority: .userInitiated) {
                PDFDocument(url: target).map(UncheckedBox.init)
            }.value
            guard isCurrent(gen) else { return }
            guard let doc = boxed?.value else { fallBackToQuickLook(); break }
            pdfDocument = doc
            info = "\(doc.pageCount) page\(doc.pageCount == 1 ? "" : "s")  " + info
            configureLiveView()
        case .media:
            let asset = AVURLAsset(url: target)
            let playable = (try? await asset.load(.isPlayable)) ?? false
            guard isCurrent(gen) else { return }
            guard playable else { fallBackToQuickLook(); break }
            player?.pause()
            player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            configureLiveView()
        case .text:
            let limit = Self.textLimit
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let h = try? FileHandle(forReadingFrom: target) else { return nil }
                defer { try? h.close() }
                return try? h.read(upToCount: limit)
            }.value
            guard isCurrent(gen) else { return }
            guard let data else { error = "Can't read this file."; break }
            var string = String(data: data, encoding: .utf8)
                ?? String(data: data.dropLast(3), encoding: .utf8)
                ?? String(decoding: data, as: UTF8.self)
            if (byteSize ?? 0) > Int64(limit) {
                string += "\n\n… (showing the first \(Formatters.size(Int64(limit))))"
            }
            text = NSAttributedString(string: string, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.textColor,
            ])
            configureLiveView()
        case .richText:
            let isFlatFile = target.pathExtension.lowercased() == "rtf"
            if isFlatFile {
                let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: target) }.value
                guard isCurrent(gen) else { return }
                text = data.flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
            } else {
                text = try? NSAttributedString(url: target, options: [:], documentAttributes: nil)
            }
            if text == nil { fallBackToQuickLook(); break }
            configureLiveView()
        case .quickLook:
            configureLiveView()
        }
        if isCurrent(gen) {
            isLoading = false
            if self.kind.usesNSView { requestThumbnail(gen) } // fallback until a live capture exists
        }
    }

    private func fallBackToQuickLook() {
        dropLiveView()
        kind = .quickLook
        configureLiveView()
    }

    // MARK: Live view

    /// Creates the AppKit view on first use, or points the existing one at the new content.
    private func configureLiveView() {
        switch kind {
        case .image:
            return
        case .pdf:
            let v = (liveView as? PDFView) ?? Self.makePDFView()
            v.document = pdfDocument
            install(v)
        case .media:
            let v = (liveView as? AVPlayerView) ?? Self.makePlayerView()
            v.player = player
            install(v)
        case .text, .richText:
            let scroll = (liveView as? NSScrollView).flatMap { $0.documentView is NSTextView ? $0 : nil }
                ?? Self.makeTextView()
            if let tv = scroll.documentView as? NSTextView {
                tv.textStorage?.setAttributedString(text ?? NSAttributedString())
                Self.ensureTextLayout(tv)
                tv.scrollToBeginningOfDocument(nil)
            }
            install(scroll)
        case .quickLook:
            if let v = liveView as? QLPreviewView {
                v.previewItem = url as NSURL
            } else if let v = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), style: .normal) {
                v.shouldCloseWithWindow = false
                v.autostarts = false
                v.previewItem = url as NSURL
                install(v)
            }
        }
    }

    private func install(_ v: NSView) {
        guard v !== liveView else { return }
        liveView = v
        viewRevision &+= 1
    }

    private func dropLiveView() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let ql = liveView as? QLPreviewView { ql.close() }
        if let pv = liveView as? AVPlayerView { pv.player = nil }
        if let pdf = liveView as? PDFView { pdf.document = nil }
        liveView?.removeFromSuperview()
        liveView = nil
        pdfDocument = nil
        text = nil
        viewRevision &+= 1
    }

    private static func makePDFView() -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displaysPageBreaks = true
        v.backgroundColor = .controlBackgroundColor
        return v
    }

    private static func makePlayerView() -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.showsFullScreenToggleButton = true
        return v
    }

    /// Completes text layout now (outside drawing) so the text view has its final
    /// size before it is displayed.
    static func ensureTextLayout(_ tv: NSTextView) {
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        lm.ensureLayout(for: tc)
        tv.sizeToFit()
    }

    private static func makeTextView() -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        if let tv = scroll.documentView as? NSTextView {
            tv.isEditable = false
            tv.isSelectable = true
            tv.isRichText = true
            tv.drawsBackground = false
            tv.textContainerInset = NSSize(width: 6, height: 8)
            // Lazy (non-contiguous) layout lets NSTextView resize itself from inside
            // drawRect:. Hosted in SwiftUI, that resize reaches the window's Auto Layout
            // engine during the display pass and AppKit throws (crash). Lay out eagerly.
            tv.layoutManager?.allowsNonContiguousLayout = false
            tv.isAutomaticLinkDetectionEnabled = false
        }
        return scroll
    }

    // MARK: Snapshots

    /// Captures what the live view shows right now, for in-process renderers
    /// (text: the view itself; PDF: the visible page). Out-of-process views keep
    /// their Quick Look thumbnail.
    func captureSnapshot() {
        guard let v = liveView, v.window != nil, v.bounds.width > 1, v.bounds.height > 1 else { return }
        switch kind {
        case .text, .richText:
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            let img = NSImage(size: v.bounds.size)
            img.addRepresentation(rep)
            snapshot = img
        case .pdf:
            guard let pdf = v as? PDFView, let page = pdf.currentPage else { return }
            let scale = v.window?.backingScaleFactor ?? 2
            snapshot = page.thumbnail(of: NSSize(width: v.bounds.width * scale, height: v.bounds.height * scale), for: .cropBox)
        default:
            break
        }
    }

    private func requestThumbnail(_ gen: Int) {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 560, height: 600),
                                                   scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let image = rep?.cgImage else { return }
            Task { @MainActor [weak self] in
                guard let self, self.generation == gen, self.snapshot == nil else { return }
                self.snapshot = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / scale,
                                                                     height: CGFloat(image.height) / scale))
            }
        }
    }

    // MARK: Helpers

    nonisolated private static func fileSize(_ url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
    }

    /// Reads only the image header: pixel size with EXIF orientation applied.
    nonisolated static func imagePixelSize(_ src: CGImageSource) -> CGSize? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// Decodes a display-sized bitmap and reads its header dimensions off the main thread.
    private static func decodeImageWithSize(_ url: URL) async -> (image: NSImage?, pixelSize: CGSize?) {
        let result = await Task.detached(priority: .userInitiated) { () -> (cg: CGImage?, svgData: Data?, px: CGSize?) in
            if (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .svg) == true {
                return (nil, try? Data(contentsOf: url), nil)
            }
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (nil, nil, nil) }
            let px = imagePixelSize(src)
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return (CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), nil, px)
        }.value
        if let svgData = result.svgData, let img = NSImage(data: svgData) {
            return (img, img.size)
        }
        guard let cg = result.cg else { return (nil, result.px) }
        return (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), result.px)
    }
}
