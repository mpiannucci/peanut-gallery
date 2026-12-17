import SwiftUI

/// Shown over the deck the first time it opens.
struct ReviewTipsView: View {
    /// Renamed when a new gesture is added, so everyone sees the tips once more.
    static let seenKey = "hasSeenReviewTipsWithMaybe"
    let onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Text("Pick your favorites").font(.largeTitle.bold())
                tip("arrow.right", .keep, "Swipe right to keep", "Export your keepers whenever you’re ready.")
                tip("arrow.left", .discard, "Swipe left to discard", "Nothing is deleted yet, and Undo takes you back.")
                tip("arrow.up", .sunshine, "Swipe up for maybe", "Not sure yet? Compare your maybes side by side later.")
                tip("plus.magnifyingglass", .sunshine, "Double-tap to check focus", "Zooms to full size. Pinch works too.")
                tip("slider.horizontal.3", .sunshine, "Edit as you go", "Your original file never changes.")
                Button(action: onDone) { Text("Start Reviewing").frame(maxWidth: .infinity) }
                    .prominentAction()
                    .controlSize(.large)
                    .padding(.top, 8)
            }
            .frame(maxWidth: 420)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(.white)
        .background(Color.black.opacity(0.88).ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
    }

    private func tip(
        _ symbol: String, _ color: Color, _ title: LocalizedStringKey, _ detail: LocalizedStringKey
    ) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.title2.bold()).foregroundStyle(color).frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.white.opacity(0.7))
            }
        }
        .accessibilityElement(children: .combine)
    }
}
