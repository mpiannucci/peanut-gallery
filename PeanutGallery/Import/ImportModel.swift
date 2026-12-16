import Foundation

@MainActor
@Observable
final class ImportModel: Identifiable {
    enum Phase {
        case scanning(done: Int, total: Int)
        case ready(ImportPlan)
        case importing(ImportProgress)
        case finished(ImportSummary)
        case failed(String)
    }

    private(set) var phase = Phase.scanning(done: 0, total: 0)
    var title = ""
    var includesDuplicates = false
    /// Leaves photos on the card until they are kept.
    var reviewsOnCard = false

    var canReviewOnCard: Bool {
        urls.count == 1 && (try? urls[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    @ObservationIgnored private let urls: [URL]
    @ObservationIgnored private let service: ImportService
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var scopedURLs: [URL] = []

    init(urls: [URL], library: PhotoLibrary) {
        self.urls = urls
        service = ImportService(context: library.context, storage: library.storage)
    }

    var isImporting: Bool {
        if case .importing = phase { true } else { false }
    }

    func scan() {
        guard task == nil else { return }
        // Access is held until `close()`, because copying needs it too.
        scopedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
        task = Task {
            do {
                let candidates = try await ImportScanner.scan(urls) { done, total in
                    Task { @MainActor in self.updateScan(done: done, total: total) }
                }
                let plan = ImportPlan(
                    candidates: candidates, existingFingerprints: try service.existingFingerprints()
                )
                title = plan.defaultTitle
                phase = .ready(plan)
            } catch is CancellationError {
                // The sheet was dismissed.
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func startImport(_ plan: ImportPlan) {
        guard case .ready = phase else { return }
        let candidates = plan.selection(includingDuplicates: includesDuplicates)
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if reviewsOnCard {
            do {
                let session = try service.createCardSession(
                    candidates, folder: urls[0], title: name.isEmpty ? plan.defaultTitle : name
                )
                phase = .finished(ImportSummary(session: session, importedCount: candidates.count, isOnCard: true))
            } catch {
                phase = .failed(error.localizedDescription)
            }
            releaseAccess()
            return
        }
        phase = .importing(ImportProgress(total: candidates.count))
        task = Task {
            let activity = LongRunningActivity(name: "Import photos")
            defer { activity.end() }
            do {
                phase = .finished(try await service.importShots(
                    candidates,
                    title: name.isEmpty ? plan.defaultTitle : name,
                    sourceFolderName: urls.count == 1 ? urls.first?.lastPathComponent : nil,
                    onProgress: { self.phase = .importing($0) }
                ))
            } catch {
                phase = .failed(error.localizedDescription)
            }
            releaseAccess()
        }
    }

    /// Stops copying; everything already copied is kept.
    func cancelImport() { task?.cancel() }

    func close() {
        task?.cancel()
        if !isImporting { releaseAccess() }
    }

    func shortfall(for bytes: Int64) -> Int64? {
        guard let available = service.storage.availableBytes, bytes > available else { return nil }
        return bytes - available
    }

    private func updateScan(done: Int, total: Int) {
        // Progress hops can arrive late or out of order.
        guard case .scanning(let current, _) = phase, done >= current else { return }
        phase = .scanning(done: done, total: total)
    }

    private func releaseAccess() {
        scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedURLs = []
    }
}
