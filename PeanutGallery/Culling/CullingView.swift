import SwiftUI

struct CullingView: View {
    enum Exit {
        case exportKeepers, purgeDiscarded, copyKept
    }

    private struct DepartingCard: Identifiable {
        let id = UUID()
        let image: CGImage?
        let start: CGSize
        let status: TriageStatus
    }

    let session: ImportSession
    let onExit: (Exit) -> Void

    @Environment(PhotoLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var deck: CullingDeck
    @State private var drag = CGSize.zero
    @State private var departing: [DepartingCard] = []
    @State private var showsHUD = true
    @State private var isZoomed = false
    @State private var zoomToggle = 0
    @State private var keepCount = 0
    @State private var discardCount = 0
    @State private var undoCount = 0
    @State private var editing: Shot?
    @State private var isShowingBurst = false
    @AppStorage(BurstGrouper.enabledKey) private var groupsBursts = true
    @AppStorage(SharpnessAnalyzer.enabledKey) private var showsSharpness = true
    @AppStorage(ReviewTipsView.seenKey) private var hasSeenTips = false

    init(session: ImportSession, shots: [Shot], startingAt shotID: UUID?, onExit: @escaping (Exit) -> Void) {
        self.session = session
        self.onExit = onExit
        _deck = State(initialValue: CullingDeck(shots: shots, startingAt: shotID))
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.ignoresSafeArea()
                if deck.isFinished {
                    DeckSummaryView(
                        metrics: session.metrics,
                        canUndo: deck.canUndo,
                        onContinue: { deck.restart(with: session.sortedShots.filter { $0.status == .unreviewed }) },
                        onCopyKept: { exit(.copyKept) },
                        onExport: { exit(.exportKeepers) },
                        onPurge: { exit(.purgeDiscarded) },
                        onUndo: { undo(width: proxy.size.width) },
                        onClose: { dismiss() }
                    )
                }
                cards(width: proxy.size.width)
                ForEach(departing) { card in
                    DepartingCardView(
                        image: card.image, start: card.start, status: card.status, width: proxy.size.width
                    ) {
                        departing.removeAll { $0.id == card.id }
                    }
                }
                if showsHUD && !isZoomed && !deck.isFinished {
                    hud(width: proxy.size.width).transition(.opacity).zIndex(3).accessibilityHidden(!hasSeenTips)
                }
                if !hasSeenTips {
                    ReviewTipsView { withAnimation { hasSeenTips = true } }.transition(.opacity).zIndex(4)
                }
                CullingKeyCommands { handle($0, width: proxy.size.width) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(!showsHUD || isZoomed)
        .persistentSystemOverlays(showsHUD ? .automatic : .hidden)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.9), trigger: keepCount)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: discardCount)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.5), trigger: undoCount)
        .onChange(of: deck.index, initial: true) { prewarm() }
        .fullScreenCover(isPresented: $isShowingBurst) {
            if let burst = deck.currentBurst {
                BurstView(shots: burst, startingAt: deck.current?.id) { deck.decide($0) }
            }
        }
        .fullScreenCover(item: $editing) { shot in
            if let source = library.imageSource(for: shot) { EditorView(shot: shot, source: source) }
        }
        .onDisappear { try? library.context.save() }
    }

    // MARK: Cards

    private func cards(width: CGFloat) -> some View {
        let progress = min(1, abs(drag.width) / SwipeResolver.threshold(width: width))
        // Keyed by shot, so the waiting card becomes the top card without reloading its image.
        let visible = [deck.next, deck.current].compactMap { $0 }
        return ForEach(visible, id: \.id) { shot in
            let isTop = shot.id == deck.current?.id
            DeckCard(
                shot: shot,
                source: library.imageSource(for: shot),
                isTop: isTop,
                zoomToggle: isTop ? zoomToggle : 0,
                onTap: { withAnimation(.easeInOut(duration: 0.15)) { showsHUD.toggle() } },
                onZoomChanged: { zoomed in
                    guard shot.id == deck.current?.id else { return }
                    withAnimation(.easeInOut(duration: 0.15)) { isZoomed = zoomed }
                },
                onDrag: { drag = $0 },
                onDragEnded: { end in finishDrag(end, width: width) }
            )
            .overlay { if isTop { SwipeFeedback(offset: drag.width, progress: progress) } }
            .modifier(CardOffset(offset: isTop ? drag : .zero, width: width))
            .scaleEffect(isTop ? 1 : 0.95 + 0.05 * progress)
            .allowsHitTesting(isTop)
            .accessibilityHidden(!isTop || !hasSeenTips)
            .zIndex(isTop ? 1 : 0)
        }
    }

    private func finishDrag(_ end: (translation: CGSize, velocity: CGSize)?, width: CGFloat) {
        if let end, let status = SwipeResolver.resolve(
            translation: end.translation, velocity: end.velocity, width: width
        ) {
            decide(status)
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { drag = .zero }
        }
    }

    /// Advances immediately and lets the old card fly off on its own, so culling speed is never
    /// limited by the animation.
    private func decide(_ status: TriageStatus) {
        guard let shot = deck.current else { return }
        let image = library.images.cached(shot.id, size: .deck) ?? library.images.cached(shot.id, size: .grid)
        departing.append(DepartingCard(image: image, start: drag, status: status))
        drag = .zero
        isZoomed = false
        deck.decide(status)
        if status == .kept { keepCount += 1 } else { discardCount += 1 }
    }

    private func undo(width: CGFloat) {
        guard let undone = deck.undo() else { return }
        undoCount += 1
        isZoomed = false
        drag = CGSize(width: undone == .kept ? width * 1.2 : -width * 1.2, height: 0)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drag = .zero }
    }

    private func prewarm() {
        library.images.prewarm(deck.prewarmWindow.compactMap(library.imageSource), size: .deck)
    }

    private func exit(_ reason: Exit) {
        onExit(reason)
        dismiss()
    }

    // MARK: HUD

    private func hud(width: CGFloat) -> some View {
        VStack {
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
                }
                .background(.ultraThinMaterial, in: .circle)
                .accessibilityLabel("Close")
                Spacer(minLength: 0)
                if let shot = deck.current { details(of: shot) }
                Spacer(minLength: 0)
                Text("\(deck.index + 1) / \(deck.shots.count)")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 12).frame(height: 44)
                    .background(.ultraThinMaterial, in: .capsule)
                    .accessibilityLabel("Photo \(deck.index + 1) of \(deck.shots.count)")
            }
            if groupsBursts, let burst = deck.currentBurst, let shot = deck.current {
                let position = (burst.firstIndex { $0.id == shot.id } ?? 0) + 1
                Button { isShowingBurst = true } label: {
                    Label("Burst \(position) of \(burst.count)", systemImage: "square.stack.3d.down.right")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).frame(height: 36)
                        .background(.ultraThinMaterial, in: .capsule)
                        .frame(minHeight: 44)
                }
                .accessibilityHint("Shows the whole burst")
            }
            Spacer()
            HStack(spacing: 20) {
                CullButton("Discard", systemImage: "xmark", color: .discard) { decide(.discarded) }
                CullButton("Undo", systemImage: "arrow.uturn.backward", color: .white, size: 52) { undo(width: width) }
                    .disabled(!deck.canUndo)
                    .opacity(deck.canUndo ? 1 : 0.4)
                CullButton("Edit", systemImage: "slider.horizontal.3", color: .white, size: 52) { editing = deck.current }
                CullButton("Keep", systemImage: "checkmark", color: .keep) { decide(.kept) }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func details(of shot: Shot) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Text(shot.baseName).font(.subheadline.weight(.semibold)).lineLimit(1)
                FormatPill(text: shot.formatLabel)
                if shot.status != .unreviewed {
                    Image(systemName: shot.status.symbol)
                        .font(.caption).foregroundStyle(shot.status.color)
                        .accessibilityLabel(shot.status.title)
                }
            }
            if let exif = shot.exifSummary {
                Text(exif).font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            if showsSharpness, SharpnessAnalyzer.isSoft(shot.sharpness) {
                Label("May be soft", systemImage: "camera.metering.unknown")
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.sunshine)
            }
        }
        .shadow(color: .black, radius: 4)
    }

    private func handle(_ command: CullingCommand, width: CGFloat) {
        guard hasSeenTips else { return }
        switch command {
        case .keep: decide(.kept)
        case .discard: decide(.discarded)
        case .undo: undo(width: width)
        case .edit: editing = deck.current
        case .toggleZoom: if !deck.isFinished { zoomToggle += 1 }
        }
    }
}

