// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Dragging views, to Apple's interface: a drag that starts on the view becomes an AppKit
// dragging session with the view's item (or, in a drag container, with those of the selected
// views), under a picture of the view or of its preview. Drop sessions tell a destination
// about the drag over it.

public import AppKit
public import CoreTransferable
public import Foundation
public import SwiftUICore
public import UniformTypeIdentifiers

// MARK: - Sessions

@available(macOS 15.0, *)
public struct DragSession: Identifiable {
    public enum Phase: Sendable, Hashable {
        case initial
        case active
        case ended(DropOperation)
        case dataTransferCompleted
    }

    public struct ID: Sendable, Hashable {
        var number: Int

        public func matches(_ dragSession: NSDraggingSession) -> Bool { dragSession.draggingSequenceNumber == number }
    }

    var _id: ID
    var _phase = Phase.initial
    var itemIDs: [AnyHashable] = []

    public var id: DragSession.ID { _id }
    public var phase: DragSession.Phase { _phase }
    public var draggedItemIndex: Int { 0 }
    public func draggedItemIDs<ItemID>(for type: ItemID.Type) -> [ItemID] where ItemID: Hashable { itemIDs.compactMap { $0.base as? ItemID } }
    public var location: CGPoint
}

@available(*, unavailable) extension DragSession: Sendable {}

@available(macOS 15.0, *)
extension DragSession.Phase: CustomStringConvertible {
    public var description: String {
        switch self {
        case .initial: "initial"
        case .active: "active"
        case let .ended(operation): "ended with operation \(operation)"
        case .dataTransferCompleted: "completed data transfer"
        }
    }
}

@available(macOS 15.0, *)
extension DragSession.ID: CustomDebugStringConvertible {
    public var debugDescription: String { "DragSession.ID(\(number))" }
}

@available(macOS 15.0, *)
public struct DropSession: Identifiable {
    public struct LocalSession {
        var itemIDs: [AnyHashable]
        public func draggedItemIDs<ItemID>(for type: ItemID.Type) -> [ItemID] where ItemID: Hashable { itemIDs.compactMap { $0.base as? ItemID } }
    }

    public struct ID: Sendable, Hashable, Equatable {
        var number: Int

        public func matches(_ dragInfo: any NSDraggingInfo) -> Bool { dragInfo.draggingSequenceNumber == number }
    }

    public enum Phase: Sendable, Hashable, Equatable {
        case entering
        case active
        case exiting
        case ended(DropOperation)
        case dataTransferCompleted
    }

    var _id: ID
    var _phase: Phase

    public var id: DropSession.ID { _id }
    public var phase: DropSession.Phase { _phase }
    public var localSession: DropSession.LocalSession?
    public var itemsCount: Int
    public var suggestedOperations: DropOperation.Set
    public var size: CGSize
    public var location: CGPoint
}

@available(*, unavailable) extension DropSession: Sendable {}
@available(*, unavailable) extension DropSession.LocalSession: Sendable {}

@available(macOS 15.0, *)
extension DropSession.ID: CustomStringConvertible {
    public var description: String { "\(number)" }
}

@available(macOS 15.0, *)
extension DropSession.Phase: CustomStringConvertible {
    public var description: String {
        switch self {
        case .entering: "entering"
        case .active: "active"
        case .exiting: "exiting"
        case let .ended(operation): "ended with operation \(operation)"
        case .dataTransferCompleted: "data transfer completed"
        }
    }
}

@available(macOS 15.0, *)
extension DropSession: CustomDebugStringConvertible {
    public var debugDescription: String {
        "DropSession(id: \(id), phase: \(phase), itemsCount: \(itemsCount), suggestedOperations: \(suggestedOperations), location: \(location))"
    }
}

// MARK: - Configurations

@available(macOS 15.0, *)
public struct DragConfiguration {
    public struct OperationsWithinApp: Sendable {
        var _allowAlias = false
        var allowCopy, allowMove: Bool
        var _allowDelete: Bool
        public var allowAlias: Bool {
            get { _allowAlias }
            set { _allowAlias = newValue }
        }

