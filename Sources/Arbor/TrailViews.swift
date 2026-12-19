import AppKit
import ArborCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Bottom-Center Morphing Undo Pill

/// Floating glass HUD pill centered at the bottom of the canvas after a file operation.
/// Clicking "Undo" morphs the pill smoothly into a compact "Undone" confirmation.
struct TrailUndoPill: View {
    var trail: TrailManager = .shared
    @ViewState private var undoHovered = false
    @ViewState private var undoSpinCount = 0

    var body: some View {
        Group {
            if let entry = trail.activeToast {
                pill(for: entry)
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.94, anchor: .bottom)
                                .combined(with: .opacity)
                                .combined(with: .offset(y: 10)),
                            removal: .scale(scale: 0.96, anchor: .bottom)
                                .combined(with: .opacity)
                                .combined(with: .offset(y: 6))
                        )
                    )
            }
        }
        .animation(.spring(duration: 0.34, bounce: 0.14), value: trail.activeToast?.id)
        .animation(.spring(duration: 0.36, bounce: 0.16), value: trail.toastJustUndone)
    }

    private func pill(for entry: TrailEntry) -> some View {
        HStack(spacing: 10) {
            if trail.toastJustUndone {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.green)
                        .symbolEffect(.bounce, value: trail.toastJustUndone)
                    Text("Undone")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .transition(
                    .asymmetric(
                        insertion: .scale(scale: 0.92).combined(with: .opacity),
                        removal: .opacity
                    )
                )
            } else {
                TrailFlowView(entry: entry, isUndone: false, fontSize: 12.5, iconSize: 16)
                    .padding(.leading, 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))

                Button {
                    undoSpinCount += 1
                    trail.undo(entry)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .semibold))
                            .rotationEffect(.degrees(Double(undoSpinCount) * -360))
                            .animation(.spring(duration: 0.42, bounce: 0.18), value: undoSpinCount)
                        Text("Undo")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(Color.primary.opacity(undoHovered ? 1 : 0.88))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(undoHovered ? 0.14 : 0.08))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(undoHovered ? 0.12 : 0.05), lineWidth: 0.5)
                    )
                }
                .buttonStyle(MorphButtonStyle())
                .focusable(false)
                .disabled(trail.busyEntryID == entry.id)
                .onHover { undoHovered = $0 }
                .help("Undo \(entry.kind.label) (⌘Z)")
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .padding(.leading, trail.toastJustUndone ? 10 : 10)
        .padding(.trailing, trail.toastJustUndone ? 10 : 5)
        .padding(.vertical, 5)
        .fixedSize(horizontal: true, vertical: true)
        .arborFloatingCapsule(shadow: 0.2)
        .onHover { trail.setToastHovering($0) }
    }
}

// MARK: - Bottom-Right Trail Popup Stack

/// Collapsible Trail stack anchored at the bottom-right of the canvas.
/// Collapsed: a compact stacked pill showing recent activity count.
/// Expanded: pops upward into an icon-first timeline with per-row Undo/Redo,
/// auto-hiding when idle or dismissed outside.
struct TrailStackView: View {
    var trail: TrailManager = .shared
    @ViewState private var triggerHovered = false
    @ViewState private var cardHovered = false
    @ViewState private var clearHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isOpen: Bool { trail.isPopoverPresented }