// MARK: - Card pieces

/// A zoomable photo that loads full resolution when zoomed in.
struct DeckCard: View {
    let shot: Shot
    let source: ImageSource?
    let isTop: Bool
    let zoomToggle: Int
    let onTap: () -> Void
    let onZoomChanged: (Bool) -> Void
    let onDrag: (CGSize) -> Void
    let onDragEnded: ((translation: CGSize, velocity: CGSize)?) -> Void

    @Environment(PhotoLibrary.self) private var library
    @State private var preview: CGImage?
    @State private var fullResolution: CGImage?
    @State private var isZoomed = false
    @State private var didFail = false

    var body: some View {
        ZStack {
            Color.black
            ZoomablePhotoView(
                preview: preview ?? library.images.cached(shot.id, size: .deck) ?? library.images.cached(shot.id, size: .grid),
                fullResolution: fullResolution,
                pixelWidth: shot.pixelWidth.map { Int(Double($0) * (source?.recipe?.crop?.width ?? 1)) },
                zoomToggle: zoomToggle,
                onTap: onTap,
                onZoomChanged: {
                    isZoomed = $0
                    onZoomChanged($0)
                },
                onDrag: onDrag,
                onDragEnded: onDragEnded
            )
            .accessibilityLabel(shot.baseName)
            if didFail {
                Label("Can’t show this photo", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
            if isZoomed && fullResolution == nil {
                ProgressView().controlSize(.small)
                    .padding(8).background(.ultraThinMaterial, in: .circle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding()
                    .allowsHitTesting(false)
                    .accessibilityLabel("Loading full resolution")
            }
        }
        .ignoresSafeArea()
        .task(id: source) {
            guard let source else { return }
            fullResolution = nil
            preview = await library.images.preview(for: source, size: .deck)
            didFail = preview == nil
        }
        .task(id: isZoomed) {
            guard isZoomed, fullResolution == nil, let source else { return }
            let image = await library.images.fullResolution(for: source)
            if !Task.isCancelled { fullResolution = image ?? preview }
        }
    }
}

/// Slides a card sideways with a slight tilt, as if turned from below.
private struct CardOffset: ViewModifier {
    let offset: CGSize
    let width: CGFloat

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(Double(offset.width / max(width, 1)) * 8), anchor: .bottom)
            .offset(x: offset.width, y: offset.height * 0.4)
    }
}

/// Edge glow and badge showing what letting go would do.
private struct SwipeFeedback: View {
    let offset: CGFloat
    let progress: CGFloat

