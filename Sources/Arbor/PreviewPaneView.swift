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
    private var accent: Color { model.color(of: preview.id) }
    private var isPinned: Bool { model.graph[preview.id]?.isPinned ?? false }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(accent.opacity(isActive ? 1 : 0.55), lineWidth: isActive ? 2.5 : 1.5)
        )
        .shadow(color: .black.opacity(isActive ? 0.22 : 0.12), radius: 3, y: 1)
        .simultaneousGesture(TapGesture().onEnded { model.activatePreview(preview.id) })
        .contextMenu { PreviewMenu(model: model, preview: preview) }
        .background(PaneWindowBridge(model: model))
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 2) {
            Button { model.close(preview.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.paneHeader)
                .help("Close preview")
            Button { model.setPinned(preview.id, !isPinned) } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
            }
            .buttonStyle(.paneHeader)
            .help(isPinned ? "Unpin: follow the selection again" : "Pin: keep this preview when the selection changes")
            Spacer(minLength: 0)
            Image(nsImage: NSWorkspace.shared.icon(forFile: preview.url.path))
                .resizable().frame(width: 18, height: 18)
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
            if let image = preview.image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(6)
            } else {
                placeholder
            }
        } else if model.showsLive(preview) {
            ZStack {
                PreviewHost(preview: preview, revision: preview.viewRevision) {
                    model.activatePreview(preview.id)
                }
                if preview.isLoading && preview.kind != .quickLook { ProgressView().controlSize(.small) }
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
        Image(nsImage: NSWorkspace.shared.icon(forFile: preview.url.path))
            .resizable()
            .frame(width: 96, height: 96)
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
