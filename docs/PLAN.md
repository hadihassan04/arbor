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
  TreeLayout, BranchPalette
  WorkspaceSnapshot      Codable workspaces/session (graph, pane state, manual offsets)
  FolderComparer, DuplicateFinder, BatchRenamer   (engines; UI pending)
  Index/                 IndexStore (SQLite FTS), Indexer, FileWatcher (FSEvents),
                         SearchQuery, IndexService
Sources/Arbor            the app (SwiftUI + AppKit)
  ArborApp, ContentView, SidebarView, StatusBar, Menus, SettingsView, AppSettings
  CanvasModel, CanvasView (screen-space background, equatable pane layer), PaneDrag
  PaneState, PaneView, KeyboardNav, QuickLook, DragDrop, Transfers*, FolderWatch,
  FileOps, ItemActions
  PreviewState, PreviewPaneView (native previews, see docs/previews.md)
  Search (index + results panel), Workspaces, SystemIntegration (URL scheme,
  Services, session), FullDiskAccess (AccessGate + welcome sheet), ViewState
Tests/ArborCoreTests     swift-testing (70 tests)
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
- [x] Full Disk Access: first-launch gate + welcome sheet, Settings › Privacy;
      stable code signing so grants survive rebuilds

### Next
- [ ] UI for Compare Folders (select two panes → diff view, copy across)
- [ ] UI for Find Duplicates (scan a pane/root → groups → trash extras)
- [ ] UI for Batch Rename (rules editor with live preview)
- [ ] Shelf (temporary holding area), Tags (Finder tags) in sidebar
- [ ] Per-pane views: grid / gallery / tree
- [ ] ⌘K command palette; folder sizes; Git status badges
- [ ] Manual QA pass of: drag & drop, pane dragging, previews under zoom,
      Services, arbor://, default viewer, first-launch Full Disk Access flow
- [ ] App icon, signed/notarised release build, CI (GitHub Actions: build + test)

### Known issues
- Previews: AppKit-backed previews (PDF/text/Quick Look) look soft above 100 % zoom
  until redrawn; scrolling over an image preview does nothing; renamed/trashed
  previewed files don't update their pane; the 4 most recent previews stay live
  even off-screen.
- Copy/move badge during a drag reflects only the first file; byte progress rarely
  shows for same-disk (APFS clone) copies.
- A very busy folder reloads its pane about every 150 ms.
- Index: no resume after a crash mid-crawl; no handling of unmount/remount.

### Later
- Folder sync & versioned (encrypted) backup, SFTP drives, archive browsing,
  image/audio conversion, terminal pane, catalog of disconnected drives,
  eject-before-sleep helper, localisation.

## Work split (agents)
Agents work in isolated git worktrees on disjoint files and report back; the
lead merges, builds, tests and commits. Agents must not send synthetic
keystrokes/clicks while the user is at the machine.
Progress is recorded in `LOG.md`.
