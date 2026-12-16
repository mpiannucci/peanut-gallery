import SwiftUI

struct DeckSummaryView: View {
    let metrics: SessionMetrics
    let canUndo: Bool
    let onContinue: () -> Void
    let onCopyKept: () -> Void
    let onExport: () -> Void
    let onPurge: () -> Void
    let onUndo: () -> Void
    let onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Text(metrics.unreviewed == 0 ? "All reviewed" : "End of this set")
                    .font(.largeTitle.bold())
                HStack(alignment: .top, spacing: 40) {
                    stat(metrics.kept, status: .kept, detail: nil)
                    stat(
                        metrics.discarded, status: .discarded,
                        detail: metrics.reclaimableDiscardedBytes > 0 ? "\(metrics.reclaimableDiscardedBytes.formattedBytes) to reclaim" : nil
                    )
                }
                VStack(spacing: 12) {
                    if metrics.unreviewed > 0 {
                        button("Review \(metrics.unreviewed) Remaining", "rectangle.stack", onContinue)
                            .prominentAction()
                    }
                    if metrics.keptOnCard > 0 {
                        button("Copy Keepers to Device", "sdcard", onCopyKept)
                            .prominentAction()
                    } else if metrics.kept > 0 {
                        button("Export Keepers", "square.and.arrow.up", onExport)
                            .prominentAction()
                    }
                    if metrics.discarded > 0 {
                        button(metrics.discardedFileCount > 0 ? "Delete Discarded" : "Remove Discarded", "trash", onPurge).buttonStyle(.bordered).tint(.discard)
                    }
                    button("Back to Session", "square.grid.2x2", onClose).buttonStyle(.bordered).tint(.white)
                    if canUndo {
                        Button("Undo Last", systemImage: "arrow.uturn.backward", action: onUndo)
                            .tint(.white).padding(.top, 8)
                    }
                }
                .frame(maxWidth: 360)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(.white)
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity)
        }
        .controlSize(.large)
    }

    private func stat(_ count: Int, status: TriageStatus, detail: String?) -> some View {
        VStack(spacing: 4) {
            Text("\(count)").font(.system(size: 52, weight: .bold)).monospacedDigit()
                .foregroundStyle(status.color)
            Text(status.title).font(.headline)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.white.opacity(0.7)) }
        }
        .accessibilityElement(children: .combine)
    }
}
