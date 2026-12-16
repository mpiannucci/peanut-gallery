import Foundation

/// Finds runs of photos taken in quick succession.
enum BurstGrouper {
    static let enabledKey = "groupsBursts"
    /// Cameras that record whole seconds only still put a continuous burst one second apart.
    static let maximumGap: TimeInterval = 1
    static let minimumCount = 3

    /// `shots` must be in capture order.
    static func ranges(in shots: [Shot]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        var previous: (date: Date?, camera: String?)?
        func close(at end: Int) {
            if end - start >= minimumCount { result.append(start..<end) }
            start = end
        }
        for (index, shot) in shots.enumerated() {
            let current = (date: shot.capturedAt, camera: shot.cameraModel)
            let continues = if let date = current.date, let last = previous?.date {
                abs(date.timeIntervalSince(last)) <= maximumGap && current.camera == previous?.camera
            } else {
                false
            }
            if !continues { close(at: index) }
            previous = current
        }
        close(at: shots.count)
        return result
    }

    /// The sharpest of several photos, once enough have been analyzed to compare.
    static func sharpest(of shots: [Shot]) -> Shot? {
        let scored = shots.compactMap { shot in shot.sharpness.flatMap { $0 >= 0 ? (shot: shot, score: $0) : nil } }
        guard scored.count > 1 else { return nil }
        return scored.max { $0.score < $1.score }?.shot
    }
}