        public init(allowCopy: Bool = true, allowMove: Bool = false, allowDelete: Bool = false) {
            self.allowCopy = allowCopy
            self.allowMove = allowMove
            _allowDelete = allowDelete
        }

        var mask: NSDragOperation { _finchMask(copy: allowCopy, move: allowMove, delete: _allowDelete, alias: _allowAlias) }
    }

    public struct OperationsOutsideApp: Sendable {
        var _allowAlias = false
        var allowCopy, allowMove: Bool
        var _allowDelete: Bool
        public var allowAlias: Bool {
            get { _allowAlias }
            set { _allowAlias = newValue }
        }

        public init(allowCopy: Bool = true, allowMove: Bool = false, allowDelete: Bool = false) {
            self.allowCopy = allowCopy
            self.allowMove = allowMove
            _allowDelete = allowDelete
        }

        var mask: NSDragOperation { _finchMask(copy: allowCopy, move: allowMove, delete: _allowDelete, alias: _allowAlias) }
    }

    public var operationsWithinApp: DragConfiguration.OperationsWithinApp
    public var operationsOutsideApp: DragConfiguration.OperationsOutsideApp

    public init(operationsWithinApp: DragConfiguration.OperationsWithinApp = .init(),
                operationsOutsideApp: DragConfiguration.OperationsOutsideApp = .init()) {
        self.operationsWithinApp = operationsWithinApp
        self.operationsOutsideApp = operationsOutsideApp
    }

    public init(allowMove: Bool) { self.init(allowMove: allowMove, allowDelete: false) }

    public init(allowMove: Bool, allowDelete: Bool) {
        self.init(operationsWithinApp: .init(allowMove: allowMove, allowDelete: allowDelete),
                  operationsOutsideApp: .init(allowMove: allowMove, allowDelete: allowDelete))
    }
}

private func _finchMask(copy: Bool, move: Bool, delete: Bool, alias: Bool) -> NSDragOperation {
    var mask: NSDragOperation = []
    if copy { mask.insert(.copy) }
    if move { mask.insert(.move) }
    if delete { mask.insert(.delete) }
    if alias { mask.insert(.link) }
    return mask
}

@available(macOS 15.0, *)
extension DragConfiguration: CustomDebugStringConvertible {
    public var debugDescription: String {
        func list(_ name: String, _ alias: Bool, _ copy: Bool, _ move: Bool, _ delete: Bool) -> String {
            "\(name)(_allowAlias: \(alias), allowCopy: \(copy), allowMove: \(move), _allowDelete: \(delete))"
        }
        let within = operationsWithinApp, outside = operationsOutsideApp
        return "DragConfiguration(operationsWithinApp: "
            + list("OperationsWithinApp", within._allowAlias, within.allowCopy, within.allowMove, within._allowDelete)
            + ", operationsOutsideApp: "
            + list("OperationsOutsideApp", outside._allowAlias, outside.allowCopy, outside.allowMove, outside._allowDelete) + ")"
    }
}

@available(*, unavailable) extension DragConfiguration: Sendable {}

@available(macOS 15.0, *)
public struct DropConfiguration {
    var _operation: DropOperation
    var _acceptedItemCount: Int?

    public var operation: DropOperation { _operation }
    public var acceptedItemCount: Int? {
        get { _acceptedItemCount }
        set { _acceptedItemCount = newValue }
    }

    public init(operation: DropOperation) { _operation = operation }
}

@available(*, unavailable) extension DropConfiguration: Sendable {}

@available(macOS 15.0, *)
public struct DragDropPreviewsFormation: Sendable, Hashable {
    enum Kind: String { case `default`, none, pile, list, stack }
    var kind: Kind

    public static let `default` = DragDropPreviewsFormation(kind: .default)
    public static let none = DragDropPreviewsFormation(kind: .none)
    public static let pile = DragDropPreviewsFormation(kind: .pile)
    public static let list = DragDropPreviewsFormation(kind: .list)
    public static let stack = DragDropPreviewsFormation(kind: .stack)

