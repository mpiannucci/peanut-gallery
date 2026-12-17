import SwiftUI

struct CullingView: View {
    enum Exit {
        case exportKeepers, purgeDiscarded, copyKept
    }

    private struct CompareRequest: Identifiable {
        let id = UUID()
        let shots: [Shot]
        var startID: UUID?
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
    @State private var compareRequest: CompareRequest?
    @State private var maybeCount = 0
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
                        onMaybes: settleMaybes,
                        onCopyKept: { exit(.copyKept) },
                        onExport: { exit(.exportKeepers) },
                        onPurge: { exit(.purgeDiscarded) },
                        onUndo: { undo(in: proxy.size) },
                        onClose: { dismiss() }
                    )
                }
                cards(in: proxy.size)
                ForEach(departing) { card in
                    DepartingCardView(
                        image: card.image, start: card.start, status: card.status, container: proxy.size
                    ) {
                        departing.removeAll { $0.id == card.id }
                    }
                }
                if showsHUD && !isZoomed && !deck.isFinished {
                    hud(in: proxy.size).transition(.opacity).zIndex(3).accessibilityHidden(!hasSeenTips)
                }
                if !hasSeenTips {
                    ReviewTipsView { withAnimation { hasSeenTips = true } }.transition(.opacity).zIndex(4)
                }
                CullingKeyCommands { handle($0, in: proxy.size) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(!showsHUD || isZoomed)
        .persistentSystemOverlays(showsHUD ? .automatic : .hidden)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.9), trigger: keepCount)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: discardCount)
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.6), trigger: maybeCount)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.5), trigger: undoCount)
        .onChange(of: deck.index, initial: true) { prewarm() }
        .fullScreenCover(isPresented: $isShowingBurst) {
            if let burst = deck.currentBurst {
                BurstView(shots: burst, startingAt: deck.current?.id) { deck.decide($0) }
            }
        }
        .fullScreenCover(item: $compareRequest) { request in
            CompareView(shots: request.shots, startingAt: request.startID) { deck.record($0) }
        }
        .fullScreenCover(item: $editing) { shot in
            if let source = library.imageSource(for: shot) { EditorView(shot: shot, source: source) }
        }
        .onDisappear { try? library.context.save() }
    }

    // MARK: Cards

    private func cards(in size: CGSize) -> some View {
        let width = size.width
        let progress = SwipeResolver.progress(of: drag, width: width)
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
            .overlay {
                if isTop, let status = SwipeResolver.direction(of: drag) {
                    SwipeFeedback(status: status, progress: progress)
                }
            }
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
        switch status {
        case .kept: keepCount += 1
        case .maybe: maybeCount += 1
        case .discarded, .unreviewed: discardCount += 1
        }
    }

    private func undo(in size: CGSize) {
        guard let undone = deck.undo() else { return }
        undoCount += 1
        isZoomed = false
        guard !deck.isFinished else { return }
        drag = undone.exit(in: size)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drag = .zero }
    }

    /// Shows the current photo against the ones taken around it.
    private func compare() {
        guard let shot = deck.current else { return }
        let shots = CompareModel.neighbors(of: shot, in: session.sortedShots)
        if shots.count > 1 { compareRequest = CompareRequest(shots: shots, startID: shot.id) }
    }

    private func settleMaybes() {
        let maybes = session.sortedShots.filter { $0.status == .maybe }
        if maybes.count > 1 { compareRequest = CompareRequest(shots: maybes) } else { deck.restart(with: maybes) }
    }

    private func prewarm() {
        library.images.prewarm(deck.prewarmWindow.compactMap(library.imageSource), size: .deck)
    }

    private func exit(_ reason: Exit) {
        onExit(reason)
        dismiss()
    }

    // MARK: HUD

    private func hud(in size: CGSize) -> some View {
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
            HStack(spacing: 10) {
                if groupsBursts, let burst = deck.currentBurst, let shot = deck.current {
                    let position = (burst.firstIndex { $0.id == shot.id } ?? 0) + 1
                    pill("Burst \(position) of \(burst.count)", "square.stack.3d.down.right") { isShowingBurst = true }
                        .accessibilityHint("Shows the whole burst")
                }
                if session.shots.count > 1 {
                    pill("Compare", "square.split.2x1", action: compare)
                        .accessibilityHint("Shows this photo next to the ones around it")
                }
            }
            Spacer()
            HStack(spacing: 12) {
                CullButton("Discard", systemImage: "xmark", color: .discard) { decide(.discarded) }
                CullButton("Undo", systemImage: "arrow.uturn.backward", color: .white, size: 48) { undo(in: size) }
                    .disabled(!deck.canUndo)
                    .opacity(deck.canUndo ? 1 : 0.4)
                CullButton("Maybe", systemImage: "questionmark", color: .sunshine, size: 60) { decide(.maybe) }
                CullButton("Edit", systemImage: "slider.horizontal.3", color: .white, size: 48) { editing = deck.current }
                CullButton("Keep", systemImage: "checkmark", color: .keep) { decide(.kept) }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func pill(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).frame(height: 36)
                .background(.ultraThinMaterial, in: .capsule)
                .frame(minHeight: 44)
        }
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

    private func handle(_ command: CullingCommand, in size: CGSize) {
        guard hasSeenTips else { return }
        switch command {
        case .keep: decide(.kept)
        case .discard: decide(.discarded)
        case .maybe: decide(.maybe)
        case .undo: undo(in: size)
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
    var link: ZoomLink?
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
                link: link,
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
            // With two photos on screen, hold their full-size versions only while they're needed.
            if !isZoomed, link != nil { fullResolution = nil }
            guard isZoomed, fullResolution == nil, let source else { return }
            let image = await library.images.fullResolution(for: source)
            if !Task.isCancelled { fullResolution = image ?? preview }
        }
    }
}

