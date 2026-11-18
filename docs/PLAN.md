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
Sources/ArborCore   pure, testable logic (no SwiftUI)
  FileItem            file metadata model
  DirectoryLoader     lists a folder (async)
  SortOrder           sorting (name/size/date/kind, folders first)
  FilterQuery         per-pane filter language: text, .ext, >10mb, <500kb
  CanvasGraph         panes as a tree of nodes (root(s) → children)
  TreeLayout          positions panes on the canvas (tidy left→right tree)
  BranchPalette       colour per branch
  FolderComparer      left/right diff of two folders         (phase 2)
  DuplicateFinder     size → hash grouping                    (phase 2)
  BatchRenamer        rename rules + preview                  (phase 2)
Sources/Arbor       the app (SwiftUI)
  ArborApp, ContentView, Sidebar, CanvasView, PaneView, StatusBar, commands
Tests/ArborCoreTests swift-testing
```

## Status (2026-11-19)

### Done
- [x] Canvas: dotted infinite canvas, pan/zoom (smooth), tidy-tree layout, curved per-branch lines
- [x] Panes: sortable columns, filter language, selection, click = new pane / ⌥-click replace
- [x] File ops: rename, trash, new folder, duplicate, alias, compress, Open With, Open in Finder
- [x] Drag & drop between panes and Finder (move/copy, conflicts), transfers panel
- [x] Quick Look (space), keyboard navigation, type-to-select, auto-refresh (folder watching)
- [x] Preview panes: images, PDF, audio/video, text/code, Quick Look fallback (⌥Space, per-pane auto-preview); see docs/previews.md
- [x] Workspaces (save/restore, last session), Settings window
- [x] Background index (SQLite FTS + FSEvents) and toolbar search with results panel
- [x] arbor:// URL scheme, Services "Open in Arbor", default folder viewer option
- [x] Core engines (logic only): folder compare, duplicate finder, batch rename

### Next
- [ ] UI for Compare Folders (select two panes → diff view, copy across)
- [ ] UI for Find Duplicates (scan a pane/root → groups → trash extras)
- [ ] UI for Batch Rename (rules editor with live preview)
- [ ] Cloud-storage / protected folder access prompt (GoogleDrive "Can't Open Folder")
- [ ] Shelf (temporary holding area), Tags (Finder tags) in sidebar
- [ ] Per-pane views: grid / gallery / tree
- [ ] ⌘K command palette; folder sizes; Git status badges
- [ ] Manual QA pass of: Quick Look, drag & drop, Services, arbor://, default viewer
- [ ] App icon, signed/notarised release build, CI (GitHub Actions: build + test)

### Later
- Folder sync & versioned (encrypted) backup, SFTP drives, archive browsing,
  image/audio conversion, terminal pane, catalog of disconnected drives,
  eject-before-sleep helper, localisation.

## Work split (agents)
Agents work on disjoint files, each with its own `--scratch-path`, and
report back; the lead integrates, builds, tests and commits.
Progress is recorded in `LOG.md`.
