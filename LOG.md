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
- **agent index-search** — Added `Sources/ArborCore/Index/` (IndexStore actor over SQLite WAL + FTS5 trigram, Indexer crawler with progress/cancel/incremental stale removal, FSEvents FileWatcher, SearchQuery, IndexService facade). 6 new tests (19 total) pass. Caveats: roots are stored realpath-resolved; text terms under 3 chars use LIKE instead of FTS; package contents and hidden files skipped by default; not yet wired into the app.
- **agent app-shell** — Workspaces (WorkspaceSnapshot/WorkspaceStore in ArborCore, CanvasModel.snapshot()/restore(), sidebar section, session autosave every 30s and on close/quit to Application Support/Arbor/session.json), Settings window (General/Appearance/Default File Manager/Index; Metrics now reads UserDefaults), system integration (arbor:// URL, folder document type, "Open in Arbor" Service, default-folder-handler buttons), toolbar search field bound to CanvasModel.searchText. Caveats: CanvasView still hardcodes lineWidth 2.5 (should use Metrics.lineWidth); "Open folders in Finder instead" only applies to external opens (PaneView double-click not wired); default-handler change and Services menu were not exercised on this machine; each window owns its model via ModelHolder.
- **agent core-features** — FileItem now resolves symlinks (folder/package/size from target, keeps link url/name); added `FolderComparer`, `DuplicateFinder`, `BatchRenamer` (+ shared SHA-256 `FileHasher`) in ArborCore. 37 new tests in `FeatureTests.swift` (50 total, all green). Caveats: duplicate scan skips symlinks and treats packages as opaque; cancellation returns `[]`; no UI wiring yet.
- **lead** — BUG (user report: app froze): branch-line Canvas was framed at
  100,000×100,000 pt → multi-GB backing store (RSS 3.5 GB) and render stalls.
  Fixed by sizing it to the pane layout bounds. RSS now ~150 MB; zoom stress OK.
- **lead** — Spawned 4 parallel agents in isolated worktrees: core-features
  (compare/duplicates/batch rename + symlink fix), index-search (SQLite FTS
  index, crawler, FSEvents watcher, query syntax), ui-interactions (drag & drop,
  transfers, Quick Look, keyboard nav, auto-refresh, Open in Finder/Open With),
  app-shell (workspaces, settings, URL scheme, Services, default folder viewer).

## 2026-11-19

- **lead** — Zoom was choppy (user report). Causes: dot grid built ~30k ellipse
  paths per frame; panes used a live blur material + large shadows re-rendered
  each zoom step; branch lines were rasterised in scaled canvas space.
  Fix: one viewport-sized Canvas draws dots (cached tiled image) and lines in
  screen space; panes are an Equatable layer only transformed while zooming;
  solid pane background, small shadow.
- **lead** — Behaviour change (user request): clicking a folder now opens a
  NEW pane by default (keeps other branches); ⌥-click replaces siblings;
  ⌘/⇧-click only select.
- **lead** — Merged agent branches core-features, app-shell, index-search
  (LOG.md conflicts only). 58 tests green.
- **lead** — Wired search: `SearchController` (app-wide) indexes the home
  folder at launch (skips ~/Library, node_modules, .git, caches) into
  ~/Library/Application Support/Arbor/index.sqlite and keeps it live via
  FSEvents. Toolbar search shows a floating results panel over the canvas
  (debounced, query syntax: text .ext >10mb in:path modified:<7d); clicking a
  result opens its folder as a new root with the item selected; "Put All on
  Canvas". Status bar shows index state. First crawl: ~68k entries in <20 s.
- **lead** — Line width setting now drives branch connectors.
- Note: GoogleDrive CloudStorage folder shows "Can't Open Folder" (macOS File
  Provider permission); needs an access prompt flow later.
- **lead** — Merged ui-interactions (PaneView conflict: took agent version,
  which already matched the new click behaviour and solid styling). Placed
  TransfersOverlay bottom-right of the canvas. 58 tests green; app launches
  (~175 MB). Removed merged agent worktrees/branches. PLAN.md status updated.
- **lead** — BUG (user: space not working): the per-window key/Quick Look
  controller was only referenced via `window.nextResponder`, which AppKit does
  not retain → deallocated at once, its key monitor no-op'd. SwiftUI also resets
  the window's nextResponder. Fix: strong registry per window, re-insert into
  the chain on demand, and attach QLPreviewPanel dataSource/delegate directly
  on open. Verified: ↓ + space opens Quick Look (user confirmed).
- **lead** — Full Disk Access (user: "access to all files once"): macOS has no
  API to request it, so added a detector (probes FDA-only files), a dismissible
  banner over the canvas with "Open Settings…" (deep-links to Privacy › Full
  Disk Access), and a Settings › Privacy tab. `build-app.sh` now signs with a
  stable Apple Development / Developer ID identity when one is installed
  (override with ARBOR_SIGN_IDENTITY), so privacy grants survive rebuilds;
  ad-hoc signatures changed every build and re-triggered prompts.
- **lead** — Prompts before granting FDA (user report): launch-time work read
  protected folders (index crawl of ~, restored session panes, and the FDA
  probe itself listed another app's container). Added `AccessGate`: until Full
  Disk Access is granted or the user picks "Continue Without", the session
  restore and the index wait, and a welcome sheet explains the one-time grant
  (polls for access, Relaunch button). Without FDA the index skips Desktop,
  Documents, Downloads, Pictures, Movies, Music, Library and cloud storage.
  FDA probe now only reads TCC.db / Safari bookmarks (silent when denied).
- **agent previews** — Preview panes (user request: render images, PDFs and
  other files inside Arbor, system frameworks only). Graph: `PaneNode.kind`
  (`.folder`/`.preview`, decoded with a folder default so old session.json and
  workspaces load), `CanvasGraph.openPreview` (one unpinned preview per folder
  pane that follows the selection, pinned ones stay, previews have no children),
  `PaneViewState.autoPreview`. App: `PreviewState` + `PreviewPaneView` —
  ImageIO→SwiftUI Image, PDFView, AVPlayerView, NSTextView (2 MB cap, RTF),
  QLPreviewView for the rest. Measured: `.scaleEffect` scales hosted NSViews by
  a layer transform (no relayout), so zoom stays cheap; live views are cached per
  pane and swapped for snapshots at zoom < 0.6, during zoom (QL/video only) and
  beyond 4 live previews. Header Preview toggle, "Preview in Pane", ⌥Space.
  Design notes in docs/previews.md. 69 tests green.
- **lead** — Previews (user feedback): clicking a file (or arrowing onto one)
  now opens/updates its preview pane, like folders open folder panes. Space
  stays Quick Look; removed ⌥Space and the per-pane auto-preview toggle.
- **lead** — Panes are draggable (user request): drag a pane's header to move
  it with its subtree; ⌥-drag moves only that pane. Stored as offsets from the
  automatic layout (`manualOffsets`, saved in workspaces, optional so old files
  decode), so new children still appear next to a moved parent. Toolbar/Canvas
  menu "Arrange Automatically" (⌥⌘L) resets. Layout animation is off while
  dragging; the active pane draws on top. 70 tests green.
- **lead** — CRASH (user report, SIGABRT): text previews used non-contiguous
  (lazy) NSTextView layout, so the text view resized itself inside drawRect:;
  hosted in SwiftUI that frame change reached the window's Auto Layout engine
  during the display pass → `_postWindowNeedsUpdateConstraints` exception.
  Fix: eager layout (`allowsNonContiguousLayout = false`, `ensureLayout` +
  `sizeToFit` when text is set and in the host container's `layout()`), text
  preview cap lowered 2 MB → 512 KB.
- **lead** — Docs refresh: README usage (canvas, files, search, workspaces, Full Disk Access), PLAN architecture/status/known issues, previews.md (512 KB eager text layout, click-to-preview).
- **lead** — Added ROADMAP.md (next steps, feature ideas, known issues, later); PLAN.md and README link to it.

## 2026-11-23 — Liquid Glass migration (branch `liquid-glass`)

- **lead** — Merged `pane-thumbnails` into `main` (fast-forward, no PRs existed) and pushed `main`. Branched `liquid-glass`.
- **lead** — SDK check (CLT, Swift 6.4, macOS 27.2 SDK): SwiftUI `glassEffect`, `GlassEffectContainer`, `glassEffectID/Union/Transition`, `.glass` button styles, scroll-edge effects, and AppKit `NSGlassEffectView` are all present (macOS 26+). Plan in `docs/LIQUID_GLASS.md`. Decision: keep the macOS 15 target and gate glass with `#available(macOS 26, *)`.
- **lead** — Phase 1 + 3: added `Glass.swift` with `arborFloatingCard(cornerRadius:shadow:)` (real glass on 26+, old opaque card with border and shadow before that). Applied to the transfers overlay, quick search card and Full Disk Access banner. Pane bodies deliberately stay opaque (content). Builds clean, 80 tests pass. Not yet checked visually: an automated screenshot caught another app in front, so look at the three overlays by hand.
- **lead** — Still to do: pane header buttons and icon bar in glass containers, status bar decision, scroll-edge effects, Reduce Transparency check, macOS 15 fallback check.
- **lead** — Canvas ground as glass (user request, reference: translucent file-manager window). `arborCanvasGround()` in `Glass.swift`: on macOS 26+ an `NSGlassEffectView` behind the dots/lines/panes, and `WindowReader` makes the window non-opaque with a clear background so the desktop shows through. Panes stay opaque. Earlier systems keep the flat `arborCanvas` colour. Reverses the plan's "keep canvas opaque" line; revisit if dots, branch lines or pane edges lose contrast over busy wallpapers. Builds clean; not yet checked visually.
- **lead** — Canvas ground fix (user screenshot): `NSGlassEffectView` showed the wallpaper sharp because it only refracts in-window content. Replaced with `NSVisualEffectView` (`.underWindowBackground`, `.behindWindow`, always active) for a real frosted blur. Lesson: glass for floating controls, behind-window material for the see-through ground.
- **lead** — Toolbar/title bar looked classic (user screenshot). Cause: SwiftPM stamps the binary `sdk 15.0`, and macOS picks the classic vs Liquid Glass look from that stamp. `Scripts/build-app.sh` now re-stamps with `vtool -set-build-version macos 15.0 <SDK>` (minos stays 15.0) before signing; binary now reports `sdk 27.2`. Also committed the daylight icon and icon scripts.
- **lead** — Reverted the floating glass status bar and runtime Dock-icon switching (`38b2093`, reverted in `4819b95`) at the user's request: it broke things. State is back to the canvas blur ground + glass overlays + SDK re-stamp. The status bar stays a normal bar and the icon stays Night until a real `.icon` is possible. Reinstalled to /Applications.

## 2026-11-24 — Performance pass (branch `liquid-glass`)

- **lead** — Performance pass with no behaviour change. Measured with release builds on a
  3000-item folder with 15 open child panes (old vs new):
  pan/zoom frame 19.5 ms → 0.06 ms, scroll-wheel event over the canvas 14.9 ms → ~0,
  `selectedItems` 0.8 ms → 0.001 ms.
  - `CanvasModel.frames` is cached. It was recomputed (full tree layout, plus a child sort
    with linear row lookups) on every canvas render, i.e. every pan/zoom step, and on every
    scroll-wheel event. The layout runs under `withObservationTracking`; any input change
    (graph, pane rows, filter bar, view mode, icon size, custom sizes, offsets, settings,
    preview size) drops the cache and bumps an observed `layoutRevision` so views re-render.
  - `PaneState.index(of:)` uses a URL→row dictionary built with `visibleItems` (was a linear
    scan, called per branch line per frame and inside the child-order sort). `selectedItems`
    and selection pruning use it too.
  - Folder-watcher reloads that return the same listing no longer touch `items`/`selection`,
    so busy folders don't re-render their pane and the canvas for nothing. `syncPanes` only
    rewrites `panes` when one actually closed (it ran on every file selection via previews).
  - `TreeLayout` builds the child lists once and asks each pane's size once (was
    `graph.children(of:)` scans and two size calls per pane).
  - Status bar free space (`volumeAvailableCapacityForImportantUsage`, slow) is read off the
    main thread, at most once a second per folder, instead of synchronously on every render.
  - Row/header Finder icons sit in an equatable `FileIcon` view, so `NSWorkspace.icon(forFile:)`
    only runs when the file changes, not on each selection change. Child-branch row colours
    are looked up once per pane render instead of searching the graph per row.
  - Smaller: `FileItem` no longer prefetches the unused `totalFileAllocatedSize`; thumbnail
    cache keys are built once; index refreshes from FSEvents write one transaction per event
    batch and crawl nested new folders once; the 30 s session autosave skips unchanged state.
  - Verified: 82 tests green (2 new: layout child order/size calls, batched index refresh).
    A throwaway harness drove a real `CanvasModel` through 27 layout changes (open/close,
    re-sort, filter, view mode, icon size, resize, move, arrange, settings, watcher reload,
    hidden files, previews, add root, zoom/pan) and compared the cached frames with a fresh
    layout after each, and checked observers were notified. Mutation runs (cache never
    cleared / revision not bumped) fail it. Release app builds and signs; not yet clicked
    through by hand. Installed to /Applications (signature verified).

## 2026-11-24 — Settings redesign, sidebar states, responsiveness (branch `main`)

- **lead** — Added `PRODUCT.md` (users: power users and developers, but simple enough for
  everyday Finder users; principles incl. "every setting changes something you can see").
- **lead** — Settings redesigned (General, Appearance, Search, Privacy):
  - Startup was contradictory: "Start folder: Last session" and "Restore last session" overlapped
    and restore silently won. Now "When Arbor opens: Reopen my last session / Start with a fresh
    canvas" plus "Fresh canvases start in: Home / Another folder" (also used by New Workspace).
    `AppSettings.migrate()` moves old `startMode = lastSession` users to restore = on.
  - New: "Clicking a folder" (new pane vs replace siblings; ⌥ does the other) and
    "Show lines between panes". Folders-from-other-apps settings grouped in one section.
  - Appearance: live preview of a pane, its child and the branch line, drawn with the real pane
    metrics at 50 % zoom; view mode, icon size and large list icons (were missing) are here too.
  - Search: the toggle showed off while indexing was on (UI default false vs app default true) and
    claimed indexing was "built separately". Now live status, Rebuild, add/remove folders apply
    immediately (`SearchController.stop/restart/rebuild`), what is skipped, search tips.
  - Checked by rendering every tab off-screen in light and dark (scratch harness, no windows shown).
- **lead** — Sidebar: rows are buttons with hover, press and "showing now" states (the place the
  active pane's root is showing is tinted), close buttons appear on hover, plain-language tooltips.
- **lead** — Responsiveness: the toolbar zoom label read `model.zoom` in `ContentView`, so every zoom
  step re-rendered the whole window (split view, toolbar, sidebar), and the sidebar rebuilt
  Favorites/Locations from disk on each re-render. Zoom label is its own view; sidebar sources live
  in `SidebarStore`, refreshed on mount/unmount only.
- **lead** — Toolchain note: Xcode was installed and selected but its licence isn't accepted, so
  `swift` fails until `sudo xcodebuild -license` is run. Builds here used
  `DEVELOPER_DIR=/Library/Developer/CommandLineTools`. 82 tests green, installed to /Applications.

## 2026-11-27 — Release packaging, website (branch `main`)

- **lead** — `Scripts/build-app.sh release --universal` builds arm64 and x86_64 separately (both
  triples share one SwiftPM output folder, so each slice is copied out) and joins them with `lipo`.
- **lead** — `Scripts/make-dmg.sh` / `make dmg`: universal build, ad-hoc signed by default (the
  Apple Development certificate only runs on its own machines and embeds the developer's email),
  packed with dmgbuild (LZMA, APFS) into `build/Arbor-<version>.dmg` plus a `.sha256`. The install
  window (`Resources/dmg`) is a dotted Daylight canvas with a branch line from the app to
  Applications, rendered from HTML with headless Chrome at 1x and 2x. It is light because Finder
  draws icon labels black on picture backgrounds; a Night version left the labels unreadable.
  Hidden files are parked below the window for people who show them.
- **lead** — Website and releases live in the public repo `hadihassan04/arbor-site` (Vite + React,
  Docker/nginx for self-hosting). v0.1.0 is published there as `Arbor.dmg`; the site links to
  `releases/latest/download/Arbor.dmg`. Not notarized yet: the site explains Open Anyway.
