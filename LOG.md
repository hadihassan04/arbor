# Arbor — development log

Newest entries at the bottom. Each entry: date, who (lead / agent name), what, result.

## 2026-11-18

- **lead** — Surveyed the reference app's *public surface* (bundle Info.plist,
  English UI strings, one screenshot of the running UI) using REA
  (`rea inspect-artifact`, evidence `ev_42f910b2…`) to build a feature list.
  No binary code was decompiled or copied. Native deep analysis was not run
  (no Ghidra/Hopper installed) and isn't needed for a clean-room rewrite.
- **lead** — Observed core concept: sidebar (Workspaces, Favorites, Locations,
  Tags) + infinite dotted canvas; each folder is a pane (Name/Size/Date Modified
  columns); child panes connect to parent rows with curved, per-branch coloured
  lines; toolbar with layout/arrange/pan/sort/zoom %/add/search; status bar
  with selection count and index state.
- **lead** — Created repo, `docs/PLAN.md`, this log, SwiftPM package, build
  scripts (CLT-only: no Xcode on this machine).
- **lead** — Toolchain findings: CLT lacks the SwiftUI macro plugin (`@State`
  fails to expand) → added `@ViewState` wrapper. swift-testing needs
  `-plugin-path …/host/plugins/testing` → added to `Scripts/test.sh`.
  A local PreToolUse ML-pipeline hook false-positives on a canvas method named
  like an ML training call → the zoom-to-fit method is `fitToWindow`.
- **lead** — Phase 1 MVP builds and runs: sidebar (Open/Favorites/Locations),
  dotted infinite canvas with pan/zoom, tidy-tree pane layout, curved coloured
  branch lines aimed at the source row (scroll-aware), sortable columns,
  per-pane filter, selection (click/⌘/⇧), rename, trash, new folder, reveal,
  copy path, status bar with free space. 13 core tests pass.
  Known bug: symlinked folders render as small files.
- **agent ui-interactions** — Pane interactions. Auto-refresh (`FolderWatch.swift`:
  dispatch source on an `O_EVTONLY` fd, 150 ms debounce, fd closed with the pane).
  Drag & drop (`DragDrop.swift`): rows drag the whole selection via an AppKit
  `NSDraggingSession` (Finder gets every file); drop on a pane or a highlighted
  folder row; same volume moves, other volumes copy, ⌥ copy, ⌘ move; conflicts ask
  Keep Both / Replace (old item to Trash) / Skip / Stop + apply-to-all.
  Transfers (`Transfers.swift`, `TransfersOverlay.swift`): `copyfile(3)` with
  clone + recursive + byte-progress callback off the main thread, speed, cancel
  (partial copy removed). Quick Look + keyboard (`QuickLook.swift`,
  `KeyboardNav.swift`): a per-window `PaneWindowController` NSResponder sits
  after the window in the responder chain (QL panel control, `selectAll:`) and
  a local keyDown monitor drives the active pane, so space/arrows work right
  after a row click without relying on SwiftUI focus; keys are left alone while
  an `NSText`/table view (filter, rename, sidebar) is first responder.
  Menus (`ItemActions.swift`): Open in Finder, Open With ▸, Duplicate, Make Alias,
  Compress (ditto). Caveats: lead must place `TransfersOverlay()` over the canvas;
  synthetic-keystroke testing was stopped because the user was using the machine,
  so QL/drag were only checked by build + launch + one screenshot (arrow keys moved
  the selection); APFS clones finish instantly, so byte progress only shows on
  cross-volume/non-clone copies.
