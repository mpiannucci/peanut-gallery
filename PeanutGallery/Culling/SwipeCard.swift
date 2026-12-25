import SwiftUI

/// One photo with the same swipes as the review deck, for screens that keep their own place.
struct SwipeCard: View {
    private struct Departing: Identifiable {
        let id = UUID()
        let image: CGImage?
        let start: CGSize
        let status: TriageStatus
    }

    private struct Neighbor: Identifiable {
        let shot: Shot
        let place: CGFloat
        var id: UUID { shot.id }
    }

    let shot: Shot
    let previous: Shot?
    let next: Shot?
    var link: ZoomLink?
    var isFullScreen = true
    var onTap: () -> Void = {}
    var onZoomChanged: (Bool) -> Void = { _ in }
    /// Acts on a swipe and returns whether a different photo is now showing.
    let onSwipe: (DeckSwipe) -> Bool

    @Environment(PhotoLibrary.self) private var library
    @State private var drag = SwipeDrag()
    @State private var departing: [Departing] = []

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let pageWidth = proxy.size.width + insets.leading + insets.trailing + 20
            ZStack {
                ForEach(neighbors) { neighbor in
                    // While deciding, the next photo waits underneath.
                    let isBeneath = !drag.isPaging && neighbor.place > 0 && isFullScreen
                    StillCard(image: cachedImage(of: neighbor.shot))
                        .offset(x: isBeneath ? 0 : neighbor.place * pageWidth + drag.offset.width)
                        .opacity(drag.isPaging || isBeneath ? 1 : 0)
                }
                DeckCard(
                    shot: shot,
                    source: library.imageSource(for: shot),
                    isTop: true,
                    zoomToggle: 0,
                    link: link,
                    onTap: onTap,
                    onZoomChanged: onZoomChanged,
                    onDrag: { drag.follow($0, hasPrevious: previous != nil, hasNext: next != nil) },
                    onDragEnded: { finish($0, width: proxy.size.width, pageWidth: pageWidth) }
                )
                .id(shot.id)
                .overlay {
                    if !drag.isPaging, drag.offset.height != 0 {
                        SwipeFeedback(
                            status: drag.offset.height < 0 ? .kept : .discarded,
                            progress: SwipeResolver.progress(of: drag.offset.height, width: proxy.size.width),
                            isFullScreen: isFullScreen
                        )
                    }
                }
                .offset(drag.offset)
                .zIndex(1)
                ForEach(departing) { card in
                    DepartingCardView(
                        image: card.image, start: card.start, status: card.status,
                        container: proxy.size, isFullScreen: isFullScreen
                    ) {
                        departing.removeAll { $0.id == card.id }
                    }
                }
            }
        }
    }

    private var neighbors: [Neighbor] {
        [previous.map { Neighbor(shot: $0, place: -1) }, next.map { Neighbor(shot: $0, place: 1) }].compactMap(\.self)
    }

    private func cachedImage(of shot: Shot) -> CGImage? {
        library.images.cached(shot.id, size: .deck) ?? library.images.cached(shot.id, size: .grid)
    }

    private func finish(_ end: (translation: CGSize, velocity: CGSize)?, width: CGFloat, pageWidth: CGFloat) {
        let image = cachedImage(of: shot)
        guard let swipe = drag.finish(end, width: width), onSwipe(swipe) else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { drag.offset = .zero }
            return
        }
        switch swipe {
        case .keep, .discard:
            departing.append(Departing(image: image, start: drag.offset, status: swipe == .keep ? .kept : .discarded))
            drag = SwipeDrag()
        case .next, .previous:
            drag.shift(by: swipe == .next ? 1 : -1, pageWidth: pageWidth)
            withAnimation(.snappy(duration: 0.25)) { drag.offset = .zero }
        }
    }
}

/// A photo that is only passing by, shown from memory.
private struct StillCard: View {
    let image: CGImage?

    var body: some View {
        ZStack {
            Color.black
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
