# Roadmap

What's next for Arbor. Done work is tracked in `docs/PLAN.md` (status) and
`LOG.md` (history). Tick items off here as they land.

## Next up

### 1. Screens for the finished engines
The logic exists and is tested in `ArborCore`; only the UI is missing.
- [ ] **Compare Folders**: pick two panes → diff view (only left / only right /
      different), copy or move across, optional content checksums
      (`FolderComparer`)
- [ ] **Find Duplicates**: scan a pane or root → groups sorted by wasted space,
      keep one, trash the rest, progress + cancel (`DuplicateFinder`)
- [ ] **Batch Rename**: rules editor (replace/regex, prefix/suffix, case,
      numbering) with live preview and conflict marks (`BatchRenamer`)

### 2. Hands-on QA pass
Built but not yet exercised by hand:
- [ ] Drag & drop between panes and Finder (move/copy, conflicts, cancel)
- [ ] Pane dragging (subtree, ⌥ alone), Arrange Automatically, saved positions
- [ ] Icon view: thumbnails, size slider, grid arrow keys, rename, drag & drop, branch lines
- [ ] Preview panes under zoom (PDF, video, Office doc, text); text preview crash fix
- [ ] Services menu "Open in Arbor", `arbor://open?path=…`, folders dropped on the Dock icon
- [ ] Default folder viewer button + Restore Finder
- [ ] First-launch Full Disk Access welcome sheet (on a machine/user without the grant)

### 3. Sidebar
- [ ] **Shelf**: temporary holding area; drag files in, drop them anywhere later
- [ ] **Finder tags**: list tags, show tagged files, tag/untag from context menu

### 4. Pane views
- [x] Grid (icons with Quick Look thumbnails, adjustable size), large-icon list rows
- [ ] Gallery (large images, filmstrip), tree (expandable outline)
- [x] One app-wide view choice (toolbar, View menu, ⌘1/⌘2), remembered across launches

### 5. Release
- [x] App icon (original artwork): `Resources/AppIcon.icns`
- [ ] Light/dark icon that follows the system appearance (macOS 26): needs an Icon Composer `.icon`
      with the Daylight and Night artwork (requires Xcode)
- [x] DMG with a branded install window (`Scripts/make-dmg.sh`), universal binary
- [x] Website at arbor.hadi.to (`hadihassan04/arbor-site`, private); the DMG ships with the site
- [ ] Developer ID signing + notarisation (releases are ad-hoc signed until then)
- [ ] GitHub Actions: build + `Scripts/test.sh` on every push
- [ ] Make the repository public, add CONTRIBUTING.md

## Feature ideas (beyond the reference app)
- [ ] **⌘K command palette**: fuzzy search over the index, actions and recent
      folders; open any result as a pane
- [ ] **Smart panes**: a pane backed by a saved search (e.g. `.dmg >100mb`) that updates live
- [x] **Folder sizes**: measured in the background for open panes only, cached, refreshed via FSEvents
- [ ] **Size map**: shade rows/panes by size, treemap view to find space hogs
- [ ] **Git awareness**: branch name, modified/untracked badges inside repositories
- [ ] **Open here in…**: Terminal, VS Code, Claude Code; copy shell-escaped paths
- [ ] **Canvas bookmarks / minimap**: named spots on the canvas, jump back to them
- [ ] **Rules & automations**: e.g. suggest moving new PDFs in Downloads to Documents
- [ ] **Undo history for file operations**: visible, reversible log of moves/renames/trash
- [ ] **Script actions**: drop a shell script in a folder → appears in context menus with the selection
- [ ] **Natural-language search**: "big videos from last month" → filter syntax, on the local index

## Known issues
- [ ] Previews: PDF/text/Quick Look previews look soft above 100 % zoom until redrawn
- [ ] Previews: scrolling over an image preview does nothing
- [ ] Previews: renamed/trashed previewed files don't update their pane
- [ ] Previews: the 4 most recent previews stay live even when off-screen (no visibility check)
- [ ] Drag & drop: copy/move badge reflects only the first dragged file
- [ ] Transfers: byte progress rarely shows for same-disk (APFS clone) copies
- [ ] Quick Look panel opens without the zoom-from-icon animation
- [ ] Folder watching: a very busy folder reloads its pane about every 150 ms
- [ ] Index: no resume after a crash mid-crawl; no handling of unmount/remount
- [ ] Settings: changing pane width/row density may lag in views that don't read the layout
- [ ] Icon view: thumbnails are generated for screen scale only, so they look soft above 100 % zoom
- [ ] Icon view: with always-visible (legacy) scroll bars, branch lines can be a few points off
      a folder's cell because the grid is a little narrower than the pane

## Later
- [ ] Folder sync and versioned, encrypted backups
- [ ] SFTP / network drives as roots
- [ ] Browse inside archives (zip, tar) as panes
- [ ] Image resize/convert, audio/video convert, merge PDFs
- [ ] Terminal pane on the canvas
- [ ] Catalog of disconnected drives (browse what's on a drive while it's unplugged)
- [ ] Eject external drives before sleep (helper)
- [ ] Localisation
