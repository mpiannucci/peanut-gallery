import Foundation
import ImageIO
import Testing
@testable import PeanutGallery

struct MetadataTests {
    @Test func formatsExifSummary() {
        #expect(PhotoMetadata.summary(exposure: 1.0 / 2000, aperture: 5.6, iso: 400) == "1/2000s • f/5.6 • ISO 400")
        #expect(PhotoMetadata.summary(exposure: 2.5, aperture: 8, iso: nil) == "2.5s • f/8")
        #expect(PhotoMetadata.summary(exposure: nil, aperture: nil, iso: nil) == nil)
    }

    @Test func parsesDatesWithOffsetAndSubseconds() throws {
        let date = try #require(PhotoMetadata.parseDate("2026:12:16 09:30:00", subseconds: "50", offset: "-05:00"))
        #expect(date == Date(timeIntervalSince1970: 1_797_431_400.5))
        #expect(PhotoMetadata.parseDate("0000:00:00 00:00:00", subseconds: nil, offset: nil) == nil)
        #expect(PhotoMetadata.parseDate("garbage", subseconds: nil, offset: nil) == nil)
    }

    @MainActor @Test func readsDisplayedDimensionsOfRotatedPhotos() throws {
        let env = try TestEnvironment()
        let url = try env.addJPEG("P.JPG", width: 600, height: 400, orientation: 6)
        let metadata = PhotoMetadata(contentsOf: url)
        #expect(metadata.pixelWidth == 400 && metadata.pixelHeight == 600)
        #expect(metadata.exifSummary == "1/2000s • f/5.6 • ISO 400")

        let source = ImageSource(id: UUID(), primaryURL: url, pairedJpegURL: nil, thumbnailURL: url, isRaw: false)
        let full = try #require(ImageDecoder.fullResolution(for: source))
        #expect(full.width == 400 && full.height == 600)
        let small = try #require(ImageDecoder.preview(for: source, maxPixelSize: 300))
        #expect(small.width == 200 && small.height == 300)
    }
}

struct ExportTests {
    private func item(raw: String, jpeg: String?) -> ExportItem {
        ExportItem(source: ImageSource(
            id: UUID(), primaryURL: URL(filePath: "/s/\(raw)"), pairedJpegURL: jpeg.map { URL(filePath: "/s/\($0)") },
            thumbnailURL: URL(filePath: "/t"), isRaw: raw.hasSuffix("NEF")
        ), baseName: "A")
    }

    @Test func choosesOriginalFiles() async throws {
        let directory = URL.temporaryDirectory
        let pair = try await PhotoExporter.prepare(
            item(raw: "A.NEF", jpeg: "A.JPG"), format: .original, preferCameraJpeg: false, stem: "A", in: directory)
        #expect(pair.all.map(\.lastPathComponent) == ["A.JPG", "A.NEF"])
        let camera = try await PhotoExporter.prepare(
            item(raw: "A.NEF", jpeg: "A.JPG"), format: .jpeg, preferCameraJpeg: true, stem: "A", in: directory)
        #expect(camera.all.map(\.lastPathComponent) == ["A.JPG"])
        let heic = try await PhotoExporter.prepare(
            item(raw: "A.HEIC", jpeg: nil), format: .jpeg, preferCameraJpeg: false, stem: "A", in: directory)
        #expect(heic.all.map(\.lastPathComponent) == ["A.HEIC"])
    }

    @Test func unreadableRawReportsFailure() async throws {
        await #expect(throws: ExportError.self) {
            _ = try await PhotoExporter.prepare(
                item(raw: "missing.NEF", jpeg: nil), format: .jpeg, preferCameraJpeg: false, stem: "A",
                in: URL.temporaryDirectory)
        }
    }
}

/// Runs against real Nikon files fetched by `scripts/fetch-raw-samples.sh`.
struct RawSampleTests {
    static let samples: [URL] = {
        let directory = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "RawSamples")
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return (files ?? []).filter { $0.pathExtension == "NEF" }.sorted { $0.path < $1.path }
    }()

    @Test(.enabled(if: !samples.isEmpty, "Run scripts/fetch-raw-samples.sh"), arguments: samples)
    func decodesAndExportsNikonRaw(_ url: URL) throws {
        let metadata = PhotoMetadata(contentsOf: url)
        #expect(metadata.cameraModel?.hasPrefix("NIKON D") == true)
        #expect(metadata.capturedAt != nil)
        #expect(metadata.exifSummary?.contains("ISO") == true)

        let source = ImageSource(id: UUID(), primaryURL: url, pairedJpegURL: nil, thumbnailURL: url, isRaw: true)
        var preview: CGImage?
        let previewTime = ContinuousClock().measure { preview = ImageDecoder.preview(for: source, maxPixelSize: 2400) }
        #expect(try #require(preview).width >= 1200)
        print("PERF preview", url.lastPathComponent, previewTime)

        let output = URL.temporaryDirectory.appending(path: "\(UUID()).jpg")
        defer { try? FileManager.default.removeItem(at: output) }
        #expect(PhotoExporter.renderJPEG(from: url, to: output))
        let exported = PhotoMetadata(contentsOf: output)
        #expect(exported.pixelWidth == metadata.pixelWidth)
        #expect(exported.pixelHeight == metadata.pixelHeight)
        #expect(exported.captureStamp == metadata.captureStamp)
        #expect(exported.cameraModel == metadata.cameraModel)
        #expect(exported.exifSummary == metadata.exifSummary)
    }
}