    var native: NSDraggingFormation {
        switch kind {
        case .default: .default
        case .none: .none
        case .pile: .pile
        case .list: .list
        case .stack: .stack
        }
    }
}

@available(macOS 15.0, *)
extension DragDropPreviewsFormation: CustomStringConvertible {
    public var description: String { kind.rawValue }
}

// MARK: - What is around a source or a destination

struct _FinchDragOptions {
    var configuration = DragConfiguration()
    var formation = DragDropPreviewsFormation.default
    var sessionUpdated: ((DragSession) -> Void)?
    /// What each container around, by namespace (nil: none), drags for the ids of its items.
    var containers: [Namespace.ID?: ([AnyHashable]) -> [NSItemProvider]?] = [:]
    var selections: [Namespace.ID?: () -> [AnyHashable]] = [:]
    var dropConfiguration: ((DropSession) -> DropConfiguration)?
    var dropUpdated: ((DropSession) -> Void)?
    var dropFormation = DragDropPreviewsFormation.default
}

private struct _FinchDragOptionsKey: EnvironmentKey {
    static var defaultValue: _FinchDragOptions { .init() }
}

extension EnvironmentValues {
    var _finchDrag: _FinchDragOptions {
        get { self[_FinchDragOptionsKey.self] }
        set { self[_FinchDragOptionsKey.self] = newValue }
    }
}

// MARK: - The source

/// What the hosting view, the dragging session's source, is asked: which operations, and what
/// becomes of the drag.
final class _FinchDragSource {
    var allowsMove = false
    static var current: _FinchDragSource?

    var options: _FinchDragOptions
    var itemIDs: [AnyHashable]

    init(options: _FinchDragOptions, itemIDs: [AnyHashable]) {
        self.options = options
        self.itemIDs = itemIDs
    }

    func tell(_ session: NSDraggingSession, _ phase: DragSession.Phase, _ point: NSPoint) {
        options.sessionUpdated?(DragSession(_id: .init(number: session.draggingSequenceNumber), _phase: phase, itemIDs: itemIDs, location: point))
    }

    func operations(_ context: NSDraggingContext) -> NSDragOperation {
        guard context == .withinApplication else { return options.configuration.operationsOutsideApp.mask }
        let mask = options.configuration.operationsWithinApp.mask
        return allowsMove ? mask.union(.move) : mask
    }

    func end(_ session: NSDraggingSession, _ point: NSPoint, _ operation: NSDragOperation) {
        let ended: DropOperation = operation.contains(.move) ? .move : operation.contains(.delete) ? .delete
            : operation.contains(.link) ? .alias : operation.contains(.copy) ? .copy : .cancel
        tell(session, .ended(ended), point)
        tell(session, .dataTransferCompleted, point)
        Self.current = nil
    }
}

private struct _FinchDraggable: ViewModifier {
    /// The item, and its id where it has one; nil for nothing to drag.
    var item: () -> NSItemProvider?
    var id: () -> AnyHashable? = { nil }
    var namespace: Namespace.ID?
    var preview: AnyView?
    /// Within the app, a drop may move what onDrag gives, whatever the drag's configuration.
    var allowsMove = false
    @State private var anchor = Anchor()
    @Environment(\._finchDrag) private var options
    @Environment(\.self) private var environment

    final class Anchor { weak var view: NSView? }

    struct Place: NSViewRepresentable {
        var anchor: Anchor

        final class PlaceView: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }

