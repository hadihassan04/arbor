# Product

<!-- impeccable:product-schema 1 -->

## Platform

macos

Native macOS app (Swift 6, SwiftUI + AppKit, macOS 15+). Not one of the web/iOS/Android values: design work follows macOS conventions (Human Interface Guidelines, system controls, SF type, Liquid Glass on macOS 26+ for floating chrome).

## Users

Power users and developers on the Mac: people who juggle many folders at once (code repositories, design projects, large project trees, Downloads triage) and want to see where they've been while they work. They know Finder well, use the keyboard, and read file paths without trouble.

It must also stay simple enough for an everyday Finder user: someone who has never heard of query syntax or file paths should be able to open folders, move files and change settings without help. Power features are there when wanted, never required.

## Product Purpose

Arbor, a canvas file manager for Mac. Every folder you open becomes a pane on an infinite canvas, linked to the folder it came from by a coloured branch line, so the browsing path stays visible as a graph instead of disappearing behind a back button. Success: users keep several branches of their file system open side by side and move, preview and find files without losing their place.

## Positioning

The folder graph on a canvas: opened folders stay on screen as connected panes (moved, resized, saved as workspaces). Free, open source (MIT), native Swift, no Electron.

## Operating Context

- Daily file work alongside Finder, Terminal and editors; Arbor can become the default folder viewer, but the desktop, Trash and some system dialogs always stay Finder.
- Full Disk Access shapes the first-run experience: without it macOS prompts per protected folder (Desktop, Documents, Downloads, cloud drives).
- Background search index of the home folder (SQLite + FSEvents), with query syntax like `.pdf >10mb in:~/Documents modified:<7d`.
- Built with Command Line Tools only (no Xcode).

## Capabilities and Constraints

- Canvas: pan/zoom, tidy-tree layout, draggable and resizable panes, workspaces, last-session restore.
- Panes: list or icon grid (one app-wide choice), sort, per-pane filter language, previews (images, PDF, media, text, Quick Look).
- Files: drag and drop with Finder, transfers, Quick Look, rename, trash, Open With, keyboard navigation.
- Search: background index and results panel.
- Engines built but without UI yet: folder compare, duplicate finder, batch rename.
- Toolchain constraint: `@State` is replaced by `@ViewState` (SwiftUI macro plugin ships only with Xcode).

## Brand Commitments

- Name is Arbor; first mention "Arbor, a canvas file manager for Mac".
- Branch colours come from `Sources/ArborCore/BranchPalette.swift`; Root Blue #4085F5 is the brand primary.
- In-app type stays SF (system). Copy is plain and descriptive: no slogans or two-beat taglines.

## Evidence on Hand

No users, testimonials, metrics or press yet. Do not invent any.

## Product Principles

1. The path stays visible: features should keep context on screen rather than replace it.
2. Native first: system controls, keyboard support and macOS behaviour before custom chrome.
3. Every setting must change something the user can see or rely on, and say so plainly.
4. Simple by default, deep when asked: Finder-level clarity first; shortcuts, syntax and advanced options stay available but out of the way, in everyday words.
5. Fast with large folders: interactions stay smooth with thousands of items and many panes.
