# Arbor

A free, open-source macOS file manager built on an **infinite canvas**.
Every folder you open becomes a pane, linked to the folder it came from by a
coloured branch line, so your browsing path stays visible as a graph.

Native Swift + SwiftUI, macOS 15+. MIT licensed.

Download: [latest release](https://github.com/hadihassan04/arbor-site/releases/latest) ·
website source: [arbor-site](https://github.com/hadihassan04/arbor-site)

## Build (no Xcode needed)

```sh
make test   # run the core test suite (swift-testing)
make app    # build build/Arbor.app
make run    # build and open it
make dmg    # universal build packed into build/Arbor-<version>.dmg
```

Only the Command Line Tools are required. Notes on that setup:
- `@State` is replaced by `@ViewState` (`Sources/Arbor/ViewState.swift`) because
  the SwiftUI macro plugin ships only with Xcode.
- `Scripts/test.sh` passes the swift-testing framework and macro plugin paths.

## Using it

**Canvas**
- Click a folder: opens it as a new linked pane to the right; other open panes stay.
- ⌥-click a folder: opens it and replaces this pane's other children (column-browser style).
- Click a file (or arrow onto it): shows it in a preview pane (images, PDF, audio/video,
  text/code, and anything Quick Look can render; system frameworks only).
- Drag a pane's header to move it with the panes opened from it; ⌥-drag moves just that pane.
  **Arrange Automatically** (⌥⌘L) resets the layout.
- Drag a pane's right edge, bottom edge or corner to resize it; double-click the edge
  (or right-click › Reset Size) to go back to the automatic size. Sizes are saved with workspaces.
- Drag or scroll the empty canvas to pan; pinch or ⌘-scroll to zoom; ⌘9 fits all panes.
- Sidebar click replaces the canvas; ⌘-click adds another root.

**Views**
- Panes show folders as a **list** or as **icons** (a grid of Quick Look
  thumbnails). The choice applies to every pane: use the List/Icons switch in the
  toolbar, the View menu, or ⌘1 / ⌘2.
- Icon size: the slider next to the switch (or View › Icon Size: Small, Medium, Large,
  Extra Large). Grids reflow to each pane's width. In list mode, View › Large Icons in
  List shows small thumbnails.
- In icon mode the arrows move around the grid; → past the end of a row opens the
  selected folder, ← from the first column returns to the parent pane.
- View mode and icon size are remembered across launches.

**Files**
- ⌘/⇧-click select; ↑/↓, ←/→ move between rows and panes; type to jump to a name.
- Space: Quick Look. Return: rename. ⌘O / ⌘↓: open. ⌘⌫: move to Trash.
- Drag files between panes or to/from Finder (same disk moves, other disk copies;
  ⌥ copies, ⌘ moves). Progress shows in the transfers panel.
- Right-click: Open With, Open in Finder, Show in Finder, Duplicate, Make Alias,
  Compress, Copy Path, Preview in Pane.
- Per-pane filter: `report .pdf >10mb <500kb /folder`.

**Search**
- Toolbar search uses Arbor's own background index (SQLite, kept current with
  FSEvents): `resume .pdf`, `>100mb`, `in:~/Documents`, `modified:<7d`.

**Workspaces & settings**
- Save/restore pane arrangements from the sidebar; the last session reopens at launch.
- Settings (⌘,): what opens at launch, what a folder click does, the default folder viewer;
  pane and branch-line appearance with a live preview; the search index (folders, status,
  Rebuild, search tips); Full Disk Access.

**Full Disk Access**
- macOS asks per protected folder (Desktop, Documents, cloud drives, …) unless the
  app has Full Disk Access. On first launch Arbor offers to open the right System
  Settings page and waits; protected folders aren't touched until you decide.
- `Scripts/build-app.sh` signs with your Apple Development / Developer ID identity
  if one is installed (override with `ARBOR_SIGN_IDENTITY`), so the grant survives
  rebuilds.

See `ROADMAP.md` for what's next, `docs/PLAN.md` for architecture and status, `docs/previews.md` for the preview design and
`LOG.md` for the development log.
