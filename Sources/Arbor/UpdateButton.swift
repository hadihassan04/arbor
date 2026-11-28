import ArborCore
import SwiftUI

/// Small round button at the bottom right of the sidebar, shown only when an update needs
/// the user: a download arrow when a release is waiting to be fetched (automatic installs
/// off), a progress ring while that download runs, and an up arrow once the new version is
/// ready, which restarts Arbor into it. Hovering spells out what a click does.
struct UpdateButton: View {
    private let updater = Updater.shared
    @ViewState private var hovered = false

    var body: some View {
        if let s = shown {
            Button(action: s.action) {
                HStack(spacing: 5) {
                    icon(s)
                    if hovered {
                        Text(s.label)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .fixedSize()
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }
                }
                .padding(.horizontal, hovered ? 9 : 5)
                .frame(height: 26)
                .frame(minWidth: 26)
                .foregroundStyle(.tint)
                .arborFloatingCard(cornerRadius: 13, shadow: 0.12)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(s.help)
            .accessibilityLabel(s.label)
            .onHover { h in withAnimation(.spring(duration: 0.25, bounce: 0.15)) { hovered = h } }
            .padding([.trailing, .bottom], 10)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func icon(_ s: Shown) -> some View {
        if let p = s.progress {
            ZStack {
                Circle().stroke(Color.accentColor.opacity(0.22), lineWidth: 2)
                Circle().trim(from: 0, to: max(0.03, p))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.2), value: p)
                Image(systemName: "arrow.down").font(.system(size: 7, weight: .bold))
            }
            .frame(width: 15, height: 15)
        } else {
            Image(systemName: s.symbol).font(.system(size: 15, weight: .medium))
        }
    }

    private struct Shown {
        var symbol: String
        var progress: Double?
        var label: String
        var help: String
        var action: () -> Void
    }

    private var shown: Shown? {
        switch updater.phase {
        case .available(let r) where !Updater.autoInstall:
            return Shown(symbol: "arrow.down.circle.fill", label: "Download \(r.version)",
                         help: "Arbor \(r.version) is available. Click to download it in the background.",
                         action: { updater.downloadNow() })
        case .downloading(let r, let p) where updater.downloadIsManual:
            return Shown(symbol: "", progress: p, label: "Downloading \(Int(p * 100))%",
                         help: "Downloading Arbor \(r.version)", action: {})
        case .ready(let r):
            return Shown(symbol: "arrow.up.circle.fill", label: "Restart to Update",
                         help: "Arbor \(r.version) is ready. Click to restart into it\(Updater.autoInstall ? ", or it installs the next time you quit" : "").",
                         action: { updater.restartToUpdate() })
        default:
            return nil
        }
    }
}