    private var rowTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .move(edge: .top)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.96, anchor: .top)),
            removal: .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
        )
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if isOpen {
                expandedCard
                    .onHover { hovering in
                        cardHovered = hovering
                        syncPopoverHover()
                    }
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .scale(scale: 0.94, anchor: .bottomTrailing)
                                    .combined(with: .opacity)
                                    .combined(with: .offset(y: 10)),
                                removal: .scale(scale: 0.96, anchor: .bottomTrailing)
                                    .combined(with: .opacity)
                                    .combined(with: .offset(y: 6))
                            )
                    )
            }

            stackTrigger
        }
        .animation(ArborMotion.resolve(.spring(duration: 0.3, bounce: 0.12), reduceMotion: reduceMotion), value: isOpen)
        .onChange(of: isOpen) { _, open in
            if !open {
                cardHovered = false
                clearHovered = false
                syncPopoverHover()
            }
        }
    }

    private func syncPopoverHover() {
        trail.setPopoverHovering(cardHovered || triggerHovered)
    }

    // MARK: Collapsed Stack Trigger

    private var stackTrigger: some View {
        let depth = min(2, max(0, trail.entries.count - 1))
        return ZStack(alignment: .bottom) {
            // Subtle tucked stack cards behind the pill when multiple operations exist.
            if !isOpen && depth >= 2 {
                Capsule()
                    .fill(Color.primary.opacity(0.06))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .frame(width: 44, height: 26)
                    .offset(y: -7)
                    .scaleEffect(0.88)
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }
            if !isOpen && depth >= 1 {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                    .frame(width: 50, height: 26)
                    .offset(y: -3.5)
                    .scaleEffect(0.94)
                    .transition(.opacity.combined(with: .offset(y: 2)))
            }

            Button {
                trail.togglePopover()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isOpen ? "chevron.down" : "clock.arrow.circlepath")
                        .font(.system(size: isOpen ? 10.5 : 12, weight: .semibold))
                        .foregroundStyle(triggerHovered || isOpen ? .primary : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                    if triggerHovered {
                        Text(isOpen ? "Hide Trail" : "Trail")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .fixedSize()
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .opacity.combined(with: .move(edge: .trailing))
                            )
                    }
                    if !isOpen, !trail.entries.isEmpty {
                        Text("\(trail.entries.count)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText(value: Double(trail.entries.count)))
                    }
                }
                .padding(.horizontal, triggerHovered ? 12 : (isOpen ? 10 : 11))
                .frame(height: 30)
                .arborFloatingCapsule(shadow: 0.16)
            }
            .buttonStyle(MorphButtonStyle())
            .focusable(false)
            .onHover { hovering in
                withAnimation(ArborMotion.resolve(.spring(duration: 0.24, bounce: 0.1), reduceMotion: reduceMotion)) {
                    triggerHovered = hovering
                }
                syncPopoverHover()
            }
            .help(isOpen ? "Hide Trail (⇧⌘Y)" : "Show Trail — recent operations (⇧⌘Y)")
        }
        .animation(ArborMotion.resolve(.spring(duration: 0.28, bounce: 0.1), reduceMotion: reduceMotion), value: trail.entries.count)
    }

    // MARK: Expanded Stack Card

    private var expandedCard: some View {
        VStack(spacing: 0) {
            cardHeader
            Divider().opacity(0.5)
            if trail.entries.isEmpty {
                emptyState
            } else {
                timelineList
            }
        }
        .frame(width: 312)
        .arborFloatingCard(cornerRadius: 16, shadow: 0.22)
    }

    private var cardHeader: some View {
        HStack(spacing: 6) {
            Text("Trail")
                .font(.system(size: 12.5, weight: .semibold))
            if !trail.entries.isEmpty {
                Text("\(trail.entries.count)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(trail.entries.count)))
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
            }
            Spacer()
            if !trail.entries.isEmpty {
                Button {
                    withAnimation(ArborMotion.resolve(.easeOut(duration: 0.18), reduceMotion: reduceMotion)) {
                        trail.clearHistory()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5, weight: .medium))
                        if clearHovered {
                            Text("Clear")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .fixedSize()
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .move(edge: .trailing))
                                )
                        }
                    }
                    .foregroundStyle(clearHovered ? .primary : .secondary)
                    .padding(.horizontal, clearHovered ? 7 : 0)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(clearHovered ? 0.09 : 0))
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(MorphButtonStyle())
                .focusable(false)
                .onHover { hovering in
                    withAnimation(ArborMotion.resolve(.spring(duration: 0.22, bounce: 0.08), reduceMotion: reduceMotion)) {
                        clearHovered = hovering
                    }
                }
                .help("Clear Trail")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .animation(ArborMotion.micro, value: trail.entries.count)
    }

    private var emptyState: some View {
        VStack(spacing: 5) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Empty")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 92)
    }

    private var timelineList: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let latestUndoID = trail.latestUndoable?.id
            let firstID = trail.entries.first?.id
            let lastID = trail.entries.last?.id
            let count = trail.entries.count
            let contentHeight = CGFloat(count) * 32 + CGFloat(max(0, count - 1)) * 2 + 12
            let maxListHeight: CGFloat = 320
            let listHeight = min(maxListHeight, contentHeight)
            let overflows = contentHeight > maxListHeight
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(trail.entries) { entry in
                        TrailRowView(
                            entry: entry,
                            now: context.date,
                            isFirst: entry.id == firstID,
                            isLast: entry.id == lastID,
                            isLatestUndoable: entry.id == latestUndoID,
                            isBusy: trail.busyEntryID == entry.id,
                            onUndo: { trail.undo(entry) },
                            onRedo: { trail.redo(entry) }
                        )
                        .transition(rowTransition)
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 6)
            }
            .scrollDisabled(!overflows)
            .scrollIndicators(overflows ? .automatic : .never)
            .frame(height: listHeight)
            .animation(
                ArborMotion.resolve(.spring(duration: 0.32, bounce: 0.1), reduceMotion: reduceMotion),
                value: trail.entries
            )
        }
    }
}