    var body: some View {
        let status: TriageStatus = offset > 0 ? .kept : .discarded
        let isKeep = status == .kept
        ZStack(alignment: isKeep ? .leading : .trailing) {
            LinearGradient(
                colors: [status.color.opacity(0.45), .clear],
                startPoint: isKeep ? .leading : .trailing,
                endPoint: UnitPoint(x: isKeep ? 0.3 : 0.7, y: 0.5)
            )
            Label(isKeep ? "Keep" : "Discard", systemImage: status.symbol)
                .font(.title2.bold())
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(status.color, in: .capsule)
                .foregroundStyle(.black)
                .padding(24)
        }
        .opacity(progress)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct DepartingCardView: View {
    let image: CGImage?
    let start: CGSize
    let status: TriageStatus
    let width: CGFloat
    let onFinished: () -> Void
    @State private var hasLeft = false

    var body: some View {
        let exitX = status == .kept ? width * 1.3 : -width * 1.3
        ZStack {
            Color.black
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            }
        }
        .ignoresSafeArea()
        .overlay { SwipeFeedback(offset: exitX, progress: 1) }
        .modifier(CardOffset(offset: hasLeft ? CGSize(width: exitX, height: start.height) : start, width: width))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .zIndex(2)
        .onAppear {
            withAnimation(.easeOut(duration: 0.28)) { hasLeft = true } completion: { onFinished() }
        }
    }
}

private struct CullButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    let color: Color
    let size: CGFloat
    let action: () -> Void

    init(
        _ title: LocalizedStringKey, systemImage: String, color: Color, size: CGFloat = 68,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.color = color
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title2.bold())
                .foregroundStyle(color)
                .frame(width: size, height: size)
                .background(.ultraThinMaterial, in: .circle)
        }
        .accessibilityLabel(title)
    }
}
