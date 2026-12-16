import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The files behind one shot, detached from SwiftData so it can cross actors.
struct ImageSource: Sendable, Hashable, Identifiable {
    let id: UUID
    let primaryURL: URL
    let pairedJpegURL: URL?
    let thumbnailURL: URL
    let isRaw: Bool
    /// Applied to everything shown or exported. The files themselves are never changed.
    var recipe: EditRecipe?
}

enum ImageDecoder {
    static let context = CIContext(options: [.cacheIntermediates: false])

    /// Tier 1: a downsampled preview that avoids demosaicing whenever possible.
    static func preview(for source: ImageSource, maxPixelSize: Int) -> CGImage? {
        if let jpeg = source.pairedJpegURL,
           let image = downsample(jpeg, maxPixelSize: maxPixelSize, allowEmbedded: false),
           max(image.width, image.height) * 2 >= maxPixelSize {
            return image
        }
        guard source.isRaw else {
            // A JPEG's embedded thumbnail is only 160px, but decoding the real image is cheap
            // because ImageIO scales during decompression.
            return downsample(source.primaryURL, maxPixelSize: maxPixelSize, allowEmbedded: false)
        }
        // RAW files carry a large camera-rendered JPEG. Fall back to a true decode only when
        // it turns out to be far too small for the requested size.
        let embedded = downsample(source.primaryURL, maxPixelSize: maxPixelSize, allowEmbedded: true)
        if let embedded, max(embedded.width, embedded.height) * 2 >= maxPixelSize { return embedded }
        return downsample(source.primaryURL, maxPixelSize: maxPixelSize, allowEmbedded: false) ?? embedded
    }

    /// Tier 2: every pixel, for focus checking.
    static func fullResolution(for source: ImageSource) -> CGImage? {
        if let recipe = source.recipe {
            return RecipeRenderer.render(
                source, recipe: recipe, maxPixelSize: nil, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)
            )
        }
        if source.isRaw, let image = renderRaw(source.primaryURL, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)) {
            return image
        }
        let url = source.isRaw ? (source.pairedJpegURL ?? source.primaryURL) : source.primaryURL
        let metadata = PhotoMetadata(contentsOf: url)
        guard let width = metadata.pixelWidth, let height = metadata.pixelHeight else { return nil }
        return downsample(url, maxPixelSize: max(width, height), allowEmbedded: false)
    }

    /// Renders an unedited RAW file at full size.
    static func renderRaw(_ url: URL, colorSpace: CGColorSpace?) -> CGImage? {
        autoreleasepool {
            guard let output = CIRAWFilter(imageURL: url)?.outputImage, !output.extent.isInfinite else { return nil }
            // Not deferred: otherwise it would render later, on whichever thread first draws it.
            return context.createCGImage(
                output, from: output.extent, format: .RGBA8, colorSpace: colorSpace, deferred: false
            )
        }
    }

    private static func downsample(_ url: URL, maxPixelSize: Int, allowEmbedded: Bool) -> CGImage? {
        autoreleasepool {
            let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
            let mode = allowEmbedded
                ? kCGImageSourceCreateThumbnailFromImageIfAbsent
                : kCGImageSourceCreateThumbnailFromImageAlways
            let options = [
                mode: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ] as [CFString: Any]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }

    static func writeJPEG(_ image: CGImage, to url: URL, quality: Double, properties: [CFString: Any] = [:]) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return false }
        var properties = properties
        properties[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}
