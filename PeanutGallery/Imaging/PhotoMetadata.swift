import Foundation
import ImageIO

struct PhotoMetadata: Sendable, Equatable {
    var capturedAt: Date?
    /// Capture time exactly as the camera wrote it. Unlike `capturedAt` this does not depend on
    /// the device's time zone, so it is safe to use in deduplication fingerprints.
    var captureStamp: String?
    var cameraModel: String?
    var exifSummary: String?
    var pixelWidth: Int?
    var pixelHeight: Int?
}

extension PhotoMetadata {
    init(contentsOf url: URL) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any]
        else {
            self.init()
            return
        }
        self.init(properties: properties)
    }

    init(properties: [CFString: Any]) {
        self.init()
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]

        captureStamp = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        capturedAt = captureStamp.flatMap {
            Self.parseDate(
                $0,
                subseconds: exif[kCGImagePropertyExifSubsecTimeOriginal] as? String,
                offset: exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
            )
        }
        cameraModel = (tiff[kCGImagePropertyTIFFModel] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        exifSummary = Self.summary(
            exposure: exif[kCGImagePropertyExifExposureTime] as? Double,
            aperture: exif[kCGImagePropertyExifFNumber] as? Double,
            iso: (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
        )

        let width = properties[kCGImagePropertyPixelWidth] as? Int
        let height = properties[kCGImagePropertyPixelHeight] as? Int
        // Orientations 5 through 8 are rotated a quarter turn.
        let isRotated = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        pixelWidth = isRotated ? height : width
        pixelHeight = isRotated ? width : height
    }

    static func parseDate(_ stamp: String, subseconds: String?, offset: String?) -> Date? {
        let fields = stamp.split { !$0.isNumber }.compactMap { Int($0) }
        guard fields.count >= 6, fields[0] > 0, fields[1] > 0, fields[2] > 0 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = offset.flatMap(timeZone) ?? .current
        let components = DateComponents(
            year: fields[0], month: fields[1], day: fields[2],
            hour: fields[3], minute: fields[4], second: fields[5]
        )
        guard let date = calendar.date(from: components) else { return nil }
        let fraction = subseconds.flatMap { Double("0." + $0.trimmingCharacters(in: .whitespaces)) } ?? 0
        return date.addingTimeInterval(fraction)
    }

    /// Parses an EXIF offset such as `-05:00`.
    private static func timeZone(_ offset: String) -> TimeZone? {
        let parts = offset.dropFirst().split(separator: ":").compactMap { Int($0) }
        guard let sign = offset.first, sign == "+" || sign == "-", parts.count == 2 else { return nil }
        let seconds = parts[0] * 3600 + parts[1] * 60
        return TimeZone(secondsFromGMT: sign == "-" ? -seconds : seconds)
    }

    /// Formats a strip such as `1/2000s • f/5.6 • ISO 400`, omitting whatever is missing.
    static func summary(exposure: Double?, aperture: Double?, iso: Int?) -> String? {
        var parts: [String] = []
        if let exposure, exposure > 0 {
            if exposure < 0.3 {
                parts.append("1/\(Int((1 / exposure).rounded()))s")
            } else {
                parts.append("\(trimmed(exposure))s")
            }
        }
        if let aperture, aperture > 0 { parts.append("f/\(trimmed(aperture))") }
        if let iso, iso > 0 { parts.append("ISO \(iso)") }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    private static func trimmed(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}