        func makeNSView(context: Context) -> PlaceView { PlaceView() }
        func updateNSView(_ view: PlaceView, context: Context) { anchor.view = view }
    }

    func body(content: Content) -> some View {
        content.background(Place(anchor: anchor))
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in begin(content: content) })
    }

    private func providers() -> (items: [NSItemProvider], ids: [AnyHashable]) {
        if let id = id(), let container = options.containers[namespace] {
            // a drag of a selected item drags the selection
            let selected = options.selections[namespace]?() ?? [], ids = selected.contains(id) ? selected : [id]
            if let items = container(ids) { return (items, ids) }
        }
        return (item().map { [$0] } ?? [], id().map { [$0] } ?? [])
    }

    private func begin(content: Content) {
        guard _FinchDragSource.current == nil, let view = anchor.view, let window = view.window, let content = window.contentView,
              let event = NSApp.currentEvent, event.type == .leftMouseDragged else { return }
        // the hosting view is the session's source, as programs that subclass it see
        var parent: NSView? = view
        while let next = parent, !(next is any ViewRendererHost) { parent = next.superview }
        guard let host = parent as? NSView & NSDraggingSource else { return }
        let (items, ids) = providers()
        guard !items.isEmpty else { return }
        var frame = view.convert(view.bounds, to: content), image: NSImage?
        if let preview {
            image = ImageRenderer(content: preview._finchInheriting(environment)).nsImage
            if let size = image?.size {
                frame = NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
            }
        } else if let bitmap = content.bitmapImageRepForCachingDisplay(in: frame) {
            content.cacheDisplay(in: frame, to: bitmap)
            image = NSImage(size: frame.size)
            image?.addRepresentation(bitmap)
        }
        let source = _FinchDragSource(options: options, itemIDs: ids)
        source.allowsMove = allowsMove
        _FinchDragSource.current = source
        let session = host.beginDraggingSession(with: items.enumerated().map { index, provider in
            let item = NSDraggingItem(pasteboardWriter: _finchPasteboardItem(provider))
            item.setDraggingFrame(host.convert(frame.offsetBy(dx: CGFloat(index) * 4, dy: CGFloat(index) * 4), from: content), contents: image)
            return item
        }, event: event, source: host)
        session.draggingFormation = options.formation.native
    }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    nonisolated public func onDrag(_ data: @escaping () -> NSItemProvider) -> some View {
        modifier(_FinchDraggable(item: data, allowsMove: true))
    }

    nonisolated public func onDrag<V>(_ data: @escaping () -> NSItemProvider, @ViewBuilder preview: () -> V) -> some View where V: View {
        modifier(_FinchDraggable(item: data, preview: AnyView(preview()), allowsMove: true))
    }

    @available(macOS 13.0, *)
    nonisolated public func draggable<T>(_ payload: @autoclosure @escaping () -> T) -> some View where T: Transferable {
        modifier(_FinchDraggable(item: { _finchProvider(payload()) }))
    }

    @available(macOS 13.0, *)
    nonisolated public func draggable<V, T>(_ payload: @autoclosure @escaping () -> T, @ViewBuilder preview: () -> V) -> some View
        where V: View, T: Transferable {
        modifier(_FinchDraggable(item: { _finchProvider(payload()) }, preview: AnyView(preview())))
    }
}

@available(macOS 15.0, *)
extension View {
    /// An item of the drag container around, by its id.
    nonisolated public func draggable<ItemID>(containerItemID: ItemID, containerNamespace: Namespace.ID? = nil) -> some View
        where ItemID: Hashable, ItemID: Sendable {
        modifier(_FinchDraggable(item: { nil }, id: { containerItemID }, namespace: containerNamespace))
    }

    nonisolated public func draggable<Item>(_ itemType: Item.Type = Item.self, item: @autoclosure @escaping () -> Item?,
                                            containerNamespace: Namespace.ID? = nil) -> some View
        where Item: Transferable, Item: Identifiable, Item.ID: Sendable {
        modifier(_FinchDraggable(item: { item().map(_finchProvider) }, id: { item()?.id }, namespace: containerNamespace))
    }

    nonisolated public func draggable<Item>(_ itemType: Item.Type = Item.self, containerNamespace: Namespace.ID? = nil,
                                            _ item: @escaping () -> Item?) -> some View
        where Item: Transferable, Item: Identifiable, Item.ID: Sendable {
        modifier(_FinchDraggable(item: { item().map(_finchProvider) }, id: { item()?.id }, namespace: containerNamespace))
    }