// MARK: - Trail Row

private struct TrailRowView: View {
    let entry: TrailEntry
    let now: Date
    let isFirst: Bool
    let isLast: Bool
    let isLatestUndoable: Bool
    let isBusy: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void

    @ViewState private var hovered = false
    @ViewState private var actionHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            railNode
            TrailFlowView(entry: entry, isUndone: entry.isUndone, fontSize: 12, iconSize: 15)
                .opacity(entry.isUndone ? 0.42 : 1)
                .animation(ArborMotion.viewSwitch, value: entry.isUndone)
            Spacer(minLength: 4)
            trailingControls
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(hovered ? 0.06 : 0))
        )
        .contentShape(Rectangle())
        .onHover { h in
            withAnimation(ArborMotion.micro) { hovered = h }
            if !h { actionHovered = false }
        }
        .help(entry.tooltipText)
    }

    /// Vertical hairline stem with a small semantic dot, echoing Arbor's branch lines.
    private var railNode: some View {
        ZStack {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Color.primary.opacity(isFirst ? 0 : 0.1))
                    .frame(width: 1)
                Rectangle()
                    .fill(Color.primary.opacity(isLast ? 0 : 0.1))
                    .frame(width: 1)
            }
            Circle()
                .fill(entry.isUndone ? Color.secondary.opacity(0.35) : entry.kind.accentColor)
                .frame(width: 5.5, height: 5.5)
                .animation(ArborMotion.viewSwitch, value: entry.isUndone)
        }
        .frame(width: 10, height: 32)
    }

    @ViewBuilder
    private var trailingControls: some View {
        if isBusy {
            ProgressView().controlSize(.mini).frame(width: 22, height: 22)
        } else if entry.canUndo, hovered || isLatestUndoable {
            rowActionButton(
                symbol: "arrow.uturn.backward",
                label: "Undo",
                help: "Undo \(entry.kind.label)",
                emphasized: hovered,
                action: onUndo
            )
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
        } else if entry.canRedo, hovered {
            rowActionButton(
                symbol: "arrow.uturn.forward",
                label: "Redo",
                help: "Redo \(entry.kind.label)",
                emphasized: true,
                action: onRedo
            )
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
        } else {
            Text(entry.compactAge(relativeTo: now))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(minWidth: 22, alignment: .trailing)
                .transition(.opacity)
        }
    }

    private func rowActionButton(
        symbol: String,
        label: String,
        help: String,
        emphasized: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                if actionHovered {
                    Text(label)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .move(edge: .trailing))
                        )
                }
            }
            .foregroundStyle(actionHovered || emphasized ? .primary : .secondary)
            .padding(.horizontal, actionHovered ? 7 : 0)
            .frame(minWidth: 22, minHeight: 22)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(actionHovered ? 0.14 : (emphasized ? 0.08 : 0)))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(MorphButtonStyle())
        .focusable(false)
        .onHover { h in
            withAnimation(ArborMotion.resolve(.spring(duration: 0.22, bounce: 0.08), reduceMotion: reduceMotion)) {
                actionHovered = h
            }
        }
        .help(help)
    }
}

