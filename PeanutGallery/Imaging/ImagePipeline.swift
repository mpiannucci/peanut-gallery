import CoreGraphics
import Foundation

/// Memory and disk caching in front of `ImageDecoder`, coalescing duplicate requests.
@MainActor
final class ImagePipeline {
    enum Size: Int, Sendable, CaseIterable {
        case grid = 480
        case deck = 2400
    }

    private final class Entry {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private struct Request: Hashable {
        let source: ImageSource
        let size: Size
    }

    private let cache = NSCache<NSString, Entry>()
    private var inFlight: [Request: Task<CGImage?, Never>] = [:]

    init(memoryLimit: Int = 256 * 1024 * 1024) {
        cache.totalCostLimit = memoryLimit
    }

    /// Synchronous lookup, so views can show a warmed image in their very first frame.
    func cached(_ id: UUID, size: Size) -> CGImage? {
        cache.object(forKey: key(id, size))?.image
    }

    func preview(for source: ImageSource, size: Size) async -> CGImage? {
        if let image = cached(source.id, size: size) { return image }
        let request = Request(source: source, size: size)
        if let task = inFlight[request] { return await task.value }

        let task = Task {
            await ImageWork.run(source.recipe == nil ? .previews : .renders, isUrgent: size == .deck) {
                Self.load(source, size: size)
            }
        }
        inFlight[request] = task
        let image = await task.value
        // `evict` clears the entry when a shot is deleted mid-decode. Don't re-cache it then.
        if inFlight.removeValue(forKey: request) != nil, let image {
            cache.setObject(Entry(image), forKey: key(source.id, size), cost: image.bytesPerRow * image.height)
        }
        return image
    }

    func prewarm(_ sources: [ImageSource], size: Size) {
        for source in sources where cached(source.id, size: size) == nil {
            Task { _ = await preview(for: source, size: size) }
        }
    }

    /// Not cached: one 45MP frame is roughly 180MB, so only the zoomed card may hold it.
    nonisolated func fullResolution(for source: ImageSource) async -> CGImage? {
        await ImageWork.run(.renders, isUrgent: true) { ImageDecoder.fullResolution(for: source) }
    }

    func evict(_ id: UUID) {
        for size in Size.allCases {
            cache.removeObject(forKey: key(id, size))
        }
        inFlight = inFlight.filter { $0.key.source.id != id }
    }

    private func key(_ id: UUID, _ size: Size) -> NSString {
        "\(id.uuidString)-\(size.rawValue)" as NSString
    }

    /// Only unedited grid thumbnails are written to disk; deck previews decode quickly from the
    /// original, and edited thumbnails would go stale.
    private nonisolated static func load(_ source: ImageSource, size: Size) -> CGImage? {
        if let recipe = source.recipe {
            return RecipeRenderer.render(
                source, recipe: recipe, maxPixelSize: size.rawValue,
                colorSpace: CGColorSpace(name: CGColorSpace.displayP3)
            )
        }
        guard size == .grid else {
            return ImageDecoder.preview(for: source, maxPixelSize: size.rawValue)
        }
        let stored = ImageSource(
            id: source.id, primaryURL: source.thumbnailURL, pairedJpegURL: nil,
            thumbnailURL: source.thumbnailURL, isRaw: false
        )
        if FileManager.default.fileExists(atPath: source.thumbnailURL.path),
           let image = ImageDecoder.preview(for: stored, maxPixelSize: size.rawValue) {
            return image
        }
        guard let image = ImageDecoder.preview(for: source, maxPixelSize: size.rawValue) else { return nil }
        // The original may have been purged while decoding; don't leave a stray thumbnail.
        if FileManager.default.fileExists(atPath: source.primaryURL.path) {
            try? FileManager.default.createDirectory(
                at: source.thumbnailURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            _ = ImageDecoder.writeJPEG(image, to: source.thumbnailURL, quality: 0.8)
        }
        return image
    }
}
