import CoreGraphics
import Foundation
import Vision

/// Estimates how sharp the subject is, entirely on the device.
///
/// Each detailed patch is compared with a blurred copy of itself: blurring changes a sharp patch a
/// lot and an already soft one very little. Being a ratio, the result hardly depends on contrast
/// or brightness, so it can be compared between photos.
enum SharpnessAnalyzer {
    static let enabledKey = "showsSharpness"
    static let unknown = -1.0
    /// Chosen to flag only clearly soft photos. It is a hint, so misses are better than false alarms.
    static let softThreshold = 0.40

    static func isSoft(_ score: Double?) -> Bool {
        guard let score, score >= 0 else { return false }
        return score < softThreshold
    }

    static func score(for source: ImageSource) async -> Double? {
        await ImageWork.run(.analysis) {
            guard let image = ImageDecoder.preview(for: source, maxPixelSize: 2048) else { return nil }
            return score(image, region: subject(of: image)) ?? unknown
        }
    }

    /// Where a viewer's eye goes, so a soft background doesn't count against a sharp subject.
    private static func subject(of image: CGImage) -> CGRect? {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        guard let objects = request.results?.first?.salientObjects, let first = objects.first else { return nil }
        let box = objects.dropFirst().reduce(first.boundingBox) { $0.union($1.boundingBox) }
        return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }

    /// `region` is in fractions of the photo with a top-left origin. Returns `nil` when there is
    /// too little detail to judge, such as open sky.
    static func score(_ image: CGImage, region: CGRect? = nil) -> Double? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        let area = (region ?? CGRect(x: 0, y: 0, width: 1, height: 1))
            .applying(CGAffineTransform(scaleX: CGFloat(width), y: CGFloat(height)))
            .intersection(CGRect(x: 5, y: 5, width: width - 10, height: height - 10))
        let tile = 64
        guard area.width >= CGFloat(tile), area.height >= CGFloat(tile) else { return nil }

        var scores: [Double] = []
        pixels.withUnsafeBufferPointer { buffer in
            let data = buffer.baseAddress!
            for top in stride(from: Int(area.minY), through: Int(area.maxY) - tile, by: tile) {
                for left in stride(from: Int(area.minX), through: Int(area.maxX) - tile, by: tile) {
                    // The weaker direction decides, so motion blur along one axis is caught too.
                    let across = detail(data, left: left, top: top, tile: tile, rowBytes: width, step: 1)
                    let down = detail(data, left: left, top: top, tile: tile, rowBytes: width, step: width)
                    if let across, let down { scores.append(min(across, down)) }
                }
            }
        }
        guard scores.count >= 4 else { return nil }
        let best = scores.sorted(by: >).prefix(max(4, scores.count / 5))
        return best.reduce(0, +) / Double(best.count)
    }

    /// Share of the neighbouring-pixel differences that a 9-pixel blur removes.
    private static func detail(
        _ data: UnsafePointer<UInt8>, left: Int, top: Int, tile: Int, rowBytes: Int, step: Int
    ) -> Double? {
        var total = 0
        var lost = 0
        for y in top..<(top + tile) {
            let row = data + y * rowBytes
            for x in left..<(left + tile) {
                let pixel = row + x
                let difference = abs(Int(pixel[0]) - Int(pixel[-step])) * 9
                // Equals nine times the same difference measured on the blurred image.
                let blurred = abs(Int(pixel[4 * step]) - Int(pixel[-5 * step]))
                total += difference
                lost += max(0, difference - blurred)
            }
        }
        // Below this there is only noise or a plain surface.
        guard Double(total) / Double(9 * tile * tile) > 0.6 else { return nil }
        return Double(lost) / Double(total)
    }
}

extension PhotoLibrary {
    /// Scores a session's photos one at a time at low priority. Results are applied in batches,
    /// because each change redraws the session. Stops when the calling task is cancelled.
    func analyzeSharpness(of session: ImportSession) async {
        var pending: [(shot: Shot, source: ImageSource)] = session.sortedShots.compactMap { shot in
            guard shot.sharpness == nil, shot.status != .discarded else { return nil }
            return imageSource(for: shot).map { (shot, $0) }
        }
        pending.reverse()
        var results: [(shot: Shot, score: Double)] = []
        func apply() {
            for (shot, score) in results where shot.modelContext != nil { shot.sharpness = score }
            results = []
            try? context.save()
        }
        while let next = pending.popLast(), !Task.isCancelled {
            // Unreadable, perhaps because the card is out. It is tried again next time.
            if let score = await SharpnessAnalyzer.score(for: next.source) { results.append((next.shot, score)) }
            if results.count == 12 { apply() }
        }
        if !results.isEmpty { apply() }
    }
}
