import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers
@testable import PeanutGallery

/// An isolated library on disk, with a separate folder standing in for the SD card.
@MainActor
final class TestEnvironment {
    let base: URL
    let card: URL
    let storage: SessionStorage
    let library: PhotoLibrary

    var context: ModelContext { library.context }
    var service: ImportService { ImportService(context: context, storage: storage) }

    init() throws {
        base = URL.temporaryDirectory.appending(path: "PeanutTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        card = base.appending(path: "Card/DCIM/100NIKON", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        storage = SessionStorage(root: base.appending(path: "App"), thumbnailsRoot: base.appending(path: "Thumbnails"))
        try storage.prepare()
        let container = try ModelContainer(
            for: ImportSession.self, Shot.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        library = PhotoLibrary(container: container, storage: storage)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    @discardableResult
    func addFile(_ name: String, bytes: Int = 1000) throws -> URL {
        let url = card.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    @discardableResult
    func addJPEG(
        _ name: String, capturedAt: String = "2026:12:16 09:30:00", width: Int = 600, height: Int = 400,
        orientation: Int = 1
    ) throws -> URL {
        let url = card.appending(path: name)
        try makeJPEG(at: url, capturedAt: capturedAt, width: width, height: height, orientation: orientation)
        return url
    }

    func scan() async throws -> [ImportCandidate] {
        try await ImportScanner.scan([card]) { _, _ in }
    }

    func importCard() async throws -> ImportSession {
        let summary = try await service.importShots(try await scan(), title: "Test", sourceFolderName: nil)
        return summary.session!
    }

    func filesOnDisk(_ session: UUID) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: storage.directory(for: session).path)) ?? []).sorted()
    }
}

func makeJPEG(at url: URL, capturedAt: String, width: Int, height: Int, orientation: Int) throws {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let properties: [CFString: Any] = [
        kCGImagePropertyOrientation: orientation,
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: capturedAt,
            kCGImagePropertyExifExposureTime: 1.0 / 2000,
            kCGImagePropertyExifFNumber: 5.6,
            kCGImagePropertyExifISOSpeedRatings: [400],
        ] as [CFString: Any],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"],
    ]
    guard ImageDecoder.writeJPEG(context.makeImage()!, to: url, quality: 0.9, properties: properties) else {
        throw CocoaError(.fileWriteUnknown)
    }
}
