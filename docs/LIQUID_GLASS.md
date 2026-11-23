# Liquid Glass migration plan

Branch: `liquid-glass`. Status: plan only, no code changed yet.

## What the toolchain gives us

Checked against the installed SDK (Command Line Tools, Swift 6.4, macOS 27.2 SDK). All of these are `macOS 26.0+`.

**SwiftUI**
- `View.glassEffect(_ glass: Glass = .regular, in: some Shape = DefaultGlassEffectShape())`. `Glass` has `.regular`, `.clear`, `.tint(_:)` and `.interactive()`.
- `GlassEffectContainer(spacing:) { ... }` renders nearby glass shapes together so they blend and morph. Required whenever more than one glass element sits close together.
- `glassEffectID(_:in:)` and `glassEffectUnion(id:namespace:)` for morphing and merging shapes. `glassEffectTransition(_:)` for appear and disappear.
- `ButtonStyle.glass` and `.glassProminent`.
- `backgroundExtensionEffect()` and `scrollEdgeEffectStyle(_:for:)` / `scrollEdgeEffectHidden(_:for:)`.

**AppKit** (for the places SwiftUI doesn't reach)
- `NSGlassEffectView` (`contentView`, `cornerRadius`, `tintColor`, `style` regular or clear).
- `NSGlassEffectContainerView` (`contentView`, `spacing`).
- `NSBackgroundExtensionView`.

## Design rules we are following

1. Glass is the controls and navigation layer floating over content. It is never the content. Pane bodies, file rows, icon grids and previews stay opaque.
2. No glass on glass. Nested glass looks muddy, so each stack gets one glass layer.
3. Related glass elements share one `GlassEffectContainer`.
4. Use `.interactive()` only on things that react to touch or click, such as buttons and chips.
5. Tint only to convey meaning (the active pane, a primary action), not for decoration.
6. Keep standard system components standard. Rebuilding with the macOS 26 SDK gives the toolbar, sidebar, sheets, menus and search field glass for free. Don't hand-roll these.

## Deployment target decision

Package.swift targets macOS 15. Options:

- **A. Raise to macOS 26.** Simplest code, no fallbacks, always the new look. Drops macOS 15 users.
- **B. Keep 15, gate with `#available(macOS 26, *)` and fall back to today's material look.** Costs one small helper, keeps users on older systems.

Recommendation: B, through a single adapter so call sites stay clean (`.arborGlass(in:)`, `.paneHeaderButtonStyle`). Dropping the gate later is a one-file change if we raise the target.

Build note: `swift build` with CLT builds against the 27 SDK, so the new APIs compile. Without the `#available` gate they would fail at runtime on 15.

## Surface by surface

| Surface | File | Today | Plan |
|---|---|---|---|
| Window toolbar, search field | `ContentView.swift` | Standard `.toolbar`, `.searchable` | Free once built with the 26 SDK. Verify toolbar grouping (`ToolbarSpacer`) so items form sensible glass clusters. |
| Sidebar | `SidebarView.swift` | Standard sidebar | Free. Audit for custom backgrounds that block the glass sidebar. |
| Pane body | `PaneView.swift`, `PreviewPaneView.swift` | Opaque `controlBackgroundColor`, accent stroke, shadow | **Stay opaque** (content). Keep the accent border and shadow. Only revisit corner radius to match system concentric radii. |
| Pane header buttons | `PaneHeaderButtonStyle.swift` | Custom hover fill | Add a glass variant: `.glass` button style in a small `GlassEffectContainer` per header. Fallback: the current style. |
| Icon bar and filter field | `PaneView.swift`, `PaneIconsView.swift` | Flat controls | Group in one container. Possibly a `.regular` glass strip. Decide after trying it, since it is close to content. |
| Status bar | `StatusBar.swift` | `.background(.bar)` strip | Float as a glass capsule inset from the window edge, or keep `.bar`. Prototype both. |
| Transfers overlay | `TransfersOverlay.swift` | Opaque rounded card with shadow | Good fit: `glassEffect(.regular, in: RoundedRectangle(cornerRadius: 10))`. Drop the manual shadow. |
| Quick search overlay | `Search.swift` | Opaque card, radius 12, shadow | Good fit: regular glass, drop the shadow. |
| Full Disk Access card | `FullDiskAccess.swift` | Opaque card | Good fit, same treatment. |
| Canvas background | `CanvasView.swift` | Flat `arborCanvas` color | **Glass** (changed from "keep"): `NSGlassEffectView` ground plus a transparent window. Panes stay opaque. Watch contrast of dots and branch lines over busy wallpapers. |
| Scroll edges under headers | pane lists | None | Try `scrollEdgeEffectStyle(.soft, for: .top)` so rows fade under the header. |
| Settings | `SettingsView.swift` | Standard | Free. |
| App icon | `Resources`, `Scripts/make-icon.*` | Flat PNG icon | Separate roadmap item: Icon Composer `.icon` for the layered glass icon. Not part of this branch. |

## Phases

1. **Adapter and baseline.** Add `Sources/Arbor/Glass.swift` with `arborGlass(_:in:interactive:)` and a glass-or-material button style, both gated on `#available(macOS 26, *)`. Screenshot every surface before changing anything.
2. **Free wins.** Rebuild, confirm toolbar, sidebar, search field and sheets pick up glass. Fix anything custom that fights it.
3. **Floating overlays.** Transfers, quick search, Full Disk Access card.
4. **Pane chrome.** Header buttons and icon bar inside containers. Decide on the status bar.
5. **Polish.** Scroll edge effects, concentric corner radii, morphing for transfers appearing and disappearing (`glassEffectID` plus `glassEffectTransition`).
6. **Verify.** Light and dark mode, Reduce Transparency and Increase Contrast, macOS 15 fallback path, and many panes on the canvas (performance, since glass is composited live).

## Risks and open questions

- **Performance with many panes.** Glass is live-composited. Panes stay opaque, so only a handful of glass elements are on screen at once, but profile with a large graph.
- **Accent color per pane.** Branch colors are central to Arbor. Tinting glass with them is tempting; rule 5 says only for the active pane at most.
- **Canvas contrast.** The light canvas is near white, where clear glass nearly vanishes. Prefer `.regular`.
- **Testing without Xcode.** CLT builds work, but there is no Previews or Instruments here. `make run` plus screenshots is the loop.
- **macOS 26+ machine needed** to see any of this. This machine is on 27.2, so that's fine.
