import SwiftUI

struct SessionView: View {
    enum Filter: CaseIterable, Identifiable {
        case unreviewed, maybe, kept, discarded, all
        var id: Self { self }

        var status: TriageStatus? {
            switch self {
            case .unreviewed: .unreviewed
            case .maybe: .maybe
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
        let cells: [Cell]

        init(session: ImportSession, filter: Filter, groupsBursts: Bool) {
            metrics = session.metrics
            let shots = session.sortedShots
            self.shots = shots
            let visible = filter.status.map { status in shots.filter { $0.status == status } } ?? shots
            self.visible = visible
            var cells: [Cell] = []
            var next = 0
            for burst in groupsBursts ? BurstGrouper.ranges(in: visible) : [] {
                cells += visible[next..<burst.lowerBound].map { Cell(shots: [$0]) }
                cells.append(Cell(shots: Array(visible[burst])))
                next = burst.upperBound
            }
            self.cells = cells + visible[next...].map { Cell(shots: [$0]) }
        }
    }

    /// One photo, or a whole burst stacked into a single cell.
    private struct Cell: Identifiable {
        let shots: [Shot]
        var id: UUID { shots[0].id }
    }

    private struct BurstRequest: Identifiable {
        let id = UUID()
        let shots: [Shot]
    }

    private struct DeckRequest: Identifiable {
        let id = UUID()
        /// Shown beneath the deck in place of live data. Otherwise every swipe would recompute
        /// this hidden screen, costing several frames in a large session.
        let frozen: Listing
        let shots: [Shot]
        let startID: UUID?
    }

    private struct CompareRequest: Identifiable {
        let id = UUID()
        let frozen: Listing
        let shots: [Shot]
    }

    private struct ExportRequest: Identifiable {
        let id = UUID()
        let shots: [Shot]
    }

    private struct EditRequest: Identifiable {
        let shot: Shot
        let source: ImageSource
        var id: UUID { source.id }
    }

    let session: ImportSession

    @Environment(PhotoLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var filter = Filter.unreviewed
    @State private var deckRequest: DeckRequest?
    @State private var compareRequest: CompareRequest?
    @State private var exportRequest: ExportRequest?
    @State private var editRequest: EditRequest?
    @State private var burstRequest: BurstRequest?
    @State private var isCopyingKept = false
    @State private var isFindingCard = false
    @AppStorage(BurstGrouper.enabledKey) private var groupsBursts = true
    @AppStorage(SharpnessAnalyzer.enabledKey) private var showsSharpness = true
    @AppStorage(RetentionPolicy.daysKey) private var retentionDays = 0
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
        let listing = deckRequest?.frozen ?? compareRequest?.frozen ?? currentListing
        let metrics = listing.metrics
        let shots = listing.shots
        let visible = listing.visible
        return ScrollView {
            VStack(spacing: 12) {
                header(metrics)
                if metrics.onCard > 0 { cardBanner(metrics) }
                if visible.isEmpty {
                    emptyFilter.padding(.top, 60)
                } else {
                    grid(listing)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .skyBackground()
        .safeAreaInset(edge: .bottom) { bottomBar(metrics, shots: shots) }
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(metrics, shots: shots, visible: visible) }
        .onAppear(perform: leaveEmptyFilter)
        .onChange(of: filter) { selection = [] }
        .task(id: session.id) { await watchCard() }
        .task(id: canAnalyze) { if canAnalyze { await library.analyzeSharpness(of: session) } }
        .fullScreenCover(item: $burstRequest) { request in
            BurstView(shots: request.shots) { decisions in
                for shot in request.shots { decisions[shot.id].map { shot.triage($0) } }
                try? library.context.save()
            }
        }
        .sheet(isPresented: $isCopyingKept) { CopyKeptSheet(session: session) }
        .fileImporter(isPresented: $isFindingCard, allowedContentTypes: [.folder]) { result in
            perform {
                if try !library.cards.reconnect(session, to: result.get()) {
                    errorMessage = "That folder doesn’t have this session’s photos. Choose the folder you picked when you started, such as DCIM."
                }
                try library.context.save()
            }
        }
        .fullScreenCover(item: $deckRequest, onDismiss: finishCulling) { request in
            CullingView(session: session, shots: request.shots, startingAt: request.startID) { pendingExit = $0 }
        }
        .fullScreenCover(item: $compareRequest, onDismiss: leaveEmptyFilter) { request in
            CompareView(shots: request.shots) { _ in
                try? library.context.save()
                isSelecting = false
                selection = []
            }
        }
        .fullScreenCover(item: $editRequest) { EditorView(shot: $0.shot, source: $0.source) }
        .sheet(item: $exportRequest) { ExportSheet(shots: $0.shots, library: library) }
        .alert(metrics.discardedFileCount > 0 ? "Delete Discarded?" : "Remove Discarded?", isPresented: $isConfirmingPurge) {
            Button("\(metrics.discardedFileCount > 0 ? "Delete" : "Remove") \(metrics.discarded) Photos", role: .destructive, action: purge)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(purgeMessage(metrics))
        }
        .modifier(RenameAlert(session: $renaming))
        .modifier(DeleteSessionAlert(session: $deleting, errorMessage: $errorMessage, onConfirm: { dismiss() }))
        .modifier(ErrorAlert(message: $errorMessage))
    }

    // MARK: Sections

    private func header(_ metrics: SessionMetrics) -> some View {
        VStack(spacing: 8) {
            Picker("Show", selection: $filter) {
                Text("New").tag(Filter.unreviewed)
                Text("Maybe").tag(Filter.maybe)
                Text("Kept").tag(Filter.kept)
                Text("Discarded").tag(Filter.discarded)
                Text("All").tag(Filter.all)
            }
            .pickerStyle(.segmented)
            Text("\(metrics.summary)\(metrics.totalBytesOnDisk > 0 ? " • \(metrics.totalBytesOnDisk.formattedBytes)" : "")")
                .font(.footnote).monospacedDigit().foregroundStyle(.primary.opacity(0.75))
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private func cardBanner(_ metrics: SessionMetrics) -> some View {
        let isConnected = library.cards.isConnected(session)
        // Only discarded photos are left behind.
        let isDone = metrics.keptOnCard == 0 && metrics.isFullyDecided
        return HStack(spacing: 12) {
            Image(systemName: isConnected ? "sdcard.fill" : "sdcard").font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(isDone ? "Done with the card" : isConnected ? "Reviewing on the card" : "Card not connected").font(.subheadline.weight(.semibold))
                Text(isDone
                    ? "Everything you kept is on this device. You can unplug it."
                    : isConnected
                    ? "Keep it plugged in. \(metrics.onCard) photos are still on it."
                    : "Plug it back in, or choose its folder again.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if !isConnected && !isDone { Button("Choose…") { isFindingCard = true }.buttonStyle(.bordered).tint(.primary) }
        }
        .padding(12)
        .background(Color(.card), in: .rect(cornerRadius: 14))
        .padding(.horizontal)
    }

    @ViewBuilder private var emptyFilter: some View {
        switch filter {
        case .unreviewed: ContentUnavailableView("All Reviewed", systemImage: "checkmark.circle")
        case .maybe: ContentUnavailableView("No Maybes", systemImage: "questionmark.circle", description: Text("Swipe up while reviewing to set a photo aside."))
        case .kept: ContentUnavailableView("Nothing Kept Yet", systemImage: "checkmark.circle")
        case .discarded: ContentUnavailableView("Nothing Discarded", systemImage: "trash")
        case .all: ContentUnavailableView("No Photos", systemImage: "photo")
        }
    }

    private func grid(_ listing: Listing) -> some View {
        let policy = RetentionPolicy(days: retentionDays, start: RetentionPolicy.current().start)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 2)], spacing: 2) {
            ForEach(listing.cells) { cell in
                if cell.shots.count > 1 { burstCell(cell.shots) } else { photoCell(cell.shots[0], listing.visible, policy) }
            }
        }
    }

    private func burstCell(_ shots: [Shot]) -> some View {
        let cover = (showsSharpness ? BurstGrouper.sharpest(of: shots) : nil) ?? shots[0]
        let kept = shots.count { $0.status == .kept }
        return Button { burstRequest = BurstRequest(shots: shots) } label: {
            ThumbnailView(source: library.imageSource(for: cover))
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottomLeading) {
                    Label("\(shots.count)", systemImage: "square.stack.3d.down.right.fill")
                        .font(.caption.weight(.bold)).labelStyle(.titleAndIcon)
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.sunshine, in: .capsule)
                        .padding(5)
                }
                .overlay(alignment: .topTrailing) {
                    if kept > 0 {
                        Label("\(kept)", systemImage: "checkmark").font(.caption2.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Color.keep, in: .capsule)
                            .padding(5)
                    }
                }
                .contentShape(.rect)
                .accessibilityElement()
                .accessibilityLabel("Burst of \(shots.count) photos, \(kept) kept")
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Keep All \(shots.count)", systemImage: "checkmark") { shots.forEach { $0.triage(.kept) } }
            Button("Discard All \(shots.count)", systemImage: "xmark") { shots.forEach { $0.triage(.discarded) } }
            Button("Export All…", systemImage: "square.and.arrow.up") { exportRequest = ExportRequest(shots: shots) }
        }
    }

    private func photoCell(_ shot: Shot, _ visible: [Shot], _ policy: RetentionPolicy) -> some View {
        Button { tap(shot, in: visible) } label: {
            ShotCell(
                source: library.imageSource(for: shot),
                name: shot.baseName,
                status: shot.status,
                format: shot.formatLabel,
                isExported: shot.exportedAt != nil,
                isEdited: shot.editRecipeData != nil,
                isSoft: showsSharpness && SharpnessAnalyzer.isSoft(shot.sharpness),
                daysLeft: policy.daysLeft(for: shot),
                isSelected: isSelecting ? selection.contains(shot.id) : nil
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            if shot.status != .kept {
                Button("Keep", systemImage: "checkmark") { shot.triage(.kept) }
            }
            if shot.status != .maybe {
                Button("Maybe", systemImage: "questionmark") { shot.triage(.maybe) }
            }
            if shot.status != .discarded {
                Button("Discard", systemImage: "xmark") { shot.triage(.discarded) }
            }
            Button("Edit", systemImage: "slider.horizontal.3") { edit(shot) }
            if let recipe = shot.editRecipe {
                Button("Copy Edits", systemImage: "doc.on.doc") { library.copyEdits(recipe, from: shot) }
            }
            if library.copiedRecipe != nil {
                Button("Paste Edits", systemImage: "doc.on.clipboard") { pasteEdits(to: [shot]) }
            }
            Button("Export…", systemImage: "square.and.arrow.up") {
                exportRequest = ExportRequest(shots: [shot])
            }
        }
    }

    @ViewBuilder private func bottomBar(_ metrics: SessionMetrics, shots: [Shot]) -> some View {
        Group {
            if isSelecting {
                let selected = shots.filter { selection.contains($0.id) }
                HStack {
                    editsMenu(for: selected)
                    Button { startComparing(selected) } label: {
                        Label("Compare", systemImage: "square.split.2x1").labelStyle(.iconOnly).fontWeight(.semibold)
                    }
                    .buttonStyle(.bordered)
                    .tint(.primary)
                    .disabled(selected.count < 2)
                    Button { exportRequest = ExportRequest(shots: selected) } label: {
                        Text(selected.isEmpty ? "Select Photos" : "Export \(selected.count) Selected")
                            .frame(maxWidth: 420)
                    }
                    .prominentAction()
                }
                .disabled(selected.isEmpty)
            } else if filter == .discarded && metrics.discarded > 0 {
                Button(role: .destructive) { isConfirmingPurge = true } label: {
                    Text(purgeTitle(metrics)).frame(maxWidth: 420)
                }
                .buttonStyle(.borderedProminent)
                .tint(.discard)
            } else if metrics.maybe > 0 && (filter == .maybe || (metrics.unreviewed == 0 && filter != .kept)) {
                Button { settleMaybes(shots) } label: {
                    Text(metrics.maybe == 1 ? "Decide 1 Maybe" : "Compare \(metrics.maybe) Maybes").frame(maxWidth: 420)
                }
                .prominentAction()
            } else if metrics.keptOnCard > 0 && (filter == .kept || metrics.isFullyDecided) {
                Button { isCopyingKept = true } label: {
                    Text("Copy \(metrics.keptOnCard) Kept to Device (\(metrics.keptOnCardBytes.formattedBytes))")
                        .frame(maxWidth: 420)
                }
                .disabled(!library.cards.isConnected(session))
                .prominentAction()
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

    @ToolbarContentBuilder private func toolbar(_ metrics: SessionMetrics, shots: [Shot], visible: [Shot]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if isSelecting {
                let isEverythingSelected = selection.count == visible.count
                Button(isEverythingSelected ? "Deselect All" : "Select All") {
                    selection = isEverythingSelected ? [] : Set(visible.map(\.id))
                }
                Button("Done") {
                    isSelecting = false
                    selection = []
                }
            } else {
                Menu {
                    if metrics.unreviewed > 0 {
                        Button("Review (\(metrics.unreviewed) remaining)", systemImage: "rectangle.stack") { startCulling(shots) }
                    }
                    if metrics.maybe > 1 {
                        Button("Compare \(metrics.maybe) Maybes", systemImage: "square.split.2x1") { settleMaybes(shots) }
                    }
                    Button("Select Photos", systemImage: "checkmark.circle") { isSelecting = true }
                        .disabled(shots.isEmpty)
                    Button("Export Kept (\(metrics.kept))", systemImage: "square.and.arrow.up") { exportKept(shots) }
                        .disabled(metrics.kept == 0)
                    if metrics.keptOnCard > 0 {
                        Button("Copy Kept to Device (\(metrics.keptOnCard))", systemImage: "sdcard") { isCopyingKept = true }
                            .disabled(!library.cards.isConnected(session))
                    }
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

    private func editsMenu(for selected: [Shot]) -> some View {
        Menu {
            Button("Paste Edits", systemImage: "doc.on.clipboard") { pasteEdits(to: selected) }
                .disabled(library.copiedRecipe == nil)
            Button("Paste Edits and Crop", systemImage: "crop") { pasteEdits(to: selected, includingCrop: true) }
                .disabled(library.copiedRecipe?.hasGeometry != true)
            if selected.count == 1, let recipe = selected[0].editRecipe {
                Button("Copy Edits", systemImage: "doc.on.doc") { library.copyEdits(recipe, from: selected[0]) }
            }
            Button("Remove Edits", systemImage: "arrow.counterclockwise", role: .destructive) {
                perform { try library.removeEdits(from: selected) }
            }
            .disabled(selected.allSatisfy { $0.editRecipeData == nil })
        } label: {
            Label("Edits", systemImage: "slider.horizontal.3").fontWeight(.semibold)
        }
        .buttonStyle(.bordered)
        .tint(.primary)
    }

    private func purgeTitle(_ metrics: SessionMetrics) -> String {
        if metrics.discarded > 0, metrics.discardedFileCount == 0 { return "Remove Discarded (\(metrics.discarded))" }
        return metrics.discarded == 0
            ? "Delete Discarded"
            : "Delete Discarded (\(metrics.discarded) • \(metrics.reclaimableDiscardedBytes.formattedBytes))"
    }

    private func purgeMessage(_ metrics: SessionMetrics) -> String {
        let local = "This permanently deletes \(metrics.discardedFileCount) files from this device and frees \(metrics.reclaimableDiscardedBytes.formattedBytes)."
        guard metrics.onCard > 0 else { return local }
        let card = "Photos on the card aren’t deleted; they only leave this session."
        return metrics.discardedFileCount > 0 ? "\(local) \(card)" : card
    }

    // MARK: Actions

    /// Becomes true once a card is found, which starts analysis then rather than too early.
    private var canAnalyze: Bool {
        showsSharpness && (session.cardBookmark == nil || library.cards.isConnected(session))
    }

    private var currentListing: Listing {
        Listing(session: session, filter: filter, groupsBursts: groupsBursts && !isSelecting)
    }

    /// Notices the card being plugged in or pulled out while this session is open.
    private func watchCard() async {
        while !Task.isCancelled, session.modelContext != nil, session.cardBookmark != nil {
            await library.cards.refresh(session)
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func tap(_ shot: Shot, in visible: [Shot]) {
        if isSelecting {
            selection.formSymmetricDifference([shot.id])
        } else {
            deckRequest = DeckRequest(frozen: currentListing, shots: visible, startID: shot.id)
        }
    }

    private func edit(_ shot: Shot) {
        guard let source = library.imageSource(for: shot) else { return }
        editRequest = EditRequest(shot: shot, source: source)
    }

    private func pasteEdits(to shots: [Shot], includingCrop: Bool = false) {
        perform { try library.pasteEdits(to: shots, includingCrop: includingCrop) }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }

    private func startCulling(_ shots: [Shot]) {
        deckRequest = DeckRequest(
            frozen: currentListing,
            shots: shots.filter { $0.status == .unreviewed },
            startID: nil
        )
    }

    private func startComparing(_ shots: [Shot]) {
        compareRequest = CompareRequest(frozen: currentListing, shots: shots)
    }

    private func settleMaybes(_ shots: [Shot]) {
        let maybes = shots.filter { $0.status == .maybe }
        if maybes.count > 1 {
            startComparing(maybes)
        } else {
            deckRequest = DeckRequest(frozen: currentListing, shots: maybes, startID: nil)
        }
    }

    /// Moves on from a filter that has just run out.
    private func leaveEmptyFilter() {
        let metrics = session.metrics
        if filter == .unreviewed, metrics.unreviewed == 0 { filter = metrics.maybe > 0 ? .maybe : .all }
        if filter == .maybe, metrics.maybe == 0 { filter = metrics.unreviewed > 0 ? .unreviewed : metrics.kept > 0 ? .kept : .all }
    }

    private func exportKept(_ shots: [Shot]) {
        exportRequest = ExportRequest(shots: shots.filter { $0.status == .kept })
    }

    private func finishCulling() {
        defer { pendingExit = nil }
        leaveEmptyFilter()
        switch pendingExit {
        case .exportKeepers: exportKept(session.sortedShots)
        case .purgeDiscarded: isConfirmingPurge = true
        case .copyKept: isCopyingKept = true
        case nil: break
        }
    }

    private func purge() {
        perform {
            try library.purgeDiscarded(in: session)
            selection = []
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
    let isEdited: Bool
    let isSoft: Bool
    /// Days until a discarded photo is deleted automatically.
    let daysLeft: Int?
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
                HStack(spacing: 3) {
                    if isSoft { badge("camera.metering.unknown") }
                    if let daysLeft { FormatPill(text: daysLeft == 0 ? "Today" : "\(daysLeft)d") }
                    if isEdited { badge("slider.horizontal.3") }
                    if isExported { badge("square.and.arrow.up") }
                }
                .padding(5)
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
            .accessibilityValue(
                Text(status.title) + Text(isEdited ? ", Edited" : "") + Text(isExported ? ", Exported" : "")
                    + Text(isSoft ? ", May be soft" : "") + Text(daysLeft.map { ", Deleted in \($0) days" } ?? "")
            )
            .accessibilityAddTraits(isSelected == true ? .isSelected : [])
    }

    private func badge(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Color.ink)
            .frame(width: 18, height: 18)
            .background(.white, in: .circle)
    }
}
