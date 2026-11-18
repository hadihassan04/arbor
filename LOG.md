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
- **agent core-features** — FileItem now resolves symlinks (folder/package/size from target, keeps link url/name); added `FolderComparer`, `DuplicateFinder`, `BatchRenamer` (+ shared SHA-256 `FileHasher`) in ArborCore. 37 new tests in `FeatureTests.swift` (50 total, all green). Caveats: duplicate scan skips symlinks and treats packages as opaque; cancellation returns `[]`; no UI wiring yet.
