import AppKit
import ArborCore
import SwiftUI

/// Makes a pane header a drag handle: drag moves the pane together with the panes
/// opened from it; ⌥-drag moves only this pane. Positions are offsets from the
/// automatic layout (see `CanvasModel.manualOffsets`).
struct PaneDragHandle: ViewModifier {
    let model: CanvasModel
    let id: PaneID
    @ViewState private var last: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(
                // Global space: the header itself is scaled by the canvas zoom.
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .onChanged { v in
                        if model.draggingPane != id {
                            model.draggingPane = id
                            model.activePane = id
                            last = .zero
                        }
                        let delta = CGSize(width: (v.translation.width - last.width) / model.zoom,
                                           height: (v.translation.height - last.height) / model.zoom)
                        last = v.translation
                        model.movePane(id, by: delta, alone: NSEvent.modifierFlags.contains(.option))
                    }
                    .onEnded { _ in
                        model.draggingPane = nil
                        last = .zero
                    }
            )
    }
}

extension View {
    func paneDragHandle(model: CanvasModel, id: PaneID) -> some View {
        modifier(PaneDragHandle(model: model, id: id))
    }
}

/// Resize handles on a pane's right edge, bottom edge and bottom-right corner,
/// with the system window-resize cursors. Double-click a handle to return to the
/// automatic size. Sizes are canvas points (see `CanvasModel.customSizes`).
struct PaneResizeHandles: ViewModifier {
    let model: CanvasModel
    let id: PaneID
    @ViewState private var startSize: CGSize?

    private enum Edge { case right, bottom, corner }
    /// Handle thickness; half of it sits outside the pane so it's easy to grab.
    private let grip: CGFloat = 8

    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                handle(.right)
                    .frame(width: grip)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .offset(x: grip / 2)
                handle(.bottom)
                    .frame(height: grip)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .offset(y: grip / 2)
                handle(.corner)
                    .frame(width: 18, height: 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .offset(x: grip / 2, y: grip / 2)
            }
        }
    }

    private func handle(_ edge: Edge) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: position(edge)))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { v in
                        let start = startSize ?? model.paneSize(id)
                        if startSize == nil {
                            startSize = start
                            model.draggingPane = id   // turns off layout animation while resizing
                            model.activePane = id
                        }
                        let dx = edge == .bottom ? 0 : v.translation.width / model.zoom
                        let dy = edge == .right ? 0 : v.translation.height / model.zoom
                        model.resizePane(id, to: CGSize(width: start.width + dx, height: start.height + dy))
                    }
                    .onEnded { _ in
                        startSize = nil
                        model.draggingPane = nil
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.resetSize(id) })
            .help("Drag to resize. Double-click to reset.")
    }

    private func position(_ edge: Edge) -> FrameResizePosition {
        switch edge {
        case .right: .trailing
        case .bottom: .bottom
        case .corner: .bottomTrailing
        }
    }
}

extension View {
    func paneResizeHandles(model: CanvasModel, id: PaneID) -> some View {
        modifier(PaneResizeHandles(model: model, id: id))
    }
}
