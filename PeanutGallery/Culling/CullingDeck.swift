import CoreGraphics
import Foundation
import SwiftUI

/// The ordered queue being culled, with multi-step undo.
///
/// The queue is fixed when the deck opens, so triaging a shot never reshuffles what follows.
@MainActor
@Observable
final class CullingDeck {
    private struct Decision {
        let index: Int
        /// Every shot changed, with what it was before.
        let previous: [CompareModel.Change]
        /// Shots decided away from the deck, which it then skips.
        var settled: Set<UUID> = []
    }

    private(set) var shots: [Shot]
    private(set) var index: Int
    private var history: [Decision] = []
    private var bursts: [Range<Int>]
    private var settled: Set<UUID> = []

    init(shots: [Shot], startingAt shotID: UUID? = nil) {
        self.shots = shots
        index = shots.firstIndex { $0.id == shotID } ?? 0
        bursts = BurstGrouper.ranges(in: shots)
    }

    var current: Shot? { shots.indices.contains(index) ? shots[index] : nil }
    /// The neighbors to page to, decided or not.
    var preceding: Shot? { shots.indices.contains(index - 1) ? shots[index - 1] : nil }
    var following: Shot? { shots.indices.contains(index + 1) ? shots[index + 1] : nil }
    /// The shot that comes up once the current one is decided.
    var next: Shot? {
        let position = position(after: index)
        return shots.indices.contains(position) ? shots[position] : nil
    }
    var canUndo: Bool { !history.isEmpty }
    var isFinished: Bool { index >= shots.count }

    /// The current shot plus those worth decoding ahead of time, most urgent first.
    var prewarmWindow: [Shot] {
        [0, 1, -1, 2, 3, -2].map { index + $0 }.filter(shots.indices.contains).map { shots[$0] }
    }

    /// Pages by one without deciding anything. Paging past the last shot finishes the deck.
    func move(by offset: Int) -> Bool {
        guard (0...shots.count).contains(index + offset) else { return false }
        index += offset
        return true
    }

    func decide(_ status: TriageStatus) {
        guard let current else { return }
        decide([current.id: status])
    }

    /// The burst around the current shot, if it is part of one.
    var currentBurst: [Shot]? {
        bursts.first { $0.contains(index) }.map { Array(shots[$0]) }
    }

    /// Decides several shots as a single step, then moves past the last of them.
    func decide(_ decisions: [UUID: TriageStatus]) {
        let changed = shots.indices.filter { decisions[shots[$0].id] != nil }
        guard let last = changed.last else { return }
        history.append(Decision(index: index, previous: changed.map { CompareModel.Change(shots[$0]) }))
        for position in changed { shots[position].triage(decisions[shots[position].id]!) }
        index = position(after: last)
    }

    /// Takes in decisions already made while comparing as a single step, then moves on if the
    /// current shot was one of them.
    func record(_ changes: [CompareModel.Change]) {
        guard !changes.isEmpty else { return }
        let decided = Set(changes.filter { $0.shot.status.isDecided }.map(\.shot.id)).subtracting(settled)
        history.append(Decision(index: index, previous: changes, settled: decided))
        settled.formUnion(decided)
        if let current, decided.contains(current.id) { index = position(after: index) }
    }

    private func position(after position: Int) -> Int {
        shots.indices.first { $0 > position && !settled.contains(shots[$0].id) } ?? shots.count
    }

    /// Returns the status being undone, or `nil` when there is nothing left to undo.
    @discardableResult
    func undo() -> TriageStatus? {
        guard let last = history.popLast() else { return nil }
        index = last.index
        let undone = current?.status ?? .unreviewed
        last.previous.forEach { $0.revert() }
        settled.subtract(last.settled)
        return undone
    }

    /// Starts over with a new queue. Earlier decisions can no longer be undone.
    func restart(with shots: [Shot]) {
        self.shots = shots
        index = 0
        history = []
        settled = []
        bursts = BurstGrouper.ranges(in: shots)
    }
}

enum DeckSwipe {
    case keep, discard, next, previous
}

/// Turns the end of a drag into an action: up keeps, down discards, sideways pages.
enum SwipeResolver {
    /// `nil` until the finger has moved far enough to tell; a drag begins with no movement at all.
    static func axis(of translation: CGSize) -> Axis? {
        guard hypot(translation.width, translation.height) >= 8 else { return nil }
        return abs(translation.width) > abs(translation.height) ? .horizontal : .vertical
    }

    /// `axis` is the one the drag started along, so a curved swipe can't change its meaning.
    static func resolve(translation: CGSize, velocity: CGSize, axis: Axis, width: CGFloat) -> DeckSwipe? {
        let distance = axis == .vertical ? translation.height : translation.width
        let speed = axis == .vertical ? velocity.height : velocity.width

        // A flick back toward the centre means the user changed their mind.
        let isReversing = speed * distance < 0 && abs(speed) > 200
        if isReversing { return nil }

        let isFlick = abs(distance) > 24 && abs(speed) > 600
        let isLongDrag = abs(distance) > threshold(width: width)
        guard isFlick || isLongDrag else { return nil }
        return switch axis {
        case .vertical: distance < 0 ? .keep : .discard
        case .horizontal: distance < 0 ? .next : .previous
        }
    }

    /// How close a vertical pull is to counting, from 0 to 1.
    static func progress(of height: CGFloat, width: CGFloat) -> CGFloat {
        min(1, abs(height) / threshold(width: width))
    }

    static func threshold(width: CGFloat) -> CGFloat { min(width * 0.28, 180) }
}

/// A drag in progress. It commits to paging or deciding once its direction is clear, then follows
/// the finger along that axis.
struct SwipeDrag {
    var offset = CGSize.zero
    /// Whether photos sit side by side to page through, rather than stacked to decide on.
    var isPaging = false
    private var axis: Axis?

    mutating func follow(_ translation: CGSize, hasPrevious: Bool, hasNext: Bool) {
        guard let axis = axis ?? SwipeResolver.axis(of: translation) else { return }
        self.axis = axis
        isPaging = axis == .horizontal
        if isPaging {
            let canPage = translation.width > 0 ? hasPrevious : hasNext
            offset = CGSize(width: translation.width * (canPage ? 1 : 0.3), height: 0)
        } else {
            offset = CGSize(width: translation.width * 0.3, height: translation.height)
        }
    }

    /// `end` is `nil` when the drag was interrupted.
    mutating func finish(_ end: (translation: CGSize, velocity: CGSize)?, width: CGFloat) -> DeckSwipe? {
        defer { axis = nil }
        guard let end, let axis = axis ?? SwipeResolver.axis(of: end.translation) else { return nil }
        return SwipeResolver.resolve(translation: end.translation, velocity: end.velocity, axis: axis, width: width)
    }

    /// Call right after changing photo: every card moved one place over, so this leaves them where
    /// they were, ready to slide the rest of the way.
    mutating func shift(by pages: Int, pageWidth: CGFloat) {
        isPaging = true
        offset = CGSize(width: offset.width + CGFloat(pages) * pageWidth, height: 0)
    }
}
