// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Commands as actions of views: Copy, Delete, Escape and the arrow keys, or any action by its
// selector. A view's commands are its hosting view's while something in the view has the keyboard:
// the hosting view answers them for menus and buttons, and does what the key bindings say when what
// is focused doesn't take a key. The innermost view's command goes first, and one without an action
// takes the command and does nothing.

import AppKit
import ObjectiveC
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

struct _FinchCommand {
    var selectors: Set<Selector>
    var isEnabled: () -> Bool = { true }
    var action: ((Selector) -> Void)?
}

private struct _FinchCommandsKey: EnvironmentKey {
    static var defaultValue: [_FinchCommand] { [] }
}

extension EnvironmentValues {
    /// The commands of the views around, the innermost's last.
    var _finchCommands: [_FinchCommand] {
        get { self[_FinchCommandsKey.self] }
        set { self[_FinchCommandsKey.self] = newValue }
    }
}

extension View {
    nonisolated func _finchCommand(_ selectors: Set<Selector>, isEnabled: @escaping () -> Bool = { true },
                                   perform action: ((Selector) -> Void)?) -> some View {
        transformEnvironment(\._finchCommands) {
            $0.append(_FinchCommand(selectors: selectors, isEnabled: isEnabled, action: action))
        }
    }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    nonisolated public func onCommand(_ selector: Selector, perform action: (() -> Void)?) -> some View {
        _finchCommand([selector], perform: action.map { action in { _ in action() } })
    }

    nonisolated public func onDeleteCommand(perform action: (() -> Void)?) -> some View {
        _finchCommand([#selector(NSText.delete(_:)), #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:))],
                      perform: action.map { action in { _ in action() } })
    }

    nonisolated public func onExitCommand(perform action: (() -> Void)?) -> some View {
        _finchCommand([#selector(NSResponder.cancelOperation(_:))], perform: action.map { action in { _ in action() } })
    }
}

@available(macOS 10.15, *)
public enum MoveCommandDirection: Sendable {
    case up
    case down
    case left
    case right

    private static let selectors: [Selector: MoveCommandDirection] = [
        #selector(NSResponder.moveUp(_:)): .up, #selector(NSResponder.moveDown(_:)): .down,
        #selector(NSResponder.moveLeft(_:)): .left, #selector(NSResponder.moveRight(_:)): .right,
    ]

    static var commands: Set<Selector> { Set(selectors.keys) }

    init?(_ selector: Selector) {
        guard let direction = Self.selectors[selector] else { return nil }
        self = direction
    }

    /// The direction of the arrow key that was pressed.
    init?(_ event: NSEvent) {
        switch event.specialKey {
        case .upArrow: self = .up
        case .downArrow: self = .down
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        default: return nil
        }
    }

    var selector: Selector { Self.selectors.first { $0.value == self }!.key }
}

@available(macOS 10.15, *)
extension View {
    nonisolated public func onMoveCommand(perform action: ((MoveCommandDirection) -> Void)?) -> some View {
        _finchCommand(MoveCommandDirection.commands, perform: action.map { action in { selector in
            if let direction = MoveCommandDirection(selector) { action(direction) }
        } })
    }
}

// MARK: - In the hosting view

/// A view AppKit has in a hosting view, and the environment it is in there.
protocol _FinchEnvironmentHolder: NSView {
    var environment: EnvironmentValues { get }
}

extension PlatformViewHost: _FinchEnvironmentHolder {}

@MainActor
enum _FinchCommands {
    /// The command of a selector in a hosting view: of the views around what has the keyboard.
    static func command(for selector: Selector, in host: NSView) -> _FinchCommand? {
        guard let focused = host.window?.firstResponder as? NSView else { return nil }
        // (the outermost of AppKit's views is the one in this hosting view: others are in ones inside it)
        var commands: [_FinchCommand] = [], view = focused
        while view !== host {
            if let key = view as? FinchFocusKeyView {
                commands = key.commands
            } else if let holder = view as? any _FinchEnvironmentHolder {
                commands = holder.environment._finchCommands
            }
            guard let next = view.superview else { return nil }
            view = next
        }
        return commands.last { $0.selectors.contains(selector) }
    }

    /// Whether a class has a method that takes a sender by itself.
    static func isAction(_ selector: Selector) -> Bool {
        let name = String(cString: sel_getName(selector))
        return name.hasSuffix(":") && name.dropLast().allSatisfy { $0 != ":" }
    }

    /// Does the commands the key bindings have for a key; false if none is among the views'.
    static func handle(_ event: NSEvent, in host: NSView) -> Bool {
        let bindings = Bindings()
        bindings.interpretKeyEvents([event])
        var handled = false
        for selector in bindings.selectors {
            guard let command = command(for: selector, in: host) else { continue }
            command.action?(selector)
            handled = true
        }
        // an arrow key with others held down moves too, if what they mean together isn't a command,
        // and the Escape key exits
        let selector = event.keyCode == 53 ? #selector(NSResponder.cancelOperation(_:)) : MoveCommandDirection(event)?.selector
        if !handled, let selector, let command = command(for: selector, in: host) {
            command.action?(selector)
            handled = true
        }
        return handled
    }

    /// Whether a key is for commands only, and no key press: Escape and the arrow keys with Command.
    static func isCommandOnly(_ event: NSEvent) -> Bool {
        event.modifierFlags.contains(.command) && (event.keyCode == 53 || MoveCommandDirection(event) != nil)
    }

    /// Hears what the key bindings make of a key.
    private final class Bindings: NSView {
        var selectors: [Selector] = []
        override func doCommand(by selector: Selector) { selectors.append(selector) }
        override func insertText(_ insertString: Any) {}
    }
}

/// What does a hosting view's commands, for senders that call the action's method: it has a method
/// for each selector, whichever they are.
final class _FinchCommandTarget: NSObject {
    private let selector: Selector
    private let action: (Selector) -> Void

    init(_ selector: Selector, _ action: @escaping (Selector) -> Void) {
        self.selector = selector
        self.action = action
        if class_getInstanceMethod(Self.self, selector) == nil {
            let method: @convention(block) (_FinchCommandTarget, Any?) -> Void = { target, _ in target.action(target.selector) }
            class_addMethod(Self.self, selector, imp_implementationWithBlock(method), "v@:@")
        }
    }
}
