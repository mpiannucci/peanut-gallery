import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// How to export RAW and edited shots. Anything else is always exported untouched.
enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg, original
    var id: Self { self }
}

/// One shot to export, detached from SwiftData.
struct ExportItem: Sendable {
    let source: ImageSource
    let baseName: String
    var originalExtension: String { source.primaryURL.pathExtension }
}

/// Files ready to hand to Photos or the share sheet.
struct ExportFiles: Sendable {
    var primary: URL
    /// RAW companion, attached to the same Photos asset as its JPEG.
    var alternateRaw: URL?
    var all: [URL] { [primary] + (alternateRaw.map { [$0] } ?? []) }
}

enum ExportError: LocalizedError {
    case renderFailed(String)
    case photosAccessDenied

    var errorDescription: String? {
        switch self {
        case .renderFailed(let name): "\(name) could not be rendered as a JPEG."
        case .photosAccessDenied: "Peanut Gallery doesn’t have permission to add to your photo library."
        }
    }
}

enum PhotoExporter {
    static func makeTemporaryDirectory() throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "Export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Produces the files for one shot. Originals are used in place; only rendered JPEGs are
    /// written to `directory`, as `<stem>.jpg`.
    @concurrent
    static func prepare(
        _ item: ExportItem,
        format: ExportFormat,
        preferCameraJpeg: Bool,
        stem: String,
        in directory: URL
    ) async throws -> ExportFiles {
        let source = item.source
        guard source.isRaw || source.recipe != nil else { return ExportFiles(primary: source.primaryURL) }
        switch format {
        case .original:
            guard let jpeg = source.pairedJpegURL else { return ExportFiles(primary: source.primaryURL) }
            return ExportFiles(primary: jpeg, alternateRaw: source.primaryURL)
        case .jpeg:
            if preferCameraJpeg, source.recipe == nil, let jpeg = source.pairedJpegURL { return ExportFiles(primary: jpeg) }
            let destination = directory.appending(path: "\(stem).jpg", directoryHint: .notDirectory)
            guard await ImageWork.run(.renders, { renderJPEG(from: source, to: destination) }) else {
                throw ExportError.renderFailed(item.baseName)
            }
            return ExportFiles(primary: destination)
        }
    }

    static func renderJPEG(from source: ImageSource, to destination: URL) -> Bool {
        autoreleasepool {
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            let rendered = if let recipe = source.recipe {
                RecipeRenderer.render(source, recipe: recipe, maxPixelSize: nil, colorSpace: colorSpace)
            } else {
                ImageDecoder.renderRaw(source.primaryURL, colorSpace: colorSpace)
            }
            guard let image = rendered else { return false }
            let properties = exportProperties(from: source.primaryURL, width: image.width, height: image.height)
            return ImageDecoder.writeJPEG(image, to: destination, quality: 0.95, properties: properties)
        }
    }

    /// Carries over capture metadata while describing the rendered pixels, which are already upright.
    private static func exportProperties(from url: URL, width: Int, height: Int) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let original = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return [:] }
        var result: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            result[key] = original[key]
        }
        var exif = original[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension] = width
        exif[kCGImagePropertyExifPixelYDimension] = height
        result[kCGImagePropertyExifDictionary] = exif
        var tiff = original[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        result[kCGImagePropertyTIFFDictionary] = tiff
        return result
    }

    @concurrent
    static func requestPhotosAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    /// Adds one shot as its own transaction, so one bad file cannot fail the whole batch.
    @concurrent
    static func saveToPhotos(_ files: ExportFiles, stem: String) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            add(files.primary, as: .photo, stem: stem, to: request)
            if let raw = files.alternateRaw { add(raw, as: .alternatePhoto, stem: stem, to: request) }
        }
    }

    private static func add(
        _ url: URL, as type: PHAssetResourceType, stem: String, to request: PHAssetCreationRequest
    ) {
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = "\(stem).\(url.pathExtension)"
        request.addResource(with: type, fileURL: url, options: options)
    }
}
