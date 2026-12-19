import AppKit
import ArborCore
import SwiftUI

/// A file preview on the canvas: header like a folder pane, then the content.
/// AppKit-backed content is swapped for a static snapshot when the canvas says so
/// (low zoom, zoom gesture, too many live previews); see `CanvasModel.showsLive`.
struct PreviewPaneView: View {
    let model: CanvasModel
    let preview: PreviewState

    private var isActive: Bool { model.activePane == preview.id }
    private var isPinned: Bool { model.graph[preview.id]?.isPinned ?? false }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
        }
        .paneCard(accent: model.color(of: preview.id), isActive: isActive)
        .simultaneousGesture(TapGesture().onEnded {
            model.activatePreview(preview.id)
            if TrailManager.shared.isPopoverPresented {
                TrailManager.shared.dismissPopover()
            }
        })
        .contextMenu { PreviewMenu(model: model, preview: preview) }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 2) {
            Button { model.close(preview.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.paneHeader)
                .help("Close preview")
            Button { model.setPinned(preview.id, !isPinned) } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.paneHeader)
            .help(isPinned ? "Unpin: follow the selection again" : "Pin: keep this preview when the selection changes")
            Spacer(minLength: 0)
            FileIcon(url: preview.url, size: 18)
            Text(preview.title).font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(preview.info).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            Button { NSWorkspace.shared.open(preview.url) } label: { Image(systemName: "arrow.up.forward.app") }
                .buttonStyle(.paneHeader)
                .help("Open in default app")
            Button { FileOps.reveal([preview.url]) } label: { Image(systemName: "folder") }
                .buttonStyle(.paneHeader)
                .help("Show in Finder")
        }
        .padding(.horizontal, 10)
        .frame(height: Metrics.headerHeight)
        .paneDragHandle(model: model, id: preview.id)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let error = preview.error {
            ContentUnavailableView("Can't Preview", systemImage: "eye.slash", description: Text(error))
        } else if preview.kind == .image {
            ZStack {
                if let image = preview.image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(6)
                        .id(preview.url)
                        .transition(.opacity)
                } else {
                    placeholder
                        .transition(.opacity)
                }
            }
            .animation(ArborMotion.viewSwitch, value: preview.url)
            .animation(ArborMotion.viewSwitch, value: preview.image != nil)
        } else if model.showsLive(preview) {
            if preview.kind == .media {
                VStack(spacing: 0) {
                    MediaSurfaceView(model: model, preview: preview)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    MediaControlsBar(preview: preview)
                }
            } else {
                ZStack {
                    PreviewHost(preview: preview, revision: preview.viewRevision) {
                        model.activatePreview(preview.id)
                    }
                    if preview.isLoading && preview.kind != .quickLook { ProgressView().controlSize(.small) }
                }
            }
        } else if let snap = preview.snapshot {
            Image(nsImage: snap)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        FileIcon(url: preview.url, size: 96)
            .opacity(0.8)
    }
}

/// Hosts the preview's cached AppKit view. The view outlives this container, so
/// leaving and re-entering live mode keeps scroll position and loaded content.
private struct PreviewHost: NSViewRepresentable {
    let preview: PreviewState
    /// Changes when the live view is replaced, to trigger `updateNSView`.
    let revision: Int
    let onClick: @MainActor () -> Void

    func makeNSView(context: Context) -> Container {
        let c = Container()
        c.onClick = onClick
        let click = NSClickGestureRecognizer(target: c, action: #selector(Container.clicked))
        click.delaysPrimaryMouseButtonEvents = false
        click.buttonMask = 0x3 // left and right
        c.addGestureRecognizer(click)
        c.adopt(preview.liveView)
        return c
    }

    func updateNSView(_ c: Container, context: Context) {
        c.onClick = onClick
        c.adopt(preview.liveView)
    }

    final class Container: NSView {
        var onClick: (@MainActor () -> Void)?

        func adopt(_ view: NSView?) {
            for sub in subviews where sub !== view { sub.removeFromSuperview() }
            guard let view, view.superview !== self else { return }
            view.removeFromSuperview()
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }

        @objc func clicked() { onClick?() }

        /// Size changes (pane resize, settings) re-wrap text here, during layout,
        /// so NSTextView never has to resize itself while drawing.
        override func layout() {
            super.layout()
            for sub in subviews where sub.frame != bounds { sub.frame = bounds }
            if let scroll = subviews.first as? NSScrollView, let tv = scroll.documentView as? NSTextView {
                PreviewState.ensureTextLayout(tv)
            }
        }
    }
}

/// Context menu of a preview pane.
struct PreviewMenu: View {
    let model: CanvasModel
    let preview: PreviewState