    nonisolated public func draggable<Item, ItemID>(_ itemType: Item.Type = Item.self, id: KeyPath<Item, ItemID>,
                                                    item: @autoclosure @escaping () -> Item?, containerNamespace: Namespace.ID? = nil) -> some View
        where Item: Transferable, ItemID: Hashable, ItemID: Sendable {
        modifier(_FinchDraggable(item: { item().map(_finchProvider) }, id: { item()?[keyPath: id] }, namespace: containerNamespace))
    }

    nonisolated public func draggable<Item, ItemID>(_ itemType: Item.Type = Item.self, id: KeyPath<Item, ItemID>,
                                                    containerNamespace: Namespace.ID? = nil, _ payload: @escaping () -> Item?) -> some View
        where Item: Transferable, ItemID: Hashable, ItemID: Sendable {
        modifier(_FinchDraggable(item: { payload().map(_finchProvider) }, id: { payload()?[keyPath: id] }, namespace: containerNamespace))
    }

    nonisolated private func _finchDragContainer<ID: Hashable>(_ namespace: Namespace.ID?,
                                                               _ payload: @escaping ([ID]) -> [NSItemProvider]) -> some View {
        transformEnvironment(\._finchDrag) { options in
            options.containers[namespace] = { ids in
                let mine = ids.compactMap { $0.base as? ID }
                return mine.isEmpty ? nil : payload(mine)
            }
        }
    }

    nonisolated public func dragContainer<Item, Data>(for itemType: Item.Type = Item.self, in namespace: Namespace.ID? = nil,
                                                      _ payload: @escaping (_ draggedItemIDs: Array<Item.ID>) -> Data) -> some View
        where Item: Transferable, Item: Identifiable, Item == Data.Element, Data: Collection, Item.ID: Sendable {
        _finchDragContainer(namespace) { (ids: [Item.ID]) in _finchProviders(Array(payload(ids))) }
    }

    @_disfavoredOverload
    nonisolated public func dragContainer<Item, Data>(for itemType: Item.Type = Item.self, in namespace: Namespace.ID? = nil,
                                                      _ payload: @escaping (_ draggedItemID: Item.ID) -> Data) -> some View
        where Item: Transferable, Item: Identifiable, Item == Data.Element, Data: Collection, Item.ID: Sendable {
        _finchDragContainer(namespace) { (ids: [Item.ID]) in ids.flatMap { _finchProviders(Array(payload($0))) } }
    }

    nonisolated public func dragContainer<ItemID, Item, Data>(for itemType: Item.Type = Item.self, itemID: KeyPath<Item, ItemID>,
                                                              in namespace: Namespace.ID? = nil,
                                                              _ payload: @escaping (_ draggedItemIDs: Array<ItemID>) -> Data) -> some View
        where ItemID: Hashable, ItemID: Sendable, Item: Transferable, Item == Data.Element, Data: Collection {
        _finchDragContainer(namespace) { (ids: [ItemID]) in _finchProviders(Array(payload(ids))) }
    }

    @_disfavoredOverload
    nonisolated public func dragContainer<ItemID, Item, Data>(for itemType: Item.Type = Item.self, itemID: KeyPath<Item, ItemID>,
                                                              in namespace: Namespace.ID? = nil,
                                                              _ payload: @escaping (_ draggedItemID: ItemID) -> Data) -> some View
        where ItemID: Hashable, ItemID: Sendable, Item: Transferable, Item == Data.Element, Data: Collection {
        _finchDragContainer(namespace) { (ids: [ItemID]) in ids.flatMap { _finchProviders(Array(payload($0))) } }
    }

    nonisolated public func dragContainerSelection<ItemID>(_ selection: @autoclosure @escaping () -> Array<ItemID>,
                                                           containerNamespace: Namespace.ID? = nil) -> some View
        where ItemID: Hashable, ItemID: Sendable {
        transformEnvironment(\._finchDrag) { $0.selections[containerNamespace] = { selection().map { AnyHashable($0) } } }
    }

