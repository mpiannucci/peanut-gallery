import Foundation
import SwiftData

enum MediaKind: String, Codable, Sendable {
    case raw, jpeg, heic, png, rawPlusJpeg

    var isRaw: Bool { self == .raw || self == .rawPlusJpeg }
}

enum TriageStatus: String, Codable, Sendable {
    case unreviewed, kept, discarded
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
    /// Reserved for Milestone 2's JSON-encoded `EditRecipe`.
    var editRecipeData: Data?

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

    var fileNames: [String] { [primaryFileName] + (pairedJpegFileName.map { [$0] } ?? []) }

    /// Short format label, e.g. `NEF`, `JPG` or `NEF+JPG`.
    var formatLabel: String {
        let ext = (primaryFileName as NSString).pathExtension.uppercased()
        let primary = ext == "JPEG" ? "JPG" : ext
        return mediaKind == .rawPlusJpeg ? "\(primary)+JPG" : primary
    }
}
