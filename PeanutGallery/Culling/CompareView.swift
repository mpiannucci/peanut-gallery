import SwiftUI

/// Two photos at once, zooming and panning together, with every candidate in a strip below.
struct CompareView: View {
    /// Called once on the way out with every shot whose status changed.
    let onFinish: ([CompareModel.Change]) -> Void

    /// Opened to weigh up one photo, with no expectation of deciding them all.
    private let isQuickLook: Bool
    @Environment(PhotoLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var model: CompareModel
    @State private var link = ZoomLink()
    @State private var keepCount = 0
    @State private var discardCount = 0

    init(shots: [Shot], startingAt shotID: UUID? = nil, onFinish: @escaping ([CompareModel.Change]) -> Void) {
        self.onFinish = onFinish
        isQuickLook = shotID != nil
        _model = State(initialValue: CompareModel(shots: shots, startingAt: shotID))
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = proxy.size.width > proxy.size.height
                ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 6))
            VStack(spacing: 8) {
                header
                layout {
                    pane(0)
                    pane(1)
                }
                if model.shots.count > 2 { CompareStrip(model: model) }
            }
            .padding(.vertical, 8)
        }
        .background(Color.black.ignoresSafeArea())
        .background { CullingKeyCommands(perform: handle).accessibilityHidden(true) }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.9), trigger: keepCount)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: discardCount)
        .onAppear { library.images.prewarm(model.shots.compactMap(library.imageSource), size: .grid) }
        .onChange(of: model.panes, initial: true) { prewarmNext() }
    }

    private var header: some View {
        let left = model.undecidedCount
        return ZStack {
            Text(isQuickLook ? "Compare" : left == 0 ? "All decided" : "\(left) to decide")
                .font(.subheadline.weight(.semibold)).monospacedDigit()
            HStack {
                Button { model.undo() } label: {
                    Image(systemName: "arrow.uturn.backward").font(.headline).frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: .circle)
                }
                .disabled(!model.canUndo)
                .opacity(model.canUndo ? 1 : 0.4)
                .accessibilityLabel("Undo")
                Spacer()
                let done = Button(action: finish) { Text("Done").fontWeight(.semibold) }
                if left == 0 || isQuickLook { done.prominentAction() } else { done.buttonStyle(.bordered).tint(.white) }
            }
        }
        .padding(.horizontal)
    }

    private func pane(_ index: Int) -> some View {
        let shot = model.shot(in: index)
        return VStack(spacing: 0) {
            SwipeCard(
                shot: shot,
                previous: model.neighbor(of: index, by: -1),
                next: model.neighbor(of: index, by: 1),
                link: link,
                isFullScreen: false,
                onTap: { model.active = index },
                onSwipe: { swipe in
                    act(swipe, in: index)
                    return model.shot(in: index).id != shot.id
                }
            )
            .background(.black)
            .clipped()
            HStack {
                decisionButton("Discard", "xmark", .discarded, pane: index)
                PaneCaption(shot: shot).frame(maxWidth: .infinity)
                decisionButton("Keep", "checkmark", .kept, pane: index)
            }
            .padding(6)
        }
        .background(Color.white.opacity(0.08))
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            if model.active == index && model.shots.count > 2 {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.sunshine, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(index == 0 ? "First photo" : "Second photo")
    }

    private func decisionButton(
        _ title: LocalizedStringKey, _ symbol: String, _ status: TriageStatus, pane: Int
    ) -> some View {
        let isChosen = model.shot(in: pane).status == status
        return Button {
            decide(status, in: pane)
        } label: {
            Image(systemName: symbol).font(.title3.bold())
                .foregroundStyle(isChosen ? .black : status.color)
                .frame(width: 64, height: 44)
                .background(isChosen ? status.color : .white.opacity(0.12), in: .capsule)
        }
        .disabled(isChosen)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func decide(_ status: TriageStatus, in pane: Int) {
        model.decide(status, in: pane)
        if status == .kept { keepCount += 1 } else { discardCount += 1 }
    }

    private func act(_ swipe: DeckSwipe, in pane: Int) {
        switch swipe {
        case .keep: decide(.kept, in: pane)
        case .discard: decide(.discarded, in: pane)
        case .next: model.step(pane, by: 1)
        case .previous: model.step(pane, by: -1)
        }
    }

    /// The keyboard works on the highlighted pane.
    private func handle(_ command: CullingCommand) {
        switch command {
        case .undo: model.undo()
        default: if let swipe = command.swipe { act(swipe, in: model.active) }
        }
    }

    private func prewarmNext() {
        let neighbors = [0, 1].flatMap { pane in [1, -1].compactMap { model.neighbor(of: pane, by: $0) } }
        let upcoming = model.shots.indices
            .filter { !model.panes.contains($0) && !model.shots[$0].status.isDecided && $0 > (model.panes.min() ?? 0) }
            .prefix(2).map { model.shots[$0] }
        library.images.prewarm((upcoming + neighbors).compactMap(library.imageSource), size: .deck)
    }

    private func finish() {
        onFinish(model.changes)
        dismiss()
    }
}

private struct PaneCaption: View {
    let shot: Shot
    @AppStorage(SharpnessAnalyzer.enabledKey) private var showsSharpness = true

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 5) {
                Text(shot.baseName).font(.footnote.weight(.semibold)).lineLimit(1)
                if shot.status != .unreviewed {
                    Image(systemName: shot.status.symbol).font(.caption).foregroundStyle(shot.status.color)
                        .accessibilityLabel(shot.status.title)
                }
            }
            if showsSharpness, SharpnessAnalyzer.isSoft(shot.sharpness) {
                Text("May be soft").font(.caption2.weight(.semibold)).foregroundStyle(Color.sunshine)
            } else if let exif = shot.exifSummary {
                Text(exif).font(.caption2).monospacedDigit().foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
        }
    }
}

/// Every candidate. Tapping one puts it in the highlighted pane.
private struct CompareStrip: View {
    let model: CompareModel
    @Environment(PhotoLibrary.self) private var library

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 4) {
                    ForEach(Array(model.shots.enumerated()), id: \.element.id) { position, shot in
                        Button { model.show(position) } label: { thumbnail(shot, at: position) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(shot.baseName)
                            .accessibilityValue(Text(shot.status.title))
                            .accessibilityAddTraits(model.panes.contains(position) ? .isSelected : [])
                    }
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.panes[model.active], initial: true) { _, position in
                withAnimation { scroller.scrollTo(model.shots[position].id, anchor: .center) }
            }
        }
        .frame(height: 56)
    }

    private func thumbnail(_ shot: Shot, at position: Int) -> some View {
        let isActive = model.panes[model.active] == position
        return ThumbnailView(source: library.imageSource(for: shot))
            .frame(width: 56, height: 56)
            .opacity(shot.status == .discarded ? 0.35 : 1)
            .overlay(alignment: .topTrailing) {
                if shot.status.isDecided {
                    Image(systemName: shot.status.symbol).font(.caption)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, shot.status.color)
                        .padding(3)
                }
            }
            .clipShape(.rect(cornerRadius: 6))
            .overlay {
                if model.panes.contains(position) {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(isActive ? Color.sunshine : .white, lineWidth: 2)
                }
            }
            .contentShape(.rect)
    }
}
