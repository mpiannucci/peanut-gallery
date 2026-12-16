import Foundation
import SwiftData

struct ImportProgress: Equatable {
    var completed = 0
    var total = 0
    var bytesCopied: Int64 = 0
    var totalBytes: Int64 = 0

    var fraction: Double {
        totalBytes > 0 ? min(1, Double(bytesCopied) / Double(totalBytes)) : 0
    }
}

@MainActor
struct ImportSummary {
    var session: ImportSession?
    var importedCount = 0
    var isOnCard = false
    var failedNames: [String] = []
    var wasCancelled = false
    var ranOutOfSpace = false
}

/// Splits candidates into new photos and those already staged (or repeated within the selection).
struct ImportPlan: Sendable {
    let new: [ImportCandidate]
    let duplicates: [ImportCandidate]

    init(candidates: [ImportCandidate], existingFingerprints: Set<String>) {
        var seen = existingFingerprints
        var new: [ImportCandidate] = []
        var duplicates: [ImportCandidate] = []
        for candidate in candidates {
            if seen.insert(candidate.fingerprint).inserted {
                new.append(candidate)
            } else {
                duplicates.append(candidate)
            }
        }
        self.new = new
        self.duplicates = duplicates
    }

    func selection(includingDuplicates: Bool) -> [ImportCandidate] {
        includingDuplicates ? (new + duplicates).sorted(by: ImportScanner.inCaptureOrder) : new
    }

    /// `Dec 16, 2026`, or `Dec 14 – 16, 2026` for a shoot spanning several days.
    var defaultTitle: String {
        let dates = (new.isEmpty ? duplicates : new).compactMap(\.metadata.capturedAt)
        guard let first = dates.min(), let last = dates.max() else {
            return Date.now.formatted(date: .abbreviated, time: .omitted)
        }
        if Calendar.current.isDate(first, inSameDayAs: last) {
            return first.formatted(date: .abbreviated, time: .omitted)
        }
        return (first..<last).formatted(date: .abbreviated, time: .omitted)
    }
}

@MainActor
struct ImportService {
    let context: ModelContext
    let storage: SessionStorage

    func existingFingerprints() throws -> Set<String> {
        var descriptor = FetchDescriptor<Shot>()
        descriptor.propertiesToFetch = [\.fingerprint, \.cardDirectory]
        // Photos still on the card aren't safe on this device yet, so they can be imported.
        return Set(try context.fetch(descriptor).filter { !$0.isOnCard }.map(\.fingerprint))
    }

    /// Copies each candidate and commits it to the session as soon as its files are whole.
    /// A failed file is recorded and skipped. Cancelling, unplugging the card or running out of
    /// space therefore keeps everything copied so far.
    func importShots(
        _ candidates: [ImportCandidate],
        title: String,
        sourceFolderName: String?,
        onProgress: (ImportProgress) -> Void = { _ in }
    ) async throws -> ImportSummary {
        var summary = ImportSummary()
        var progress = ImportProgress(
            total: candidates.count,
            totalBytes: candidates.reduce(0) { $0 + $1.fileSizeBytes }
        )
        onProgress(progress)

        let sessionID = UUID()
        try storage.createSessionDirectory(sessionID)
        var namer = UniqueNamer()

        for (index, candidate) in candidates.enumerated() {
            if Task.isCancelled {
                summary.wasCancelled = true
                break
            }
            let stem = namer.uniqueStem(for: candidate.baseName)
            let primaryName = "\(stem).\(candidate.primaryURL.pathExtension)"
            let pairedName = candidate.pairedJpegURL.map { "\(stem).\($0.pathExtension)" }
            do {
                var bytes = try await FileCopier.copy(
                    candidate.primaryURL, to: storage.fileURL(primaryName, in: sessionID)
                )
                if let pairedURL = candidate.pairedJpegURL, let pairedName {
                    bytes += try await FileCopier.copy(pairedURL, to: storage.fileURL(pairedName, in: sessionID))
                }

                let session: ImportSession
                if let existing = summary.session {
                    session = existing
                } else {
                    session = ImportSession(id: sessionID, title: title, sourceFolderName: sourceFolderName)
                    context.insert(session)
                    summary.session = session
                }
                session.shots.append(Shot(
                    baseName: candidate.baseName,
                    primaryFileName: primaryName,
                    pairedJpegFileName: pairedName,
                    mediaKind: candidate.mediaKind,
                    fileSizeBytes: bytes,
                    fingerprint: candidate.fingerprint,
                    metadata: candidate.metadata,
                    sortOrder: index
                ))
                summary.importedCount += 1
                // Saving in batches bounds what a crash can lose without slowing the copy.
                if summary.importedCount % 10 == 0 { try? context.save() }
            } catch {
                // A RAW+JPEG pair is all or nothing, so that importing again picks up both files.
                for name in [primaryName, pairedName].compactMap({ $0 }) {
                    try? FileManager.default.removeItem(at: storage.fileURL(name, in: sessionID))
                }
                if error is CancellationError {
                    summary.wasCancelled = true
                    break
                }
                summary.failedNames.append(candidate.primaryURL.lastPathComponent)
                if Self.isOutOfSpace(error) {
                    summary.ranOutOfSpace = true
                    break
                }
            }
            progress.completed = index + 1
            progress.bytesCopied += candidate.fileSizeBytes
            onProgress(progress)
        }

        if summary.session == nil { try? storage.deleteSession(sessionID) }
        try context.save()
        return summary
    }

    static func isOutOfSpace(_ error: Error) -> Bool {
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace { return true }
        let underlying = (error as NSError).underlyingErrors.first as NSError? ?? error as NSError
        return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOSPC)
    }
}
