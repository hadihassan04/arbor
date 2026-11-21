# Arbor — plan

Arbor is a free, open-source, native macOS file manager built around an
**infinite canvas of folder panes connected as a graph**. It is a clean-room
reimplementation of the *ideas* in commercial canvas file managers: no code,
assets, artwork, strings or names are copied. Behaviour is designed from
observed, user-visible functionality only.

Stack: Swift 6, SwiftUI + AppKit where needed, Swift Package Manager, macOS 15+.
Builds with Command Line Tools only (no Xcode): `make app`, `make test`, `make run`.

## Architecture

```
Sources/ArborCore        pure, testable logic (no SwiftUI)
  FileItem, DirectoryLoader, SortOrder, FilterQuery
  CanvasGraph            panes as a tree: folder + preview nodes, pinned branches
  IconGrid               pane view modes, icon grid geometry + arrow-key steps
  TreeLayout, BranchPalette
  WorkspaceSnapshot      Codable workspaces/session (graph, pane state, manual offsets)
  FolderComparer, DuplicateFinder, BatchRenamer   (engines; UI pending)
  Index/                 IndexStore (SQLite FTS), Indexer, FileWatcher (FSEvents),
                         SearchQuery, IndexService
Sources/Arbor            the app (SwiftUI + AppKit)
  ArborApp, ContentView, SidebarView, StatusBar, Menus, SettingsView, AppSettings
  CanvasModel, CanvasView (screen-space background, equatable pane layer), PaneDrag
  PaneState, PaneView, PaneIconsView (icon grid), Thumbnails (Quick Look cache),
  KeyboardNav, QuickLook, DragDrop, Transfers*, FolderWatch,
  FileOps, ItemActions
  PreviewState, PreviewPaneView (native previews, see docs/previews.md)
  Search (index + results panel), Workspaces, SystemIntegration (URL scheme,
  Services, session), FullDiskAccess (AccessGate + welcome sheet), ViewState
Tests/ArborCoreTests     swift-testing (83 tests)
```

## Status (2026-11-19)

### Done
- [x] Canvas: dotted infinite canvas, pan/zoom (smooth), tidy-tree layout, curved per-branch lines
- [x] Panes: sortable columns, filter language, selection, click = new pane / ⌥-click replace
- [x] File ops: rename, trash, new folder, duplicate, alias, compress, Open With, Open in Finder
- [x] Drag & drop between panes and Finder (move/copy, conflicts), transfers panel
- [x] Quick Look (space), keyboard navigation, type-to-select, auto-refresh (folder watching)
- [x] Preview panes: images, PDF, audio/video, text/code, Quick Look fallback (click a file, like folders); see docs/previews.md
- [x] Workspaces (save/restore, last session), Settings window
- [x] Background index (SQLite FTS + FSEvents) and toolbar search with results panel
- [x] arbor:// URL scheme, Services "Open in Arbor", default folder viewer option
- [x] Core engines (logic only): folder compare, duplicate finder, batch rename
- [x] Draggable panes (with subtree; ⌥ alone), Arrange Automatically, saved offsets
- [x] Pane views: list or icon grid (app-wide), Quick Look thumbnails (async, cached,
      cancelled off-screen), adjustable size, saved in workspaces
- [x] Full Disk Access: first-launch gate + welcome sheet, Settings › Privacy;
      stable code signing so grants survive rebuilds

### Next, known issues, later
See [`ROADMAP.md`](../ROADMAP.md).

## Work split (agents)
Agents work in isolated git worktrees on disjoint files and report back; the
lead merges, builds, tests and commits. Agents must not send synthetic
keystrokes/clicks while the user is at the machine.
Progress is recorded in `LOG.md`.
