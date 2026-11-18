import ArborCore
import SwiftUI

struct StatusBar: View {
    let model: CanvasModel

    var body: some View {
        HStack(spacing: 12) {
            Text(selectionText)
            Spacer()
            Text(SearchController.shared.statusText)
            if let free = freeSpace { Text("\(free) free") }
            Text("\(model.graph.count) panes")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(.bar)
    }

    private var selectionText: String {
        guard let p = model.active else { return "No pane" }
        let n = p.selection.count
        if n == 0 { return "\(p.visibleItems.count) items" }
        let bytes = p.selectedItems.compactMap(\.size).reduce(0, +)
        let size = bytes > 0 ? ", \(Formatters.size(bytes))" : ""
        return n == 1 ? "1 item selected\(size)" : "\(n) items selected\(size)"
    }

    private var freeSpace: String? {
        guard let url = model.active?.url,
              let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return Formatters.size(bytes)
    }
}
