import Foundation
import SwiftData

struct CardCopySummary {
    var copiedCount = 0
    var failedNames: [String] = []
    var wasCancelled = false
    var ranOutOfSpace = false
}

/// Reviewing photos where they are on the card, then copying only the keepers.
extension ImportService {
    struct OutsideFolder: Error {}
    private struct CardChanged: Error {}

    /// Creates a session that refers to photos on the card. Nothing is copied.
    func createCardSession(_ candidates: [ImportCandidate], folder: URL, title: String) throws -> ImportSession {
        let bookmark = try folder.bookmarkData()
        let directories = try candidates.map { try Self.directory(of: $0.primaryURL, in: folder) }
        let session = ImportSession(title: title, sourceFolderName: folder.lastPathComponent)
        session.cardBookmark = bookmark
        try storage.createSessionDirectory(session.id)
        context.insert(session)
        session.shots = zip(candidates, directories).enumerated().map { index, item in
            let shot = Shot(
                baseName: item.0.baseName,
                primaryFileName: item.0.primaryURL.lastPathComponent,
                pairedJpegFileName: item.0.pairedJpegURL?.lastPathComponent,
                mediaKind: item.0.mediaKind,
                fileSizeBytes: item.0.fileSizeBytes,
                fingerprint: item.0.fingerprint,
                metadata: item.0.metadata,
                sortOrder: index
            )
            shot.cardDirectory = item.1
            return shot
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            try? storage.deleteSession(session.id)
            throw error
        }
        return session
    }

    /// Copies kept photos from the card into the session. Each becomes an ordinary photo on this
    /// device once its files are whole, so stopping partway keeps what was copied.
    func copyKept(
        in session: ImportSession, library: PhotoLibrary, onProgress: (ImportProgress) -> Void = { _ in }
    ) async throws -> CardCopySummary {
        let sessionID = session.id
        let shots = session.sortedShots.filter { $0.isOnCard && $0.status == .kept }
        var namer = UniqueNamer(existing: session.shots.flatMap(\.localFileNames).map {
            ($0 as NSString).deletingPathExtension
        })
        var summary = CardCopySummary()
        var progress = ImportProgress(total: shots.count, totalBytes: shots.reduce(0) { $0 + $1.fileSizeBytes })
        onProgress(progress)
        try storage.createSessionDirectory(sessionID)

        for shot in shots {
            if Task.isCancelled {
                summary.wasCancelled = true
                break
            }
            guard let source = library.imageSource(for: shot) else { continue }
            let expectedBytes = shot.fileSizeBytes
            let stem = namer.uniqueStem(for: shot.baseName)
            let files = ([source.primaryURL] + (source.pairedJpegURL.map { [$0] } ?? [])).map {
                (from: $0, name: "\(stem).\($0.pathExtension)")
            }
            do {
                var bytes: Int64 = 0
                for file in files {
                    bytes += try await FileCopier.copy(file.from, to: storage.fileURL(file.name, in: sessionID))
                }
                // Cameras reuse names, so a reformatted card can hold a different photo here.
                guard bytes == expectedBytes else { throw CardChanged() }
                guard shot.modelContext != nil else { throw CancellationError() }
                shot.primaryFileName = files[0].name
                shot.pairedJpegFileName = files.count > 1 ? files[1].name : nil
                shot.cardDirectory = nil
                summary.copiedCount += 1
                if summary.copiedCount % 10 == 0 { try? context.save() }
            } catch {
                for file in files { try? FileManager.default.removeItem(at: storage.fileURL(file.name, in: sessionID)) }
                if error is CancellationError {
                    summary.wasCancelled = true
                    break
                }
                summary.failedNames.append(source.primaryURL.lastPathComponent)
                if Self.isOutOfSpace(error) {
                    summary.ranOutOfSpace = true
                    break
                }
            }
            progress.completed += 1
            progress.bytesCopied += expectedBytes
            onProgress(progress)
        }
        try context.save()
        return summary
    }

    static func directory(of file: URL, in folder: URL) throws -> String {
        let base = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let parent = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard parent.starts(with: base) else { throw OutsideFolder() }
        return parent.dropFirst(base.count).joined(separator: "/")
    }
}
