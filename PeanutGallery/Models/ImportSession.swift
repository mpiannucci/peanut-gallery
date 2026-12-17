import Foundation
import SwiftData

@Model
final class ImportSession {
    @Attribute(.unique) var id: UUID
    var title: String
    var createdAt: Date
    var sourceFolderName: String?
    /// Set while some photos are still being reviewed on the card.
    var cardBookmark: Data?
    @Relationship(deleteRule: .cascade, inverse: \Shot.session) var shots: [Shot] = []

    init(id: UUID = UUID(), title: String, createdAt: Date = .now, sourceFolderName: String? = nil) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.sourceFolderName = sourceFolderName
    }

    /// SwiftData does not preserve relationship order, so sort explicitly.
    /// Each key is read once up front because SwiftData property access is slow.
    var sortedShots: [Shot] {
        shots.map { (order: $0.sortOrder, shot: $0) }.sorted { $0.order < $1.order }.map(\.shot)
    }

    var totalBytesOnDisk: Int64 { shots.reduce(0) { $0 + ($1.isOnCard ? 0 : $1.fileSizeBytes) } }

    var metrics: SessionMetrics { SessionMetrics(shots) }

    /// First kept shot, falling back to the first shot.
    var coverShot: Shot? {
        let sorted = sortedShots
        return sorted.first { $0.status == .kept } ?? sorted.first
    }
}

/// Every derived session number, gathered in a single pass over the shots.
struct SessionMetrics: Equatable {
    var unreviewed = 0
    var maybe = 0
    var kept = 0
    var discarded = 0
    var discardedFileCount = 0
    /// Kept photos that exist only on this device and have never been exported.
    var unexportedKeptCount = 0
    var onCard = 0
    var keptOnCard = 0
    var keptOnCardBytes: Int64 = 0
    var totalBytesOnDisk: Int64 = 0
    var reclaimableDiscardedBytes: Int64 = 0

    var total: Int { unreviewed + maybe + kept + discarded }
    var isFullyDecided: Bool { unreviewed == 0 && maybe == 0 }

    /// One-line counts, such as "3 Kept • 2 Maybe • 5 Discarded • 4 Left".
    var summary: String {
        let maybes = maybe > 0 ? " • \(maybe) Maybe" : ""
        return "\(kept) Kept\(maybes) • \(discarded) Discarded • \(unreviewed) Left"
    }

    init(_ shots: [Shot]) {
        for shot in shots {
            let isOnCard = shot.isOnCard
            let bytes = isOnCard ? 0 : shot.fileSizeBytes
            if isOnCard { onCard += 1 }
            totalBytesOnDisk += bytes
            switch shot.status {
            case .unreviewed:
                unreviewed += 1
            case .maybe:
                maybe += 1
            case .kept:
                kept += 1
                if isOnCard {
                    keptOnCard += 1
                    keptOnCardBytes += shot.fileSizeBytes
                } else if shot.exportedAt == nil {
                    unexportedKeptCount += 1
                }
            case .discarded:
                discarded += 1
                if !isOnCard { discardedFileCount += shot.fileNames.count }
                reclaimableDiscardedBytes += bytes
            }
        }
    }
}
