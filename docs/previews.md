# Preview panes

Files can be shown inside Arbor as a **preview pane** on the canvas, linked by a
branch line to the file's row in its folder pane. Only Apple system frameworks
are used; nothing is bundled or installed.

## Framework per file family

| Family | Detected by (UTType) | Renderer | Why |
|---|---|---|---|
| Images (JPEG, PNG, HEIC, TIFF, RAW, WebP, …) | `.image` (not GIF/SVG) | ImageIO `CGImageSourceCreateThumbnailAtIndex` (max 2048 px, EXIF-rotated) → SwiftUI `Image` | Pure SwiftUI: scales crisply under canvas zoom, no NSView, decoded off the main thread, never the full 50 MP bitmap |
| SVG | `.svg` | `NSImage(contentsOf:)` → SwiftUI `Image` | NSImage renders SVG natively (macOS 14+) |
| PDF | `.pdf` | PDFKit `PDFView` (continuous, auto-scaled) | Scrolling, text selection, page thumbnails for snapshots |
| Audio / video | `.audiovisualContent` and playable | AVKit `AVPlayerView` (inline controls, no autoplay) | Native transport controls; unplayable containers fall back to Quick Look |
| Plain text, code, Markdown, JSON, XML, CSV, logs, scripts | `.text` / `.sourceCode` / `.json` / `.xml` (not HTML/RTF), or no type but sniffed as UTF-8 without NULs | `NSTextView` (monospaced, read-only, selectable), first 512 KB only, laid out eagerly | QLPreviewView is slower and less predictable for code. Layout must be eager: lazy (non-contiguous) layout resized the text view inside `drawRect:`, which crashed the app under SwiftUI (see LOG.md, 2026-11-19) |
| RTF / RTFD | `.rtf`, `.rtfd` | `NSTextView` with `NSAttributedString(url:)` | Keeps formatting |
| Everything else: Office (docx/xlsx/pptx), Pages/Numbers/Keynote, HTML, fonts, USDZ/3D, GIF (animated), archives, apps | fallback | QuickLookUI `QLPreviewView` | Renders anything the system's Quick Look extensions support |

Thumbnails for snapshots come from QuickLookThumbnailing (`QLThumbnailGenerator`);
PDF snapshots use `PDFPage.thumbnail` of the visible page and text snapshots use
`cacheDisplay` of the live view, so they match what was on screen.

WebKit is **not** used: `QLPreviewView` already renders HTML, and a `WKWebView`
per pane would cost a web-content process each.

## What QLPreviewView covers on its own

Office and iWork documents, HTML, fonts, 3D/USDZ/Reality files, audio/video,
animated GIFs, contacts/calendars, archives (file listing on recent macOS) and
anything with a third-party Quick Look extension. It could cover every family, but:
- previews are produced out of process; each view is heavy (≈10–40 MB) and loads
  asynchronously, so many on screen at once is costly;
- its content is not capturable with `cacheDisplay` (remote layers), so snapshots
  must come from `QLThumbnailGenerator`;
- for code/text it offers no control over font or size caps.
So the dedicated renderers above handle the common, cheap cases and QLPreviewView
is the catch-all.

## Behaviour under canvas zoom (measured)

The canvas zooms its pane layer with SwiftUI `.scaleEffect`. An experiment
(NSHostingView + NSViewRepresentable inside `.scaleEffect(z)`) showed SwiftUI
applies the scale as a **layer transform on the platform-view host**; the
NSView keeps its unscaled frame (200×100 stays 200×100 at z = 0.5 and 2.0) and
hit-testing/convert are transformed correctly. Consequences:
- zooming does **not** relayout embedded AppKit views (cheap per frame);
- above 100 % the AppKit content is a scaled bitmap and looks slightly soft until
  it redraws (the SwiftUI image preview stays crisp);
- out-of-process/video layers (QLPreviewView, AVPlayerView) are the risky part
  while the transform animates.

## Performance design

- **Images are pure SwiftUI** (downsampled bitmap); they never need a snapshot.
- **Live AppKit views are cached per pane** (`PreviewState.liveView`) and
  re-parented into whatever container SwiftUI currently shows, so switching between
  live view and snapshot keeps scroll position, PDF page, loaded QL content.
- A preview shows a **static snapshot** instead of its live view when:
  - canvas zoom < 0.6 (all AppKit-backed kinds), or
  - a zoom gesture is in progress (QLPreviewView / AVPlayerView only; PDF and text
    stay live because a transform costs them nothing), or
  - it is not among the 4 most recently used previews (`maxLivePreviews`).
- `isZooming` / `isLowZoom` are stored flags that change only on transitions, so
  preview bodies are not re-evaluated on every zoom frame; panning never touches them.
- Content loads are debounced (120 ms) when a preview is re-targeted, so holding ↓
  through a folder doesn't decode every file.
- Heavy objects (`AVPlayer`, `PDFDocument`, `QLPreviewView`, bitmaps) are released
  in `PreviewState.teardown()` when the pane closes or the canvas is replaced.
- Same pane styling as folders: solid `controlBackgroundColor`, small shadow, no materials.

## Interaction

- A folder pane has at most one **unpinned** preview child that follows the
  selection; pinned previews stay. Preview panes never have children.
- Selecting a single file (click, ↑/↓, type-select) opens or updates the folder
  pane's linked preview, the same way clicking a folder opens a folder pane.
  Space stays the Quick Look popup. Context menu on a file: **Preview in Pane**;
  Canvas menu: **Toggle Preview Pane**. Pin a preview to keep it while selecting others. With a preview pane
  active: Esc closes it, ← returns to its folder, Space opens Quick Look.
- Double-click still opens the file in its default app.
- Scroll over a preview scrolls its content (the canvas `EventMonitor` only pans
  over empty canvas; preview frames are part of `model.frames`). Drags inside the
  preview go to the AppKit view (text selection, PDF), not the canvas pan.
- Pane size: 560×640 canvas points; images use their aspect ratio inside a
  720×720 content box (min 360 wide / 200 tall).
