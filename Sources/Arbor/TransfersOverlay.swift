import SwiftUI

/// Small floating list of file operations with progress, speed and cancel.
/// Empty (and invisible) when nothing is running. Place it bottom-trailing over the canvas:
///
///     CanvasView(...).overlay(alignment: .bottomTrailing) { TransfersOverlay().padding(12) }
struct TransfersOverlay: View {
    var model: TransferManager = .shared

    var body: some View {
        if !model.transfers.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Transfers").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if model.transfers.contains(where: \.isDone) {
                        Button("Clear") { model.clearFinished() }
                            .buttonStyle(.borderless).font(.caption)
                    }
                }
                ForEach(model.transfers) { t in
                    TransferRow(transfer: t, dismiss: { model.remove(t) })
                }
            }
            .padding(10)
            .frame(width: 300)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
        }
    }
}

private struct TransferRow: View {
    let transfer: Transfer
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                statusIcon
                Text(transfer.title).font(.caption).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if transfer.isDone {
                    Button(action: dismiss) { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).help("Dismiss")
                } else {
                    Button { transfer.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).help("Cancel")
                }
            }
            if !transfer.isDone {
                if let f = transfer.fraction {
                    ProgressView(value: f).controlSize(.small)
                } else {
                    ProgressView().progressViewStyle(.linear).controlSize(.small)
                }
            }
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2).monospacedDigit()
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch transfer.status {
        case .running: Image(systemName: "arrow.right.doc.on.clipboard").foregroundStyle(.secondary)
        case .finished: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .cancelled: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private var detail: String {
        let p = transfer.progress
        switch transfer.status {
        case let .failed(message): return message
        case .cancelled: return "Cancelled"
        case .finished:
            return p.totalBytes > 0 ? "Done — \(Formatters.size(p.totalBytes))" : "Done"
        case .running:
            guard transfer.measurable else { return "Working…" }
            var s = "\(p.doneItems) of \(transfer.totalItems)"
            if p.totalBytes > 0 {
                s = "\(Formatters.size(p.doneBytes)) of \(Formatters.size(p.totalBytes))"
                let speed = transfer.bytesPerSecond
                if speed > 0 { s += " — \(Formatters.size(Int64(speed)))/s" }
            }
            return s
        }
    }
}
