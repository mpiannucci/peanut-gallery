import Foundation
import SwiftData

/// Operations that must keep database records and files on disk in step.
///
/// Records are always removed before files: if the app dies in between, the leftover files are
/// swept up by `reconcile()` at next launch, whereas the reverse would leave broken photos.
@MainActor
@Observable
final class PhotoLibrary {
    /// Held because a `ModelContext` does not keep its container alive.
    private let container: ModelContainer
    let context: ModelContext
    let storage: SessionStorage
    @ObservationIgnored let images: ImagePipeline

    init(container: ModelContainer, storage: SessionStorage) {
        self.container = container
        self.context = container.mainContext
        self.storage = storage
        self.images = ImagePipeline()
    }

    func imageSource(for shot: Shot) -> ImageSource? {
        guard let sessionID = shot.session?.id else { return nil }
        return ImageSource(
            id: shot.id,
            primaryURL: storage.fileURL(shot.primaryFileName, in: sessionID),
            pairedJpegURL: shot.pairedJpegFileName.map { storage.fileURL($0, in: sessionID) },
            thumbnailURL: storage.thumbnailURL(for: shot.id, in: sessionID),
            isRaw: shot.mediaKind.isRaw
        )
    }

    /// Permanently deletes every discarded shot and returns the number of bytes freed.
    @discardableResult
    func purgeDiscarded(in session: ImportSession) throws -> Int64 {
        let sessionID = session.id
        let doomed = session.shots.filter { $0.status == .discarded }
        let files = doomed.map { (id: $0.id, names: $0.fileNames, bytes: $0.fileSizeBytes) }

        session.shots.removeAll { $0.status == .discarded }
        doomed.forEach(context.delete)
        try saveOrRollback()

        var freed: Int64 = 0
        var firstError: Error?
        for file in files {
            images.evict(file.id)
            do {
                try storage.deleteFiles(file.names, shotID: file.id, in: sessionID)
                freed += file.bytes
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
        return freed
    }

    func delete(_ session: ImportSession) throws {
        let sessionID = session.id
        let shotIDs = session.shots.map(\.id)
        context.delete(session)
        try saveOrRollback()
        shotIDs.forEach(images.evict)
        try storage.deleteSession(sessionID)
    }

    func rename(_ session: ImportSession, to title: String) throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        session.title = trimmed
        try saveOrRollback()
    }

    /// Run at launch, before any import can be in flight.
    func reconcile() {
        // If records cannot be read, every file would look orphaned. Delete nothing.
        guard let sessions = try? context.fetch(FetchDescriptor<ImportSession>()) else { return }
        var referenced: [UUID: Set<String>] = [:]
        for session in sessions {
            referenced[session.id] = Set(session.shots.flatMap(\.fileNames))
        }
        storage.removeOrphans(keeping: referenced)
    }

    private func saveOrRollback() throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}