    nonisolated public func dragConfiguration(_ configuration: DragConfiguration) -> some View {
        transformEnvironment(\._finchDrag) { $0.configuration = configuration }
    }

    nonisolated public func dragPreviewsFormation(_ formation: DragDropPreviewsFormation) -> some View {
        transformEnvironment(\._finchDrag) { $0.formation = formation }
    }

    nonisolated public func onDragSessionUpdated(_ onUpdate: @escaping (DragSession) -> Void) -> some View {
        transformEnvironment(\._finchDrag) { $0.sessionUpdated = onUpdate }
    }

    nonisolated public func dropPreviewsFormation(_ formation: DragDropPreviewsFormation) -> some View {
        transformEnvironment(\._finchDrag) { $0.dropFormation = formation }
    }

    nonisolated public func dropConfiguration(_ configuration: @escaping (DropSession) -> DropConfiguration) -> some View {
        transformEnvironment(\._finchDrag) { $0.dropConfiguration = configuration }
    }

    nonisolated public func onDropSessionUpdated(_ onUpdate: @escaping (DropSession) -> Void) -> some View {
        transformEnvironment(\._finchDrag) { $0.dropUpdated = onUpdate }
    }
}

// MARK: - Destinations of transferable values

/// A drop delegate that makes values of what is dropped.
private struct _FinchValuesDropDelegate<T: Transferable>: DropDelegate {
    var options: _FinchDragOptions
    var isTargeted: (Bool) -> Void = { _ in }
    var action: ([T], DropSession) -> Bool

    private func session(_ info: DropInfo, _ phase: DropSession.Phase) -> DropSession {
        let providers = info.itemProviders(for: _finchImportedTypes(T.self)), local = _FinchDragSource.current
        let suggested = local?.options.configuration
        var operations: DropOperation.Set = [.copy]
        if suggested?.operationsWithinApp.allowMove == true { operations.insert(.move) }
        return DropSession(_id: .init(number: info.pasteboard.changeCount), _phase: phase, localSession: local.map { .init(itemIDs: $0.itemIDs) },
                           itemsCount: providers.count, suggestedOperations: operations, size: .zero, location: info.location)
    }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: _finchImportedTypes(T.self)) }

    func dropEntered(info: DropInfo) {
        isTargeted(true)
        options.dropUpdated?(session(info, .entering))
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let session = session(info, .active)
        options.dropUpdated?(session)
        return options.dropConfiguration.map { DropProposal(operation: $0(session).operation) }
    }

    func dropExited(info: DropInfo) {
        isTargeted(false)
        options.dropUpdated?(session(info, .exiting))
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted(false)
        let operation = options.dropConfiguration?(session(info, .active)).operation ?? .copy
        let ended = session(info, .ended(operation)), completed = session(info, .dataTransferCompleted)
        options.dropUpdated?(ended)
        _finchLoad(T.self, from: info.itemProviders(for: _finchImportedTypes(T.self))) { values in
            if !values.isEmpty { _ = action(values, ended) }
            options.dropUpdated?(completed)
        }
        return true
    }
}

private struct _FinchValuesDropTarget<T: Transferable>: ViewModifier {
    var isEnabled = true
    var isTargeted: (Bool) -> Void = { _ in }
    var action: ([T], DropSession) -> Bool
    @Environment(\._finchDrag) private var options

    func body(content: Content) -> some View {
        content.onDrop(of: isEnabled ? _finchImportedTypes(T.self) : [],
                       delegate: _FinchValuesDropDelegate<T>(options: options, isTargeted: isTargeted, action: action))
    }
}

@available(macOS 13.0, *)
extension View {
    @_disfavoredOverload
    nonisolated public func dropDestination<T>(for payloadType: T.Type = T.self, action: @escaping (_ items: [T], _ location: CGPoint) -> Bool,
                                               isTargeted: @escaping (Bool) -> Void = { _ in }) -> some View where T: Transferable {
        modifier(_FinchValuesDropTarget<T>(isTargeted: isTargeted, action: { action($0, $1.location) }))
    }

