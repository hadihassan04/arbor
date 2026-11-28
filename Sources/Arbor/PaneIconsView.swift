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
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: IconGrid.spacing, alignment: .top),
                                       count: grid.columns),
                        spacing: IconGrid.spacing
                    ) {
                        ForEach(pane.visibleItems) { item in
                            iconCell(item, grid: grid, branch: branches(item)).id(item.url)
                        }
                    }
                    .padding(IconGrid.padding)
                    .background(OverlayScrollers(flash: hovered))
                }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                    pane.scrollY = y
                }
                .onChange(of: pane.cursor) { _, url in
                    if let url { proxy.scrollTo(url) }
                }
                .onAppear { if let url = pane.cursor { proxy.scrollTo(url) } }
            }
        }
    }

    private func iconCell(_ item: FileItem, grid: IconGrid, branch: Color?) -> some View {
        let selected = pane.selection.contains(item.url)
        return VStack(spacing: 3) {
            FileThumbnail(item: item, size: grid.thumbnail)
                .padding(IconGrid.thumbnailInset)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                    if dropRow == item.url {
                        shape.strokeBorder(Color.accentColor, lineWidth: 2)
                            .background(Color.accentColor.opacity(0.18), in: shape)
                    } else if selected {
                        shape.fill(Color.primary.opacity(isActive ? 0.14 : 0.08))
                    } else if let branch {
                        shape.fill(branch.opacity(0.28))
                    }
                }
            iconLabel(item, selected: selected)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .opacity(FileClipboard.cutItems.contains(item.url) ? 0.45 : 1)
        .frame(maxWidth: .infinity)
        .frame(height: grid.cellHeight, alignment: .top)
        .help(item.name)
        .modifier(itemInteractions(item))
    }

    @ViewBuilder private func iconLabel(_ item: FileItem, selected: Bool) -> some View {
        if pane.renaming == item.url {
            renameField(item)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .multilineTextAlignment(.center)
        } else {
            Text(item.name)
                .font(.system(size: 11))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.accentColor.opacity(isActive ? 0.85 : 0.35))
                    }
                }
                .foregroundStyle(selected && isActive ? Color.white : Color.primary)
        }
    }
}
