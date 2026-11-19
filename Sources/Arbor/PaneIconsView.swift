import AppKit
import ArborCore
import SwiftUI

/// Icon mode of a folder pane: a bar with sort buttons and a thumbnail size slider,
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
            Spacer(minLength: 4)
            Button { stepThumbnailSize(by: -1) } label: { Image(systemName: "photo").font(.system(size: 9)) }
                .buttonStyle(.plain)
                .help("Smaller icons")
            Slider(value: $pane.thumbnailSize, in: IconGrid.thumbnailRange)
                .controlSize(.mini)
                .frame(width: 90)
                .help("Icon size")
            Button { stepThumbnailSize(by: 1) } label: { Image(systemName: "photo").font(.system(size: 13)) }
                .buttonStyle(.plain)
                .help("Larger icons")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: Metrics.columnHeaderHeight)
    }

    /// Jumps to the next smaller/larger size preset.
    private func stepThumbnailSize(by direction: Int) {
        let sizes = ThumbnailSizePreset.allCases.map(\.rawValue)
        let current = pane.thumbnailSize
        let next = direction > 0 ? sizes.first { $0 > current + 0.5 } : sizes.last { $0 < current - 0.5 }
        pane.thumbnailSize = next ?? (direction > 0 ? IconGrid.thumbnailRange.upperBound : IconGrid.thumbnailRange.lowerBound)
    }

    // MARK: Grid

    var iconGrid: some View {
        GeometryReader { geo in
            let grid = IconGrid(width: geo.size.width, thumbnail: pane.thumbnailSize)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: IconGrid.spacing, alignment: .top),
                                       count: grid.columns),
                        spacing: IconGrid.spacing
                    ) {
                        ForEach(pane.visibleItems) { item in
                            iconCell(item, grid: grid).id(item.url)
                        }
                    }
                    .padding(IconGrid.padding)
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

    private func iconCell(_ item: FileItem, grid: IconGrid) -> some View {
        let selected = pane.selection.contains(item.url)
        let branch = model.childBranchColor(for: item, in: pane.id)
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
