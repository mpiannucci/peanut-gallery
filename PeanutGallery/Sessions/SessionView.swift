import SwiftUI

struct SessionView: View {
    enum Filter: CaseIterable, Identifiable {
        case unreviewed, kept, discarded, all
        var id: Self { self }

        var status: TriageStatus? {
            switch self {
            case .unreviewed: .unreviewed
            case .kept: .kept
            case .discarded: .discarded
            case .all: nil
            }
        }
    }

    /// Everything the screen derives from the session's shots.
    private struct Listing {
        let metrics: SessionMetrics
        let shots: [Shot]
        let visible: [Shot]

        init(session: ImportSession, filter: Filter) {
            metrics = session.metrics
            let shots = session.sortedShots
            self.shots = shots
            visible = filter.status.map { status in shots.filter { $0.status == status } } ?? shots
        }
    }

    private struct DeckRequest: Identifiable {
        let id = UUID()
        /// Shown beneath the deck in place of live data. Otherwise every swipe would recompute
        /// this hidden screen, costing several frames in a large session.
        let frozen: Listing
        let shots: [Shot]
        let startID: UUID?
    }

    private struct ExportRequest: Identifiable {
        let id = UUID()
        let shots: [Shot]
    }

    let session: ImportSession

    @Environment(PhotoLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var filter = Filter.unreviewed
    @State private var deckRequest: DeckRequest?
    @State private var exportRequest: ExportRequest?
    @State private var pendingExit: CullingView.Exit?
    @State private var isConfirmingPurge = false
    @State private var isSelecting = false
    @State private var selection: Set<UUID> = []
    @State private var renaming: ImportSession?
    @State private var deleting: ImportSession?
    @State private var errorMessage: String?

    var body: some View {
        // A deleted session can be drawn once more while its screen animates away.
        if session.modelContext != nil { content }
    }

    private var content: some View {
        let listing = deckRequest?.frozen ?? Listing(session: session, filter: filter)
        let metrics = listing.metrics
        let shots = listing.shots
        let visible = listing.visible
        return ScrollView {
            VStack(spacing: 12) {
                header(metrics)
                if visible.isEmpty {
                    emptyFilter.padding(.top, 60)
                } else {
                    grid(visible)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .skyBackground()
        .safeAreaInset(edge: .bottom) { bottomBar(metrics, shots: shots) }
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(metrics, shots: shots) }
        .onAppear { if metrics.unreviewed == 0, filter == .unreviewed { filter = .all } }
        .onChange(of: filter) { selection = [] }
        .fullScreenCover(item: $deckRequest, onDismiss: finishCulling) { request in
            CullingView(session: session, shots: request.shots, startingAt: request.startID) { pendingExit = $0 }
        }
        .sheet(item: $exportRequest) { ExportSheet(shots: $0.shots, library: library) }
        .alert("Delete Discarded?", isPresented: $isConfirmingPurge) {
            Button("Delete \(metrics.discarded) Photos", role: .destructive, action: purge)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes \(metrics.discardedFileCount) files from this device and frees \(metrics.reclaimableDiscardedBytes.formattedBytes).")
        }
        .modifier(RenameAlert(session: $renaming))
        .modifier(DeleteSessionAlert(session: $deleting, errorMessage: $errorMessage, onConfirm: { dismiss() }))
        .modifier(ErrorAlert(message: $errorMessage))
    }

    // MARK: Sections

    private func header(_ metrics: SessionMetrics) -> some View {
        VStack(spacing: 8) {
            Picker("Show", selection: $filter) {
                Text("Unreviewed").tag(Filter.unreviewed)
                Text("Kept").tag(Filter.kept)
                Text("Discarded").tag(Filter.discarded)
                Text("All").tag(Filter.all)
            }
            .pickerStyle(.segmented)
            Text("\(metrics.kept) Kept • \(metrics.discarded) Discarded • \(metrics.unreviewed) Left • \(metrics.totalBytesOnDisk.formattedBytes)")
                .font(.footnote).monospacedDigit().foregroundStyle(.primary.opacity(0.75))
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    @ViewBuilder private var emptyFilter: some View {
        switch filter {
        case .unreviewed: ContentUnavailableView("All Reviewed", systemImage: "checkmark.circle")
        case .kept: ContentUnavailableView("Nothing Kept Yet", systemImage: "checkmark.circle")
        case .discarded: ContentUnavailableView("Nothing Discarded", systemImage: "trash")
        case .all: ContentUnavailableView("No Photos", systemImage: "photo")
        }
    }

    private func grid(_ visible: [Shot]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 2)], spacing: 2) {
            ForEach(visible, id: \.id) { shot in
                Button { tap(shot, in: visible) } label: {
                    ShotCell(
                        source: library.imageSource(for: shot),
                        name: shot.baseName,
                        status: shot.status,
                        format: shot.formatLabel,
                        isExported: shot.exportedAt != nil,
                        isSelected: isSelecting ? selection.contains(shot.id) : nil
                    )
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if shot.status != .kept {
                        Button("Keep", systemImage: "checkmark") { shot.status = .kept }
                    }
                    if shot.status != .discarded {
                        Button("Discard", systemImage: "xmark") { shot.status = .discarded }
                    }
                    Button("Export…", systemImage: "square.and.arrow.up") {
                        exportRequest = ExportRequest(shots: [shot])
                    }
                }
            }
        }
    }

    @ViewBuilder private func bottomBar(_ metrics: SessionMetrics, shots: [Shot]) -> some View {
        Group {
            if isSelecting {
                Button {
                    exportRequest = ExportRequest(shots: shots.filter { selection.contains($0.id) })
                } label: {
                    Text(selection.isEmpty ? "Select Photos to Export" : "Export \(selection.count) Selected")
                        .frame(maxWidth: 420)
                }
                .disabled(selection.isEmpty)
                .prominentAction()
            } else if filter == .discarded && metrics.discarded > 0 {
                Button(role: .destructive) { isConfirmingPurge = true } label: {
                    Text(purgeTitle(metrics)).frame(maxWidth: 420)
                }
                .buttonStyle(.borderedProminent)
                .tint(.discard)
            } else if filter == .kept && metrics.kept > 0 {
                Button { exportKept(shots) } label: {
                    Text("Export Kept (\(metrics.kept))").frame(maxWidth: 420)
                }
                .prominentAction()
            } else if metrics.unreviewed > 0 {
                Button { startCulling(shots) } label: {
                    Text(metrics.unreviewed == metrics.total ? "Start Reviewing" : "Review (\(metrics.unreviewed) remaining)")
                        .frame(maxWidth: 420)
                }
                .prominentAction()
            }
        }
        .controlSize(.large)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    }

    @ToolbarContentBuilder private func toolbar(_ metrics: SessionMetrics, shots: [Shot]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if isSelecting {
                Button("Done") {
                    isSelecting = false
                    selection = []
                }
            } else {
                Menu {
                    if metrics.unreviewed > 0 {
                        Button("Review (\(metrics.unreviewed) remaining)", systemImage: "rectangle.stack") { startCulling(shots) }
                    }
                    Button("Select Photos", systemImage: "checkmark.circle") { isSelecting = true }
                        .disabled(shots.isEmpty)
                    Button("Export Kept (\(metrics.kept))", systemImage: "square.and.arrow.up") { exportKept(shots) }
                        .disabled(metrics.kept == 0)
                    Button("Rename Session", systemImage: "pencil") { renaming = session }
                    Divider()
                    Button(purgeTitle(metrics), systemImage: "trash.slash", role: .destructive) {
                        isConfirmingPurge = true
                    }
                    .disabled(metrics.discarded == 0)
                    Button("Delete Session", systemImage: "trash", role: .destructive) { deleting = session }
                } label: {
                    Label("Session Actions", systemImage: "ellipsis")
                }
            }
        }
    }

    private func purgeTitle(_ metrics: SessionMetrics) -> String {
        metrics.discarded == 0
            ? "Delete Discarded"
            : "Delete Discarded (\(metrics.discarded) • \(metrics.reclaimableDiscardedBytes.formattedBytes))"
    }

    // MARK: Actions

    private func tap(_ shot: Shot, in visible: [Shot]) {
        if isSelecting {
            selection.formSymmetricDifference([shot.id])
        } else {
            deckRequest = DeckRequest(frozen: Listing(session: session, filter: filter), shots: visible, startID: shot.id)
        }
    }

    private func startCulling(_ shots: [Shot]) {
        deckRequest = DeckRequest(
            frozen: Listing(session: session, filter: filter),
            shots: shots.filter { $0.status == .unreviewed },
            startID: nil
        )
    }

    private func exportKept(_ shots: [Shot]) {
        exportRequest = ExportRequest(shots: shots.filter { $0.status == .kept })
    }

    private func finishCulling() {
        defer { pendingExit = nil }
        switch pendingExit {
        case .exportKeepers: exportKept(session.sortedShots)
        case .purgeDiscarded: isConfirmingPurge = true
        case nil: break
        }
    }

    private func purge() {
        do {
            try library.purgeDiscarded(in: session)
            selection = []
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Takes plain values rather than the model, so a purged shot is never read after deletion.
private struct ShotCell: View {
    let source: ImageSource?
    let name: String
    let status: TriageStatus
    let format: String
    let isExported: Bool
    /// `nil` when the grid is not in selection mode.
    let isSelected: Bool?

    var body: some View {
        ThumbnailView(source: source)
            .aspectRatio(1, contentMode: .fit)
            .overlay { if status == .discarded { Color.black.opacity(0.45) } }
            .overlay(alignment: .topTrailing) {
                if status != .unreviewed {
                    Image(systemName: status.symbol)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, status.color)
                        .padding(5)
                        .accessibilityLabel(status.title)
                }
            }
            .overlay(alignment: .bottomLeading) { FormatPill(text: format).padding(5) }
            .overlay(alignment: .bottomTrailing) {
                if isExported {
                    Image(systemName: "square.and.arrow.up.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.ink, .white)
                        .padding(5)
                        .accessibilityLabel("Exported")
                }
            }
            .overlay(alignment: .topLeading) {
                if let isSelected {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(isSelected ? Color.ink : .white, Color.sunshine)
                        .shadow(radius: 2)
                        .padding(5)
                }
            }
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(name), \(format)")
            .accessibilityValue(isExported ? Text(status.title) + Text(", Exported") : Text(status.title))
            .accessibilityAddTraits(isSelected == true ? .isSelected : [])
    }
}