// MARK: - Icon-First Visual Flow

/// Renders an operation as a compact visual glyph sequence with minimal text.
private struct TrailFlowView: View {
    let entry: TrailEntry
    let isUndone: Bool
    var fontSize: CGFloat = 12
    var iconSize: CGFloat = 15

    var body: some View {
        HStack(spacing: 5) {
            switch entry.payload {
            case let .move(pairs):
                if let first = pairs.first {
                    itemChip(url: isUndone ? first.source : first.destination,
                             fallbackName: first.source.lastPathComponent,
                             count: pairs.count)
                    arrowGlyph("arrow.right")
                    folderChip(url: first.destination.deletingLastPathComponent())
                }

            case let .copy(sources, destinations):
                if let firstDest = destinations.first {
                    let displayURL = isUndone ? (sources.first ?? firstDest) : firstDest
                    itemChip(url: displayURL,
                             fallbackName: firstDest.lastPathComponent,
                             count: destinations.count)
                    arrowGlyph("plus")
                    folderChip(url: firstDest.deletingLastPathComponent())
                }

            case let .duplicate(sources, destinations):
                if let first = sources.first {
                    itemChip(url: first,
                             fallbackName: first.lastPathComponent,
                             count: destinations.count)
                    arrowGlyph("doc.on.doc")
                }

            case let .rename(from, to):
                TrailFileIcon(url: isUndone ? from : to, size: iconSize)
                Text(from.lastPathComponent)
                    .font(.system(size: fontSize))
                    .foregroundStyle(.secondary)
                    .strikethrough(!isUndone, color: .secondary.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.middle)
                arrowGlyph("arrow.right")
                Text(to.lastPathComponent)
                    .font(.system(size: fontSize, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

            case let .trash(pairs):
                if let first = pairs.first {
                    itemChip(url: isUndone ? first.source : first.destination,
                             fallbackName: first.source.lastPathComponent,
                             count: pairs.count)
                    arrowGlyph("arrow.right")
                    Image(systemName: "trash.fill")
                        .font(.system(size: fontSize - 1))
                        .foregroundStyle(.secondary)
                }

            case let .newFolder(url):
                TrailFileIcon(url: url, isFolderHint: true, size: iconSize)
                Text(url.lastPathComponent)
                    .font(.system(size: fontSize))
                    .lineLimit(1)
                    .truncationMode(.middle)
                arrowGlyph("plus")

            case let .newFolderWithSelection(folder, moved):
                if let first = moved.first {
                    itemChip(url: isUndone ? first.source : first.destination,
                             fallbackName: first.source.lastPathComponent,
                             count: moved.count)
                    arrowGlyph("arrow.right")
                    folderChip(url: folder)
                }

            case let .alias(sources, created):
                if let first = sources.first {
                    itemChip(url: first,
                             fallbackName: first.lastPathComponent,
                             count: created.count)
                    arrowGlyph("arrowshape.turn.up.right")
                }

            case let .compress(sources, archive):
                if let first = sources.first {
                    itemChip(url: first,
                             fallbackName: first.lastPathComponent,
                             count: sources.count)
                    arrowGlyph("arrow.right")
                    TrailFileIcon(url: archive, size: iconSize)
                    Text(archive.lastPathComponent)
                        .font(.system(size: fontSize))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func itemChip(url: URL, fallbackName: String, count: Int) -> some View {
        HStack(spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                TrailFileIcon(url: url, size: iconSize)
                if count > 1 {
                    Text("\(count)")
                        .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 12, minHeight: 11)
                        .background(Capsule().fill(Color.secondary))
                        .offset(x: 4, y: 3)
                }
            }
            .padding(.trailing, count > 1 ? 3 : 0)

            if count == 1 {
                Text(fallbackName)
                    .font(.system(size: fontSize))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 140, alignment: .leading)
            }
        }
    }

    private func folderChip(url: URL) -> some View {
        HStack(spacing: 4) {
            TrailFileIcon(url: url, isFolderHint: true, size: iconSize - 1)
            Text(url.lastPathComponent)
                .font(.system(size: fontSize, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 120, alignment: .leading)
        }
    }

    private func arrowGlyph(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.tertiary)
    }
}

// MARK: - Helpers & Styling

/// File icon that falls back to a UTType icon when the path no longer exists on disk.
private struct TrailFileIcon: View {
    let url: URL
    var isFolderHint = false
    let size: CGFloat

    var body: some View {
        Image(nsImage: resolvedIcon)
            .resizable()
            .frame(width: size, height: size)
    }

    private var resolvedIcon: NSImage {
        if FileTransferEngine.exists(url) {
            return FileIconCache.icon(for: url)
        }
        if isFolderHint {
            return NSWorkspace.shared.icon(for: .folder)
        }
        let ext = url.pathExtension
        let type = ext.isEmpty ? UTType.item : (UTType(filenameExtension: ext) ?? .item)
        return NSWorkspace.shared.icon(for: type)
    }
}

/// Subtle tactile scale-down on press for floating pill and icon buttons.
private struct MorphButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private extension OperationKind {
    var accentColor: Color {
        let rgb: BranchPalette.RGB = switch self {
        case .move: BranchPalette.colors[0]             // Root Blue
        case .copy, .duplicate: BranchPalette.colors[2] // Teal
        case .rename: BranchPalette.colors[4]           // Indigo
        case .trash: BranchPalette.colors[5]            // Red
        case .newFolder: BranchPalette.colors[6]        // Lime
        case .alias: BranchPalette.colors[7]            // Cyan
        case .compress: BranchPalette.colors[3]         // Orange
        }
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}

private extension TrailEntry {
    var tooltipText: String {
        let state = isUndone ? " (undone)" : ""
        switch payload {
        case let .move(pairs):
            guard let first = pairs.first else { return kind.label }
            let item = pairs.count == 1 ? first.source.lastPathComponent : "\(pairs.count) items"
            let from = first.source.deletingLastPathComponent().lastPathComponent
            let to = first.destination.deletingLastPathComponent().lastPathComponent
            return "\(item): \(from) → \(to)\(state)"
        case let .copy(_, destinations):
            guard let first = destinations.first else { return kind.label }
            let item = destinations.count == 1 ? first.lastPathComponent : "\(destinations.count) items"
            let to = first.deletingLastPathComponent().lastPathComponent
            return "Copied \(item) → \(to)\(state)"
        case let .duplicate(sources, _):
            let item = sources.count == 1 ? (sources.first?.lastPathComponent ?? "") : "\(sources.count) items"
            return "Duplicated \(item)\(state)"
        case let .rename(from, to):
            return "\(from.lastPathComponent) → \(to.lastPathComponent)\(state)"
        case let .trash(pairs):
            let item = pairs.count == 1 ? (pairs.first?.source.lastPathComponent ?? "") : "\(pairs.count) items"
            return "Trashed \(item)\(state)"
        case let .newFolder(url):
            return "Created \(url.lastPathComponent)\(state)"
        case let .newFolderWithSelection(folder, moved):
            return "\(moved.count) \(moved.count == 1 ? "item" : "items") → \(folder.lastPathComponent)\(state)"
        case let .alias(sources, _):
            let item = sources.count == 1 ? (sources.first?.lastPathComponent ?? "") : "\(sources.count) items"
            return "Alias for \(item)\(state)"
        case let .compress(_, archive):
            return "Compressed → \(archive.lastPathComponent)\(state)"
        }
    }
}
