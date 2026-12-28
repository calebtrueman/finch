// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Moving a list's rows by dragging them, and dropping things between them, as the row's
// collection takes it (onMove, onInsert and dropDestination on the ForEach).

import AppKit
import SwiftUICore
import UniformTypeIdentifiers

/// What a row's traits say about editing the collection it is of.
struct _FinchEditedRow {
    /// Which collection of the list, and the row's place in it.
    var collection: Int?
    var offset: Int?
    var move: ((IndexSet, Int) -> Void)?
    var insertion: _FinchInsertion?
    var provider: (() -> NSItemProvider?)?

    init(_ child: _VariadicView.Children.Element) {
        collection = child[DynamicViewContentIDTraitKey.self]
        offset = child[DynamicViewContentOffsetTraitKey.self]
        move = child[IsMoveDisabledTraitKey.self] ? nil : child[OnMoveTraitKey.self]
        insertion = child[_FinchOnInsertTraitKey.self]
        provider = child[ItemProviderTraitKey.self]
    }

    var takesDrops: Bool { move != nil || insertion != nil }
}

/// What is over a collection's first row, a header or a row that takes no drops: what is dropped
/// there goes before the row.
struct _FinchDropBefore: ViewModifier {
    var row: _FinchEditedRow?
    @State private var isAfter: Bool?

    func body(content: Content) -> some View {
        if let row, row.takesDrops {
            content
                .overlay(alignment: .bottom) {
                    if isAfter != nil { Color.accentColor.frame(height: 2) }
                }
                .onDrop(of: [_FinchRowEditing.type] + (row.insertion?.types ?? []),
                        delegate: _FinchRowDrop(row: row, isAfter: $isAfter, height: .infinity))
        } else {
            content
        }
    }
}

/// Behind a list's rows, its margin and what is under them: what is dropped there goes after the
/// last row that takes drops, as a drop on the whole table does.
struct _FinchDropAtEnd: View {
    var row: _FinchEditedRow?
    @State private var isAfter: Bool?

    var body: some View {
        if let row {
            Color.clear.onDrop(of: [_FinchRowEditing.type] + (row.insertion?.types ?? []),
                               delegate: _FinchRowDrop(row: row, isAfter: $isAfter, height: -.infinity))
        }
    }
}

struct _FinchRowEditing: ViewModifier {
    var row: _FinchEditedRow
    /// Where a drop would go: before the row, or after it.
    @State private var isAfter: Bool?
    @State private var height: CGFloat = 0

    /// The row being dragged: its collection and place.
    @MainActor static var dragged: (collection: Int, offset: Int)?
    /// Marks a row on the pasteboard that has no provider of its own.
    static let type = UTType(exportedAs: "org.finch.swiftui.list-row")

    func body(content: Content) -> some View {
        if row.move != nil || row.insertion != nil || row.provider != nil {
            content
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
                .overlay(alignment: isAfter == true ? .bottom : .top) {
                    if isAfter != nil { Color.accentColor.frame(height: 2) }
                }
                .modifier(_FinchRowDrag(row: row))
                .onDrop(of: [Self.type] + (row.insertion?.types ?? []),
                        delegate: _FinchRowDrop(row: row, isAfter: $isAfter, height: height))
        } else {
            content
        }
    }
}

private struct _FinchRowDrag: ViewModifier {
    var row: _FinchEditedRow

    func body(content: Content) -> some View {
        if row.move != nil || row.provider != nil {
            content.onDrag {
                _FinchRowEditing.dragged = row.move == nil ? nil : row.collection.flatMap { id in row.offset.map { (id, $0) } }
                let provider = row.provider?() ?? NSItemProvider()
                provider.registerDataRepresentation(forTypeIdentifier: _FinchRowEditing.type.identifier, visibility: .ownProcess) { done in
                    done(Data([0]), nil)
                    return nil
                }
                return provider
            }
        } else {
            content
        }
    }
}

private struct _FinchRowDrop: DropDelegate {
    var row: _FinchEditedRow
    @Binding var isAfter: Bool?
    var height: CGFloat

    private var moved: Int? {
        guard let dragged = _FinchRowEditing.dragged, row.move != nil, dragged.collection == row.collection else { return nil }
        return dragged.offset
    }

    /// Only the first quarter of a row is before it, as in a table view.
    private func goesAfter(_ info: DropInfo) -> Bool { info.location.y >= height / 4 }

    func validateDrop(info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: [_FinchRowEditing.type]), moved != nil { return true }
        return row.insertion.map { info.hasItemsConforming(to: $0.types) } ?? false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        isAfter = goesAfter(info)
        return DropProposal(operation: moved == nil ? .copy : .move)
    }

    func dropExited(info: DropInfo) { isAfter = nil }

    func performDrop(info: DropInfo) -> Bool {
        isAfter = nil
        guard let offset = row.offset else { return false }
        let destination = goesAfter(info) ? offset + 1 : offset
        if info.hasItemsConforming(to: [_FinchRowEditing.type]), let moved {
            _FinchRowEditing.dragged = nil
            // to where it is already: nothing
            if destination != moved, destination != moved + 1 { row.move?([moved], destination) }
            return true
        }
        guard let insertion = row.insertion else { return false }
        insertion.action(destination, info.itemProviders(for: insertion.types))
        return true
    }
}

/// The view that has the keyboard for a list whose row was clicked: arrows move the selection, and
/// other keys are the commands of the views around.
struct _FinchListKeys: NSViewRepresentable {
    var keys: Anchor
    var move: (Int) -> Void
    /// Whether the list has the keyboard, in the key window: its selection is brighter then.
    var hasFocus: Binding<Bool>

    final class Anchor {
        weak var view: NSView?

        @MainActor func focus() { view?.window?.makeFirstResponder(view) }
    }

    final class KeyView: NSView {
        var move: (Int) -> Void = { _ in }

        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
        override func moveUp(_ sender: Any?) { move(-1) }
        override func moveDown(_ sender: Any?) { move(1) }

        var focusChanged: (Bool) -> Void = { _ in }
        private var observers: [NSObjectProtocol] = []

        private func update(_ isFirst: Bool? = nil) {
            let hasFocus = (isFirst ?? (window?.firstResponder === self)) && window?.isKeyWindow == true
            // after the update this may be part of
            DispatchQueue.main.async { [weak self] in self?.focusChanged(hasFocus) }
        }

        override func becomeFirstResponder() -> Bool {
            update(true)
            return true
        }

        override func resignFirstResponder() -> Bool {
            update(false)
            return true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = window.map { window in
                [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
                    NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                        MainActor.assumeIsolated { self?.update() }
                    }
                }
            } ?? []
        }

        override func doCommand(by selector: Selector) {
            if responds(to: selector) { perform(selector, with: self) } else { super.doCommand(by: selector) }
        }
    }

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        keys.view = view
        view.move = move
        let hasFocus = hasFocus
        view.focusChanged = { if hasFocus.wrappedValue != $0 { hasFocus.wrappedValue = $0 } }
    }
}
