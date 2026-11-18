# Arbor

A free, open-source macOS file manager built on an **infinite canvas**.
Every folder you open becomes a pane, linked to the folder it came from by a
coloured branch line, so your browsing path stays visible as a graph.

Native Swift + SwiftUI, macOS 15+. MIT licensed.

## Build (no Xcode needed)

```sh
make test   # run the core test suite (swift-testing)
make app    # build build/Arbor.app
make run    # build and open it
```

Only the Command Line Tools are required. Notes on that setup:
- `@State` is replaced by `@ViewState` (`Sources/Arbor/ViewState.swift`) because
  the SwiftUI macro plugin ships only with Xcode.
- `Scripts/test.sh` passes the swift-testing framework and macro plugin paths.

## Using it
- Click a folder: opens it as a new linked pane to the right; other open panes stay.
- ⌥-click a folder: opens it and replaces this pane's other children (column-browser style).
- ⌘-click / ⇧-click: change the selection only.
- Drag or scroll the empty canvas to pan; pinch or ⌘-scroll to zoom; ⌘9 fits all panes.
- Sidebar click replaces the canvas; ⌘-click adds another root.
- Per-pane filter: `report .pdf >10mb <500kb /folder`.
- Space: Quick Look. ⌥Space, a pane's Preview button, or "Preview in Pane": show the selected file as a preview pane on the canvas.

See `docs/PLAN.md` for the roadmap and `LOG.md` for the development log.
