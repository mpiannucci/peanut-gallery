import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct SessionsHomeView: View {
    private enum ImportSourceKind {
        case folder, files
    }

    @Environment(PhotoLibrary.self) private var library
    @Query(sort: \ImportSession.createdAt, order: .reverse) private var sessions: [ImportSession]
    @State private var path: [ImportSession] = []
    @State private var pickerKind = ImportSourceKind.folder
    @State private var isPicking = false
    @State private var importModel: ImportModel?
    @State private var renaming: ImportSession?
    @State private var deleting: ImportSession?
    @State private var errorMessage: String?
    @State private var isShowingSettings = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if sessions.isEmpty { emptyState } else { list }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .skyBackground()
            .navigationTitle("Peanut Gallery")
            .navigationDestination(for: ImportSession.self) { SessionView(session: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { isShowingSettings = true }
                }
                if !sessions.isEmpty {
                    ToolbarItem(placement: .primaryAction) { importMenu }
                }
            }
        }
        .fileImporter(
            isPresented: $isPicking,
            allowedContentTypes: pickerKind == .folder ? [.folder] : [.image, .rawImage],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls) where !urls.isEmpty: importModel = ImportModel(urls: urls, library: library)
            case .success: break
            case .failure(let error): errorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $isShowingSettings) { SettingsView() }
        .onChange(of: scenePhase, initial: true) {
            // Never while a session is open, where photos would vanish mid-review.
            guard scenePhase == .active, path.isEmpty, importModel == nil else { return }
            do { try library.purgeExpired(.current()) } catch { errorMessage = error.localizedDescription }
        }
        .sheet(item: $importModel) { model in
            ImportSheet(model: model) { path = [$0] }
        }
        .modifier(RenameAlert(session: $renaming))
        .modifier(DeleteSessionAlert(session: $deleting, errorMessage: $errorMessage, onConfirm: {}))
        .modifier(ErrorAlert(message: $errorMessage))
    }

    private var list: some View {
        ScrollView {
            let staged = sessions.reduce(Int64(0)) { $0 + $1.totalBytesOnDisk }
            VStack(alignment: .leading, spacing: 16) {
                Text("\(staged.formattedBytes) staged")
                    .font(.subheadline).foregroundStyle(.primary.opacity(0.75))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16)], spacing: 16) {
                    ForEach(sessions) { session in
                        NavigationLink(value: session) { SessionCard(session: session, isActive: path.isEmpty) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") { renaming = session }
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = session }
                            }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Sessions Yet", systemImage: "sdcard")
        } description: {
            Text("Plug in a USB-C SD card reader, then import your shoot. Nothing goes to your Camera Roll until you export it.")
        } actions: {
            importMenu.prominentAction().controlSize(.large)
        }
    }

    private var importMenu: some View {
        Menu {
            Button("Choose Folder…", systemImage: "folder") { pick(.folder) }
            Button("Choose Photos…", systemImage: "photo.on.rectangle") { pick(.files) }
        } label: {
            Label("Import", systemImage: "plus").labelStyle(.titleAndIcon)
        } primaryAction: {
            pick(.folder)
        }
    }

    private func pick(_ kind: ImportSourceKind) {
        pickerKind = kind
        isPicking = true
    }
}

private struct SessionCard: View {
    private struct Summary: Equatable {
        let metrics: SessionMetrics
        let cover: ImageSource?
    }

    let session: ImportSession
    /// When another screen covers this one, the card stops observing its shots so that culling
    /// doesn't recompute it on every swipe.
    let isActive: Bool
    @Environment(PhotoLibrary.self) private var library
    @State private var lastSummary: Summary?

    var body: some View {
        if session.modelContext != nil {
            let live = isActive || lastSummary == nil
                ? Summary(metrics: session.metrics, cover: session.coverShot.flatMap(library.imageSource))
                : nil
            let summary = live ?? lastSummary
            card(metrics: summary?.metrics ?? SessionMetrics([]), cover: summary?.cover)
                .onChange(of: live, initial: true) { if let live { lastSummary = live } }
        }
    }

    private func card(metrics: SessionMetrics, cover: ImageSource?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ThumbnailView(source: cover)
                .aspectRatio(16 / 9, contentMode: .fit)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(session.title).font(.headline).lineLimit(1)
                    Spacer()
                    Text(metrics.onCard > 0 && metrics.totalBytesOnDisk == 0 ? "On card" : metrics.totalBytesOnDisk.formattedBytes)
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                Text("\(metrics.kept) Kept • \(metrics.discarded) Discarded • \(metrics.unreviewed) Left")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text("Imported \(session.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
        }
        .background(Color(.card))
        .clipShape(.rect(cornerRadius: 14))
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

struct DeleteSessionAlert: ViewModifier {
    @Binding var session: ImportSession?
    @Binding var errorMessage: String?
    /// Runs just before deletion, so a screen showing the session can leave first.
    let onConfirm: () -> Void
    @Environment(PhotoLibrary.self) private var library

    func body(content: Content) -> some View {
        content.alert("Delete Session?", isPresented: Binding(
            get: { session != nil }, set: { if !$0 { session = nil } }
        ), presenting: session) { session in
            Button("Delete", role: .destructive) {
                onConfirm()
                do { try library.delete(session) } catch { errorMessage = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { session in
            Text(message(for: session.metrics))
        }
    }

    private func message(for metrics: SessionMetrics) -> String {
        if metrics.onCard > 0 {
            return "Photos on the card aren’t deleted. Anything copied to this device (\(metrics.totalBytesOnDisk.formattedBytes)) is deleted permanently."
        }
        let base = "This permanently deletes \(metrics.total) photos and frees \(metrics.totalBytesOnDisk.formattedBytes)."
        guard metrics.unexportedKeptCount > 0 else { return base }
        let count = metrics.unexportedKeptCount
        return "\(count) kept \(count == 1 ? "photo hasn’t" : "photos haven’t") been exported yet and will be lost. " + base
    }
}