    var body: some View {
        let pinned = model.graph[preview.id]?.isPinned ?? false
        Button("Open") { NSWorkspace.shared.open(preview.url) }
        Button("Quick Look") {
            model.activatePreview(preview.id)
            QuickLook.present()
        }
        Button("Show in Finder") { FileOps.reveal([preview.url]) }
        Button("Copy Path") { FileOps.copyPaths([preview.url]) }
        Divider()
        Button(pinned ? "Unpin Preview" : "Pin Preview") { model.setPinned(preview.id, !pinned) }
        Button("Reload Preview") { preview.reload() }
        if model.isResized(preview.id) { Button("Reset Size") { model.resetSize(preview.id) } }
        Button("Close Preview") { model.close(preview.id) }
    }
}

/// Video/audio preview surface with click-to-play/pause and a center play/pause badge.
private struct MediaSurfaceView: View {
    let model: CanvasModel
    let preview: PreviewState
    @ViewState private var hovering = false

    private var showBadge: Bool {
        !preview.isLoading && (!preview.isPlaying || hovering)
    }

    var body: some View {
        ZStack {
            if preview.hasVideo {
                PreviewHost(
                    preview: preview,
                    revision: preview.viewRevision,
                    onClick: { model.activatePreview(preview.id) }
                )
            } else {
                FileIcon(url: preview.url, size: 96)
                    .opacity(0.8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Captures left-clicks above AVPlayerView so internal AVKit recognizers
            // can't swallow play/pause taps.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    model.activatePreview(preview.id)
                    preview.togglePlayback()
                }
                .onHover { hovering = $0 }

            if showBadge {
                Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: preview.isPlaying ? 0 : 2)
                    .frame(width: 56, height: 56)
                    .background(.black.opacity(0.48), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }

            if preview.isLoading { ProgressView().controlSize(.small) }
        }
        .animation(.easeOut(duration: 0.16), value: showBadge)
        .animation(.easeOut(duration: 0.16), value: preview.isPlaying)
    }
}

/// Persistent transport bar for audio/video previews. Rendered in SwiftUI below the
/// video surface so controls never auto-hide when hovered inside a transformed canvas.
private struct MediaControlsBar: View {
    let preview: PreviewState
    @ViewState private var scrubbing: Double?

    private var displayedTime: Double { scrubbing ?? preview.currentTime }

    var body: some View {
        HStack(spacing: 8) {
            Button { preview.togglePlayback() } label: {
                Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.paneHeader)
            .focusable(false)
            .help(preview.isPlaying ? "Pause (Space)" : "Play (Space)")

            Text(Self.formatTime(displayedTime))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 36, alignment: .trailing)

            Slider(
                value: Binding(
                    get: { displayedTime },
                    set: { value in
                        scrubbing = value
                        preview.seek(to: value)
                    }
                ),
                in: 0...max(preview.duration, 0.01),
                onEditingChanged: { editing in
                    if !editing { scrubbing = nil }
                }
            )
            .controlSize(.small)
            .disabled(preview.duration <= 0)

            Text(Self.formatTime(preview.duration))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 36, alignment: .leading)

            Button { preview.toggleMute() } label: {
                Image(systemName: preview.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.paneHeader)
            .focusable(false)
            .help(preview.isMuted ? "Unmute" : "Mute")
        }
        .padding(.horizontal, 10)
        .frame(height: Metrics.mediaControlsHeight)
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}
