import Foundation

/// Runs heavy image work on threads of its own.
///
/// Vision, Core Image and RAW decoding block their thread while waiting for work they start
/// elsewhere. On Swift's small pool of shared threads, a few of those at once leave none free and
/// hang the app. These lanes also limit how many full-size images are in memory together.
enum ImageWork {
    enum Lane {
        /// Reduced-size decoding.
        case previews
        /// Anything developed with Core Image. One at a time, as each already uses the whole GPU.
        case renders
        /// Background analysis, which must never hold up what is on screen.
        case analysis

        fileprivate var queue: OperationQueue {
            switch self {
            case .previews: ImageWork.previews
            case .renders: ImageWork.renders
            case .analysis: ImageWork.analysis
            }
        }
    }

    private static let previews = makeQueue("previews", limit: 4, quality: .userInitiated)
    private static let renders = makeQueue("renders", limit: 1, quality: .userInitiated)
    private static let analysis = makeQueue("analysis", limit: 1, quality: .utility)

    /// Urgent work goes ahead of anything waiting in the same lane.
    static func run<Output: Sendable>(
        _ lane: Lane, isUrgent: Bool = false, _ work: @escaping @Sendable () -> Output
    ) async -> Output {
        await withCheckedContinuation { continuation in
            let operation = BlockOperation {
                continuation.resume(returning: autoreleasepool(invoking: work))
            }
            operation.queuePriority = isUrgent ? .high : .normal
            lane.queue.addOperation(operation)
        }
    }

    private static func makeQueue(_ name: String, limit: Int, quality: QualityOfService) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = "PeanutGallery.\(name)"
        queue.maxConcurrentOperationCount = limit
        queue.qualityOfService = quality
        return queue
    }
}
