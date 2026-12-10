import AppKit
import ArborCore
import SwiftUI

/// Icon mode of a folder pane: a bar with sort buttons (size lives in the toolbar, see ViewPrefs),
/// and a lazy grid of thumbnails whose column count follows the pane width.
extension PaneView {
    // MARK: Bar

    /// Takes the place of the column headers (same height, so branch lines line up).
    var iconBar: some View {
        HStack(spacing: 10) {
            columnButton(.name)
            columnButton(.size)
            columnButton(.dateModified, title: "Date")
                .help("Sort by date modified")
            if pane.sort.key == .dateCreated || pane.sort.key == .kind {
                columnButton(pane.sort.key)
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: Metrics.columnHeaderHeight)
    }

    // MARK: Grid

    var iconGrid: some View {
        GeometryReader { geo in
            let grid = IconGrid(width: geo.size.width, thumbnail: pane.thumbnailSize)
            let branches = model.childBranchColors(of: pane.id)
            let selection = pane.selection
            let active = isActive
            let renaming = pane.renaming
            let drop = dropRow
            let cut = FileClipboard.cutItems
            ScrollViewReader { proxy in
                followingCursor(proxy) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: IconGrid.spacing, alignment: .top),
                                       count: grid.columns),
                        spacing: IconGrid.spacing
                    ) {
                        ForEach(pane.visibleItems) { item in
                            PaneIconCell(
                                item: item,
                                thumbnail: grid.thumbnail,
                                cellHeight: grid.cellHeight,
                                branch: branches(item),
                                isSelected: selection.contains(item.url),
                                isActive: active,
                                isDropTarget: drop == item.url,
                                isCut: cut.contains(item.url),
                                isRenaming: renaming == item.url,
                                renameView: {
                                    AnyView(renameField(item)
                                        .textFieldStyle(.roundedBorder)
                                        .controlSize(.small)
                                        .multilineTextAlignment(.center))
                                },
                                interactions: { itemInteractions(item) }
                            )
                            .equatable()
                            .id(item.url)
                        }
                    }
                    .padding(IconGrid.padding)
                }
            }
        }
    }
}

/// One cell in the icon grid. `Equatable` so selection/drop/focus changes only re-evaluate
/// affected cells.
private struct PaneIconCell: View, Equatable {
    let item: FileItem
    let thumbnail: CGFloat
    let cellHeight: CGFloat
    let branch: Color?
    let isSelected: Bool
    let isActive: Bool
    let isDropTarget: Bool
    let isCut: Bool
    let isRenaming: Bool
    let renameView: () -> AnyView
    let interactions: () -> ItemInteractions

    nonisolated static func == (a: PaneIconCell, b: PaneIconCell) -> Bool {
        if a.isRenaming || b.isRenaming { return false }
        return a.item == b.item && a.thumbnail == b.thumbnail && a.cellHeight == b.cellHeight
            && a.branch == b.branch && a.isSelected == b.isSelected && a.isActive == b.isActive
            && a.isDropTarget == b.isDropTarget && a.isCut == b.isCut
    }

    var body: some View {
        VStack(spacing: 3) {
            FileThumbnail(item: item, size: thumbnail)
                .padding(IconGrid.thumbnailInset)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                    if isDropTarget {
                        shape.strokeBorder(Color.accentColor, lineWidth: 2)
                            .background(Color.accentColor.opacity(0.18), in: shape)
                    } else if isSelected {
                        shape.fill(Color.primary.opacity(isActive ? 0.14 : 0.08))
                    } else if let branch {
                        shape.fill(branch.opacity(0.28))
                    }
                }
            label.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .opacity(isCut ? 0.45 : 1)
        .frame(maxWidth: .infinity)
        .frame(height: cellHeight, alignment: .top)
        .help(item.name)
        .modifier(interactions())
    }

    @ViewBuilder private var label: some View {
        if isRenaming {
            renameView()
        } else {
            Text(item.name)
                .font(.system(size: 11))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.accentColor.opacity(isActive ? 0.85 : 0.35))
                    }
                }
                .foregroundStyle(isSelected && isActive ? Color.white : Color.primary)
        }
    }
}
