# Feature & UI Suggestions

Ideas to make Arbor faster to navigate, more capable for power users, and clearer at scale — without cluttering the default Finder-like simplicity.

## Performance & Canvas Scale

### 1. Viewport Culling & Off-Screen Preview Pausing
- **What:** Track the visible canvas rect (with a small margin) and pause live AppKit views (`AVPlayerView`, `PDFView`, `QLPreviewView`) on preview panes scrolled off-screen; optionally swap far off-screen panes to lightweight placeholder frames.
- **Why:** Keeps 30+ pane canvases and multiple media/PDF previews light on GPU, memory, and battery.

### 2. Zoom-Aware Thumbnail & Preview Crispness
- **What:** Factor `min(max(canvasZoom, 1), 2)` (bucketed) into `ThumbnailKey`'s requested pixel size, and allow pinch/scroll-wheel zooming inside image preview panes.
- **Why:** Prevents thumbnails and previews from looking soft when zooming in past 100%, and makes inspecting high-resolution images natural.

## Spatial Navigation & UI

### 3. Command Palette (`⌘K`)
- **What:** A floating keyboard-first palette that searches across the local SQLite file index, recent folders, saved workspaces, and canvas actions (`Fit to Window`, `Arrange Automatically`, `Switch View`, `Open in Terminal`).
- **Why:** Turns Arbor's fast background index into a one-shortcut jump-anywhere workflow without touching the mouse.

### 4. Canvas Minimap & Named Bookmarks
- **What:** A toggleable bottom-left minimap showing branch-colored pane rectangles and the current viewport frame (clickable/draggable to pan), plus named canvas spots you can jump back to.
- **Why:** Makes spatial orientation instant once a canvas grows to 10+ panes across several branches.

### 5. Clickable Breadcrumb Path on Root Panes
- **What:** Click (or hover-click) a root pane's header title to show a compact popover of its ancestor folders so you can jump multiple levels up in one click instead of pressing `↑` repeatedly.
- **Why:** Preserves the clean header while giving Finder-style path bar speed.

## File Work & Developer Ergonomics

### 6. Live File Watching on Preview Panes
- **What:** Attach a lightweight `O_EVTONLY` dispatch source (like `FolderWatcher`) to each previewed file so editing a `.md`, `.png`, `.txt`, or `.pdf` in another app refreshes the preview pane automatically, and renaming/trashing updates or closes it cleanly.
- **Why:** Keeps open previews in sync when editing files alongside an editor or design tool.

### 7. "Open Here In…" & Copy Shell-Escaped Paths
- **What:** Add context-menu actions on folders and panes to open in installed terminals/editors (Terminal, iTerm, Ghostty, VS Code, Cursor) and copy shell-escaped paths.
- **Why:** Bridges daily developer workflows without leaving the canvas.

### 8. Subtle Git Awareness
- **What:** When a pane's folder is inside a Git repository, compute the current branch name and dirty status lazily off the main thread and show a quiet pill in the pane header (and optional status dots on modified/untracked files).
- **Why:** Gives instant repository context when juggling multiple repos or worktrees side by side.

### 9. Undo History for File Operations (`⌘Z`)
- **What:** Keep a short in-memory reversible log of renames and same-volume moves (with a brief non-intrusive toast) so `⌘Z` cleanly reverses accidental file actions.
- **Why:** Matches Finder muscle memory and reduces anxiety when reorganizing folders rapidly.

### 10. Built-in Folder Tools UI
- **Batch Rename:** Live side-by-side preview of find/replace, regex, prefix/suffix, case, and numbering rules with conflict marks.
- **Compare Two Panes:** Select two panes on the canvas and highlight left-only, right-only, and differing files inline using branch accents, with one-click copy/sync across.
- **Sidebar Shelf:** A temporary drop zone in the sidebar to collect files from multiple branches before moving, copying, or compressing them together.
