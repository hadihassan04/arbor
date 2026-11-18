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

## Phases

### Phase 1 — MVP canvas (now)
- [x] Repo, build scripts, log
- [ ] Core: FileItem, DirectoryLoader, SortOrder, FilterQuery
- [ ] Core: CanvasGraph + TreeLayout + BranchPalette (tested)
- [ ] App: window with sidebar (Favorites, Locations/volumes) + canvas + status bar
- [ ] Canvas: dotted background, pan (drag background / scroll), zoom (pinch, ⌘+/-, toolbar %)
- [ ] Panes: header (icon, name, count, close), sortable columns Name/Size/Modified
- [ ] Clicking a folder opens a child pane linked by a curved, coloured branch line;
      rows that lead to an open child are tinted in the branch colour
- [ ] Double-click file opens it; Quick Look on space
- [ ] File ops: new folder, rename, move to Trash, copy path, show in Finder
- [ ] Per-pane filter field

### Phase 2 — power features
- [ ] Drag & drop between panes (move / ⌥ copy) with transfers panel
- [ ] Shelf (temporary holding area for files)
- [ ] Workspaces: save/restore pane arrangements, sidebar section
- [ ] Views per pane: list / grid / tree / gallery
- [ ] Compare two folders (only-left / only-right / different)
- [ ] Find duplicates
- [ ] Batch rename with preview
- [ ] Tags (Finder tags), favourites editing
- [ ] Search with background index

### Phase 3 — later
- Folder sync & versioned (encrypted) backup, SFTP drives, archives,
  image/audio conversion, terminal pane, catalog of disconnected drives,
  eject-before-sleep helper, localisation.

## Work split (agents)
Agents work on disjoint files, each with its own `--scratch-path`, and
report back; the lead integrates, builds, tests and commits.
Progress is recorded in `LOG.md`.