/// Slides a card sideways with a slight tilt, as if turned from below, or straight up.
private struct CardOffset: ViewModifier {
    let offset: CGSize
    let width: CGFloat

    func body(content: Content) -> some View {
        // Follows the finger fully when pulled up, and only loosely when pulled sideways.
        let up = max(0, -offset.height)
        let follow = up > 0 ? 0.4 + 0.6 * up / (up + abs(offset.width)) : 0.4
        content
            .rotationEffect(.degrees(Double(offset.width / max(width, 1)) * 8), anchor: .bottom)
            .offset(x: offset.width, y: offset.height * follow)
    }
}

/// Edge glow and badge showing what letting go would do.
private struct SwipeFeedback: View {
    let status: TriageStatus
    let progress: CGFloat

    var body: some View {
        let (title, alignment, start, end): (LocalizedStringKey, Alignment, UnitPoint, UnitPoint) = switch status {
        case .kept: ("Keep", .leading, .leading, UnitPoint(x: 0.3, y: 0.5))
        case .maybe: ("Maybe", .bottom, .bottom, UnitPoint(x: 0.5, y: 0.7))
        case .discarded, .unreviewed: ("Discard", .trailing, .trailing, UnitPoint(x: 0.7, y: 0.5))
        }
        ZStack(alignment: alignment) {
            LinearGradient(colors: [status.color.opacity(0.45), .clear], startPoint: start, endPoint: end)
            Label(title, systemImage: status.symbol)
                .font(.title2.bold())
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(status.color, in: .capsule)
                .foregroundStyle(.black)
                .padding(24)
                .padding(.bottom, status == .maybe ? 110 : 0)
        }
        .opacity(progress)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private extension TriageStatus {
    /// Where a card goes once it is given this status.
    func exit(in size: CGSize) -> CGSize {
        switch self {
        case .kept: CGSize(width: size.width * 1.3, height: 0)
        case .discarded: CGSize(width: -size.width * 1.3, height: 0)
        case .maybe: CGSize(width: 0, height: -size.height * 1.3)
        case .unreviewed: .zero
        }
    }
}

private struct DepartingCardView: View {
    let image: CGImage?
    let start: CGSize
    let status: TriageStatus
    let container: CGSize
    let onFinished: () -> Void
    @State private var hasLeft = false

    var body: some View {
        let exit = status.exit(in: container)
        let end = CGSize(width: exit.width == 0 ? start.width : exit.width, height: exit.height == 0 ? start.height : exit.height)
        ZStack {
            Color.black
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            }
        }
        .ignoresSafeArea()
        .overlay { SwipeFeedback(status: status, progress: 1) }
        .modifier(CardOffset(offset: hasLeft ? end : start, width: container.width))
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