    @available(macOS 15.0, *)
    nonisolated public func dropDestination<T>(for type: T.Type = T.self, isEnabled: Bool = true,
                                               action: @escaping (_ items: [T], _ session: DropSession) -> Void) -> some View where T: Transferable {
        modifier(_FinchValuesDropTarget<T>(isEnabled: isEnabled, action: {
            action($0, $1)
            return true
        }))
    }
}

// MARK: - Dropping into a collection, and moving in it

@available(OpenSwiftUI_v1_0, *)
@usableFromInline
struct OnMoveTraitKey: _ViewTraitKey {
    @inlinable
    static var defaultValue: Optional<(IndexSet, Int) -> Void> { nil }
    @usableFromInline
    typealias Value = Optional<(IndexSet, Int) -> Void>
}

@available(*, unavailable) extension OnMoveTraitKey: Sendable {}

struct _FinchInsertion {
    var types: [UTType]
    var action: (Int, [NSItemProvider]) -> Void
}

struct _FinchOnInsertTraitKey: _ViewTraitKey {
    static var defaultValue: _FinchInsertion? { nil }
}

@usableFromInline
struct IsMoveDisabledTraitKey: _ViewTraitKey {
    @inlinable
    static var defaultValue: Bool { false }
    @usableFromInline
    typealias Value = Bool
}

@available(*, unavailable) extension IsMoveDisabledTraitKey: Sendable {}

@usableFromInline
struct IsDeleteDisabledTraitKey: _ViewTraitKey {
    @inlinable
    static var defaultValue: Bool { false }
    @usableFromInline
    typealias Value = Bool
}

@available(*, unavailable) extension IsDeleteDisabledTraitKey: Sendable {}

@usableFromInline
struct ItemProviderTraitKey: _ViewTraitKey {
    @usableFromInline
    typealias Value = Optional<() -> NSItemProvider?>
    @inlinable
    static var defaultValue: ItemProviderTraitKey.Value { nil }
}

@available(*, unavailable) extension ItemProviderTraitKey: Sendable {}

@available(OpenSwiftUI_v1_0, *)
extension DynamicViewContent {
    @inlinable
    nonisolated public func onMove(perform action: Optional<(IndexSet, Int) -> Void>) -> some DynamicViewContent {
        modifier(_TraitWritingModifier<OnMoveTraitKey>(value: action))
    }

    nonisolated public func onInsert(of supportedContentTypes: [UTType],
                                     perform action: @escaping (Int, [NSItemProvider]) -> Void) -> some DynamicViewContent {
        modifier(_TraitWritingModifier<_FinchOnInsertTraitKey>(value: _FinchInsertion(types: supportedContentTypes, action: action)))
    }

    public func onInsert(of acceptedTypeIdentifiers: [String], perform action: @escaping (Int, [NSItemProvider]) -> Void) -> some DynamicViewContent {
        onInsert(of: acceptedTypeIdentifiers.compactMap { UTType($0) }, perform: action)
    }

    @available(macOS 13.0, *)
    nonisolated public func dropDestination<T>(for payloadType: T.Type = T.self,
                                               action: @escaping ([T], Int) -> Void) -> some DynamicViewContent where T: Transferable {
        onInsert(of: _finchImportedTypes(T.self)) { index, providers in
            _finchLoad(T.self, from: providers) { if !$0.isEmpty { action($0, index) } }
        }
    }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func moveDisabled(_ isDisabled: Bool) -> some View {
        _trait(IsMoveDisabledTraitKey.self, isDisabled)
    }

    @inlinable
    nonisolated public func deleteDisabled(_ isDisabled: Bool) -> some View {
        _trait(IsDeleteDisabledTraitKey.self, isDisabled)
    }

    @inlinable
    nonisolated public func itemProvider(_ action: Optional<() -> NSItemProvider?>) -> some View {
        _trait(ItemProviderTraitKey.self, action)
    }
}
