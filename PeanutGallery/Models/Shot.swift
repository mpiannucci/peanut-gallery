import Foundation
import SwiftData

enum MediaKind: String, Codable, Sendable {
    case raw, jpeg, heic, png, rawPlusJpeg

    var isRaw: Bool { self == .raw || self == .rawPlusJpeg }
}

enum TriageStatus: String, Codable, Sendable {
    case unreviewed, maybe, kept, discarded

    /// Whether the user has made up their mind. A maybe is set aside to decide later.
    var isDecided: Bool { self == .kept || self == .discarded }
}

@Model
final class Shot {
    @Attribute(.unique) var id: UUID
    var session: ImportSession?
    /// Original filename stem, e.g. `DSC_0042`.
    var baseName: String
    var primaryFileName: String
    var pairedJpegFileName: String?
    var mediaKind: MediaKind
    var status: TriageStatus
    /// Combined size of the primary and paired files.
    var fileSizeBytes: Int64
    var fingerprint: String
    var capturedAt: Date?
    var cameraModel: String?
    var exifSummary: String?
    /// Dimensions as displayed, with EXIF orientation applied.
    var pixelWidth: Int?
    var pixelHeight: Int?
    var exportedAt: Date?
    var sortOrder: Int
    /// JSON-encoded `EditRecipe`.
    var editRecipeData: Data?
    /// When the photo was discarded, which starts the automatic deletion countdown.
    var discardedAt: Date?
    /// From 0 to 1, `SharpnessAnalyzer.unknown` if it can't be judged, or `nil` before analysis.
    var sharpness: Double?
    /// Folder holding the files, relative to the session's card folder. `nil` once the files are
    /// on this device.
    var cardDirectory: String?

    init(
        id: UUID = UUID(),
        baseName: String,
        primaryFileName: String,
        pairedJpegFileName: String? = nil,
        mediaKind: MediaKind,
        status: TriageStatus = .unreviewed,
        fileSizeBytes: Int64,
        fingerprint: String,
        metadata: PhotoMetadata = PhotoMetadata(),
        sortOrder: Int
    ) {
        self.id = id
        self.baseName = baseName
        self.primaryFileName = primaryFileName
        self.pairedJpegFileName = pairedJpegFileName
        self.mediaKind = mediaKind
        self.status = status
        self.fileSizeBytes = fileSizeBytes
        self.fingerprint = fingerprint
        self.capturedAt = metadata.capturedAt
        self.cameraModel = metadata.cameraModel
        self.exifSummary = metadata.exifSummary
        self.pixelWidth = metadata.pixelWidth
        self.pixelHeight = metadata.pixelHeight
        self.sortOrder = sortOrder
    }

    var pixelSize: CGSize? {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else { return nil }
        return CGSize(width: pixelWidth, height: pixelHeight)
    }

    var isOnCard: Bool { cardDirectory != nil }

    /// Files in the session's own folder. Names of photos still on the card are left out, as they
    /// can match a different photo that has been copied here.
    var localFileNames: [String] { isOnCard ? [] : fileNames }

    /// The only way the app changes a status, so that the discard date always matches it.
    func triage(_ newStatus: TriageStatus, at date: Date = .now) {
        guard newStatus != status else { return }
        status = newStatus
        discardedAt = newStatus == .discarded ? date : nil
    }

    var fileNames: [String] { [primaryFileName] + (pairedJpegFileName.map { [$0] } ?? []) }

    /// Short format label, e.g. `NEF`, `JPG` or `NEF+JPG`.
    var formatLabel: String {
        let ext = (primaryFileName as NSString).pathExtension.uppercased()
        let primary = ext == "JPEG" ? "JPG" : ext
        return mediaKind == .rawPlusJpeg ? "\(primary)+JPG" : primary
    }
}
