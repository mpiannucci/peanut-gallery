import SwiftUI

/// Scrubs through a burst to pick the frames worth keeping.
struct BurstView: View {
    let shots: [Shot]
    let onDecide: ([UUID: TriageStatus]) -> Void

    @Environment(PhotoLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SharpnessAnalyzer.enabledKey) private var showsSharpness = true
    @State private var index: Int
    @State private var keepers: Set<UUID>
    @State private var isZoomed = false
    @State private var editing: Shot?

    init(shots: [Shot], startingAt shotID: UUID? = nil, onDecide: @escaping ([UUID: TriageStatus]) -> Void) {
        self.shots = shots
        self.onDecide = onDecide
        _index = State(initialValue: shots.firstIndex { $0.id == shotID } ?? 0)
        _keepers = State(initialValue: Set(shots.filter { $0.status == .kept }.map(\.id)))
    }

    private var current: Shot { shots[index] }

    var body: some View {
        let sharpest = showsSharpness ? BurstGrouper.sharpest(of: shots)?.id : nil
        ZStack {
            Color.black.ignoresSafeArea()
            CullingKeyCommands { command in
                if let swipe = command.swipe { _ = act(swipe) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            SwipeCard(
                shot: current,
                previous: index > 0 ? shots[index - 1] : nil,
                next: index + 1 < shots.count ? shots[index + 1] : nil,
                onZoomChanged: { zoomed in withAnimation(.easeInOut(duration: 0.15)) { isZoomed = zoomed } },
                onSwipe: act
            )
            if !isZoomed {
                VStack(spacing: 0) {
                    header(isSharpest: current.id == sharpest)
                    Spacer()
                    controls(sharpest: sharpest)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .transition(.opacity)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.selection, trigger: index)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.9), trigger: keepers)
        .onChange(of: index, initial: true) { prewarmNeighbors() }
        .fullScreenCover(item: $editing) { shot in
            if let source = library.imageSource(for: shot) { EditorView(shot: shot, source: source) }
        }
        .onAppear { library.images.prewarm(shots.compactMap(library.imageSource), size: .grid) }
    }

    private func header(isSharpest: Bool) -> some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
            }
            .background(.ultraThinMaterial, in: .circle)
            .accessibilityLabel("Close")
            Spacer()
            VStack(spacing: 2) {
                Text("Burst of \(shots.count)").font(.subheadline.weight(.semibold))
                if isSharpest {
                    Label("Sharpest", systemImage: "sparkle").font(.caption).foregroundStyle(Color.sunshine)
                } else {
                    Text(current.baseName).font(.caption).foregroundStyle(.white.opacity(0.75))
                }
            }
            .shadow(color: .black, radius: 4)
            Spacer()
            Text("\(index + 1) / \(shots.count)")
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .padding(.horizontal, 12).frame(height: 44)
                .background(.ultraThinMaterial, in: .capsule)
        }
    }

    private func controls(sharpest: UUID?) -> some View {
        let isKept = keepers.contains(current.id)
        return VStack(spacing: 14) {
            Filmstrip(shots: shots, index: index, keepers: keepers, sharpest: sharpest, onMove: move)
            HStack(spacing: 12) {
                Button { editing = current } label: {
                    Image(systemName: "slider.horizontal.3").frame(minHeight: 34)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .accessibilityLabel("Edit")
                Button { keepers.formSymmetricDifference([current.id]) } label: {
                    Label(isKept ? "Keeping" : "Keep This", systemImage: isKept ? "checkmark.circle.fill" : "circle")
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.bordered)
                .tint(isKept ? .keep : .white)
                Button(action: finish) {
                    Text(keepers.isEmpty ? "Discard All" : "Keep \(keepers.count), Discard Rest")
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .tint(keepers.isEmpty ? .discard : .sunshine)
                .foregroundStyle(keepers.isEmpty ? .white : Color.ink)
            }
            .fontWeight(.semibold)
        }
        .frame(maxWidth: 560)
    }

    /// Up and down settle this frame and go on to the next, just like the review deck. Returns
    /// whether that changed the frame.
    private func act(_ swipe: DeckSwipe) -> Bool {
        let start = index
        switch swipe {
        case .keep: keepers.insert(current.id)
        case .discard: keepers.remove(current.id)
        case .next, .previous: break
        }
        isZoomed = false
        move(to: index + (swipe == .previous ? -1 : 1))
        return index != start
    }

    private func prewarmNeighbors() {
        let nearby = [0, 1, -1, 2].map { index + $0 }.filter(shots.indices.contains).map { shots[$0] }
        library.images.prewarm(nearby.compactMap(library.imageSource), size: .deck)
    }

    private func move(to newIndex: Int) {
        index = min(max(newIndex, 0), shots.count - 1)
    }

    private func finish() {
        onDecide(Dictionary(uniqueKeysWithValues: shots.map { ($0.id, keepers.contains($0.id) ? .kept : .discarded) }))
        dismiss()
    }
}

/// Every frame side by side. Dragging along it moves through the burst.
private struct Filmstrip: View {
    let shots: [Shot]
    let index: Int
    let keepers: Set<UUID>
    let sharpest: UUID?
    let onMove: (Int) -> Void
    @Environment(PhotoLibrary.self) private var library

    var body: some View {
        GeometryReader { proxy in
            let width = min(60, proxy.size.width / CGFloat(shots.count))
            HStack(spacing: 0) {
                ForEach(Array(shots.enumerated()), id: \.element.id) { position, shot in
                    VStack(spacing: 4) {
                        Image(systemName: "sparkle").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.sunshine)
                            .opacity(shot.id == sharpest ? 1 : 0)
                        ThumbnailView(source: library.imageSource(for: shot))
                            .frame(width: max(1, width - 1), height: 52)
                            .overlay(alignment: .bottom) {
                                if keepers.contains(shot.id) { Color.keep.frame(height: 5) }
                            }
                            .overlay {
                                if position == index { Rectangle().strokeBorder(Color.white, lineWidth: 2) }
                            }
                    }
                    .frame(width: width)
                    .zIndex(position == index ? 1 : 0)
                }
            }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0).onChanged {
                    onMove(Int(($0.location.x / width).rounded(.down)))
                }
            )
            .frame(maxWidth: .infinity)
        }
        .frame(height: 70)
        .accessibilityElement()
        .accessibilityLabel("Burst position")
        .accessibilityValue("\(index + 1) of \(shots.count)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onMove(index + 1)
            case .decrement: onMove(index - 1)
            @unknown default: break
            }
        }
    }
}
