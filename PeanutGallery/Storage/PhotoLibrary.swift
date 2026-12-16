import CoreGraphics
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
    let cards = CardAccess()
    /// Edits waiting to be pasted onto other photos.
    private(set) var copiedRecipe: EditRecipe?
    @ObservationIgnored private var copiedSize: CGSize?

    init(container: ModelContainer, storage: SessionStorage) {
        self.container = container
        self.context = container.mainContext
        self.storage = storage
        self.images = ImagePipeline()
    }

    func imageSource(for shot: Shot) -> ImageSource? {
        guard let session = shot.session else { return nil }
        let sessionID = session.id
        if let directory = shot.cardDirectory {
            let folder = cards.folder(for: session).appending(path: directory, directoryHint: .isDirectory)
            return ImageSource(
                id: shot.id,
                primaryURL: folder.appending(path: shot.primaryFileName, directoryHint: .notDirectory),
                pairedJpegURL: shot.pairedJpegFileName.map { folder.appending(path: $0, directoryHint: .notDirectory) },
                thumbnailURL: storage.thumbnailURL(for: shot.id, in: sessionID),
                isRaw: shot.mediaKind.isRaw,
                recipe: shot.editRecipe
            )
        }
        return ImageSource(
            id: shot.id,
            primaryURL: storage.fileURL(shot.primaryFileName, in: sessionID),
            pairedJpegURL: shot.pairedJpegFileName.map { storage.fileURL($0, in: sessionID) },
            thumbnailURL: storage.thumbnailURL(for: shot.id, in: sessionID),
            isRaw: shot.mediaKind.isRaw,
            recipe: shot.editRecipe
        )
    }

    /// Permanently deletes every discarded shot and returns the number of bytes freed. Photos
    /// still on the card only leave the session; the card itself is never changed.
    @discardableResult
    func purgeDiscarded(in session: ImportSession) throws -> Int64 {
        try delete(session.shots.filter { $0.status == .discarded }, from: session)
    }

    /// Deletes discarded photos whose retention period has ended.
    @discardableResult
    func purgeExpired(_ policy: RetentionPolicy, now: Date = .now) throws -> Int64 {
        guard policy.isEnabled else { return 0 }
        var freed: Int64 = 0
        for session in try context.fetch(FetchDescriptor<ImportSession>()) {
            let expired = session.shots.filter { policy.deadline(for: $0).map { $0 <= now } ?? false }
            if !expired.isEmpty { freed += try delete(expired, from: session) }
        }
        return freed
    }

    private func delete(_ doomed: [Shot], from session: ImportSession) throws -> Int64 {
        let sessionID = session.id
        let files = doomed.map {
            (id: $0.id, names: $0.localFileNames, bytes: $0.isOnCard ? 0 : $0.fileSizeBytes)
        }

        let doomedIDs = Set(files.map(\.id))
        session.shots.removeAll { doomedIDs.contains($0.id) }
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
        cards.forget(sessionID)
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
            referenced[session.id] = Set(session.shots.flatMap(\.localFileNames))
            // Photos discarded before dates were recorded start their countdown now.
            for shot in session.shots where shot.status == .discarded && shot.discardedAt == nil {
                shot.discardedAt = .now
            }
        }
        try? context.save()
        storage.removeOrphans(keeping: referenced)
    }

    func apply(_ recipe: EditRecipe?, to shot: Shot) {
        shot.editRecipe = recipe
        images.evict(shot.id)
    }

    func copyEdits(_ recipe: EditRecipe, from shot: Shot) {
        copiedRecipe = recipe
        copiedSize = shot.pixelSize
    }

    /// Pastes light and colour. Unless asked, each photo keeps its own crop and straightening,
    /// since those depend on how that frame was composed.
    func pasteEdits(to shots: [Shot], includingCrop: Bool = false) throws {
        guard let copiedRecipe else { return }
        for shot in shots {
            var recipe = copiedRecipe
            if !includingCrop {
                recipe = recipe.keepingGeometry(of: shot.editRecipe ?? EditRecipe())
            } else if let crop = recipe.crop, let copiedSize, let size = shot.pixelSize, size != copiedSize {
                recipe.crop = CropGeometry(size: size, angle: recipe.straighten)
                    .adapting(crop, from: CropGeometry(size: copiedSize, angle: recipe.straighten))
            }
            apply(recipe, to: shot)
        }
        try saveOrRollback()
    }

    func removeEdits(from shots: [Shot]) throws {
        shots.forEach { apply(nil, to: $0) }
        try saveOrRollback()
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
