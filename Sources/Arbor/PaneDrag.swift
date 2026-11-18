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
            .onHover { inside in
                if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
            }
    }
}

extension View {
    func paneDragHandle(model: CanvasModel, id: PaneID) -> some View {
        modifier(PaneDragHandle(model: model, id: id))
    }
}
