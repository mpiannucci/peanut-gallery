import SwiftUI
import UIKit

enum CullingCommand {
    case keep, discard, maybe, next, previous, undo, toggleZoom, edit

    /// The swipe that does the same thing.
    var swipe: DeckSwipe? {
        switch self {
        case .keep: .keep
        case .discard: .discard
        case .next: .next
        case .previous: .previous
        case .maybe, .undo, .toggleZoom, .edit: nil
        }
    }
}

/// Hardware keyboard shortcuts for the culling deck.
///
/// UIKit key commands are used because SwiftUI ignores shortcuts on invisible buttons, and the
/// system would otherwise claim the arrow keys and space bar for focus navigation.
struct CullingKeyCommands: UIViewRepresentable {
    let perform: (CullingCommand) -> Void

    func makeUIView(context: Context) -> KeyCommandView { KeyCommandView() }

    func updateUIView(_ view: KeyCommandView, context: Context) { view.perform = perform }
}

final class KeyCommandView: UIView {
    var perform: (CullingCommand) -> Void = { _ in }

    private static let bindings: [(input: String, modifiers: UIKeyModifierFlags, command: CullingCommand)] = [
        (UIKeyCommand.inputRightArrow, [], .next),
        ("k", [], .keep),
        (UIKeyCommand.inputLeftArrow, [], .previous),
        ("x", [], .discard),
        (UIKeyCommand.inputUpArrow, [], .keep),
        (UIKeyCommand.inputDownArrow, [], .discard),
        ("m", [], .maybe),
        ("z", [], .undo),
        ("z", .command, .undo),
        (" ", [], .toggleZoom),
        ("e", [], .edit),
    ]

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        Self.bindings.map { binding in
            let command = UIKeyCommand(
                input: binding.input, modifierFlags: binding.modifiers, action: #selector(handle)
            )
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { becomeFirstResponder() }
    }

    @objc private func handle(_ sender: UIKeyCommand) {
        let match = Self.bindings.first { $0.input == sender.input && $0.modifiers == sender.modifierFlags }
        if let match { perform(match.command) }
    }
}
