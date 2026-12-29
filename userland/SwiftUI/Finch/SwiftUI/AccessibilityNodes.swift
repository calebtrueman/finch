// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The accessibility tree of a hosting view. Upstream collects the nodes of a view tree; here
// the views that say something (text, images, controls) attach what they say, and AppKit
// gets the nodes as the hosting view's accessibility children, with roles, labels and
// actions as Apple's have. The nodes are made only once something asks for them, as an
// assistive app does: until then the modifiers pass their content on.

import AppKit
import Accessibility
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly) @_spi(Private) import SwiftUICore

/// Asks the root view for its nodes, and has text and images say what they are.
struct _FinchAccessibilityFeature: ViewGraphFeature {
    @WeakAttribute var nodes: AccessibilityNodeList?

    mutating func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
        inputs.preferences.requiresAccessibilityNodes = true
        inputs.needsAccessibilityGeometry = true
        inputs.textAccessibilityProvider = _FinchTextAccessibility.self
        inputs.imageAccessibilityProvider = _FinchImageAccessibility.self
        inputs.opacityAccessibilityProvider = _FinchOpacityAccessibility.self
    }

    mutating func modifyViewOutputs(outputs: inout _ViewOutputs, inputs: _ViewInputs, graph: ViewGraph) {
        _nodes = WeakAttribute(outputs.accessibilityNodes)
    }

    mutating func uninstantiate(graph: ViewGraph) {
        _nodes = WeakAttribute()
    }

    // once asked for, the nodes follow the view, and tell of their changes
    mutating func update(graph: ViewGraph) {
        if graph.accessibilityEnabled { _ = nodes }
    }
}

private struct _FinchTextAccessibility: TextAccessibilityProvider {
    static func makeView(content: StyledTextContentView, text: Text, resolved: ResolvedStyledText) -> some View {
        var properties = AccessibilityProperties(AccessibilityProperties.TraitsKey.self, .init(adding: .isStaticText))
        properties.labelStorage = AccessibilityLabelStorage(texts: [text])
        return content.modifier(AccessibilityAttachmentModifier(properties))
    }
}

private struct _FinchImageAccessibility: ImageAccessibilityProvider {
    static func makeView(image: Image, resolved: Image.Resolved) -> some View {
        var properties = AccessibilityProperties()
        if resolved.decorative {
            properties.visibility = .init(adding: .hidden)
        } else {
            properties.traits = .init(adding: .isImage)
            if let label = resolved.label {
                properties.labelStorage = AccessibilityLabelStorage(texts: [label.text], placement: .optional)
                if case let .systemSymbol(name) = label {
                    properties.identifierStorage = AccessibilityIdentifierStorage(name)
                }
            }
        }
        return resolved.modifier(AccessibilityAttachmentModifier(properties))
    }
}

/// A view that can't be seen isn't there for assistive apps either.
private struct _FinchOpacityAccessibility: OpacityAccessibilityProvider {
    static func makeOpacity(effect: @autoclosure () -> Attribute<_OpacityEffect>, inputs: _ViewInputs, outputs: inout _ViewOutputs) {
        guard inputs.preferences.requiresAccessibilityNodes, let nodes = outputs.accessibilityNodes else { return }
        outputs.accessibilityNodes = Attribute(Filter(effect: effect(), nodes: nodes))
    }

    private struct Filter: Rule {
        @Attribute var effect: _OpacityEffect
        @Attribute var nodes: AccessibilityNodeList

        var value: AccessibilityNodeList {
            effect.opacity > 0 ? nodes : AccessibilityNodeList(nodes: [], version: nodes.version)
        }
    }
}

// MARK: - What controls say

extension View {
    /// The control as one element: its children's label, with these properties over them.
    nonisolated func _finchAccessibilityControl(_ configure: (inout AccessibilityProperties) -> Void) -> some View {
        var properties = AccessibilityProperties()
        properties[AccessibilityProperties._FinchControlKey.self] = true
        configure(&properties)
        return modifier(AccessibilityAttachmentModifier(
            storage: MutableBox(AccessibilityAttachment(properties: properties)), behavior: .combine))
    }

    /// A container of its children's elements, with a role.
    nonisolated func _finchAccessibilityContainer(_ role: NSAccessibility.Role) -> some View {
        var properties = AccessibilityProperties()
        properties.role = role
        return modifier(AccessibilityAttachmentModifier(
            storage: MutableBox(AccessibilityAttachment(properties: properties)), behavior: .contain))
    }

    nonisolated func _finchAccessibilityButton(role trait: AccessibilityTrait = .isButton, action: @escaping () -> Void) -> some View {
        _finchAccessibilityControl {
            $0.traits = .init(adding: AccessibilityTraitSet(trait: trait), removing: AccessibilityTraitSet(trait: .isStaticText))
            $0.actions = [AnyAccessibilityAction(action: AccessibilityVoidAction(kind: .default), label: nil, image: nil,
                                                 handler: { _ in action(); return .success }, bridged: false)]
        }
        .accessibilityCaptureViewResponders()
    }
}

// MARK: - Actions with a value

@available(OpenSwiftUI_v1_0, *)
public enum AccessibilityAdjustmentDirection: Sendable {
    case increment
    case decrement
}

@available(macOS 13.0, *)
public struct AccessibilityZoomGestureAction {
    @frozen
    public enum Direction {
        case zoomIn
        case zoomOut
    }

    public let direction: Direction
    public let location: UnitPoint
    public let point: CGPoint
}

@available(*, unavailable)
extension AccessibilityZoomGestureAction: Sendable {}

struct _FinchAdjustableAction: AccessibilityAction {
    typealias Value = AccessibilityAdjustmentDirection
    func impliedRole(for traits: AccessibilityTraitStorage) -> AccessibilityRole? { nil }
}

struct _FinchScrollAction: AccessibilityAction {
    typealias Value = Edge
    func impliedRole(for traits: AccessibilityTraitStorage) -> AccessibilityRole? { nil }
}

@available(macOS 13.0, *)
struct _FinchZoomAction: AccessibilityAction {
    typealias Value = AccessibilityZoomGestureAction
    func impliedRole(for traits: AccessibilityTraitStorage) -> AccessibilityRole? { nil }
}

// MARK: - Relations between elements

/// An element's part in a labelled pair or a linked group, or its id for rotors.
struct _FinchAccessibilityRelation: Hashable {
    enum Kind: Hashable { case label, content, linked, rotorEntry }
    var kind: Kind
    var id: AnyHashable
    var namespace: Namespace.ID
}

extension AccessibilityProperties {
    struct _FinchRelationsKey: AccessibilityPropertiesKey {
        static let defaultValue: [_FinchAccessibilityRelation] = []
    }

    var _finchRelations: [_FinchAccessibilityRelation] {
        get { self[_FinchRelationsKey.self] }
        set { self[_FinchRelationsKey.self] = newValue }
    }

    /// What a control says, over what is in it.
    struct _FinchControlKey: AccessibilityPropertiesKey {
        static let defaultValue = false
    }

    struct _FinchScrollStatusKey: AccessibilityOptionalPropertiesKey {
        static let valueType = Text.self
    }

    struct _FinchSelectionIdentifierKey: AccessibilityOptionalPropertiesKey {
        static let valueType = AnyHashable.self
    }
}

// MARK: - Notifications

private var layoutChangePending = false

extension AccessibilityNode {
    /// Tells assistive apps the elements changed, once for all of an update's changes.
    func _finchScheduleLayoutChanged() {
        guard let host = viewRendererHost as? NSView, !layoutChangePending else { return }
        layoutChangePending = true
        DispatchQueue.main.async { [weak host] in
            layoutChangePending = false
            guard let host else { return }
            NSAccessibility.post(element: host, notification: .layoutChanged)
        }
    }
}

// MARK: - The nodes as AppKit's elements

extension AccessibilityNode {
    /// The elements to show: elements and containers that are elements, and the children of
    /// what is neither.
    static func _finchElements(_ nodes: [AccessibilityNode]) -> [AccessibilityNode] {
        nodes.flatMap { node -> [AccessibilityNode] in
            switch node.impliedVisibility(consideringParent: false, with: nil) {
            case .hidden: []
            case .element, .containerElement: [node]
            case .container: _finchElements(node.children)
            }
        }
    }

    var _finchHost: NSView? { viewRendererHost as? NSView }

    var _finchRoot: AccessibilityNode {
        var node = self
        while let parent = node.parent { node = parent }
        return node
    }

    /// Every element of the hosting view, this one's own included.
    var _finchAllElements: [AccessibilityNode] {
        func all(_ nodes: [AccessibilityNode]) -> [AccessibilityNode] {
            nodes.flatMap { [$0] + all(Self._finchElements($0.children)) }
        }
        let roots = MainActor.assumeIsolated { (_finchHost as? any _FinchAccessibilityHost)?._finchAccessibilityNodes } ?? [_finchRoot]
        return all(Self._finchElements(roots))
    }

    private func trait(_ trait: AccessibilityTrait) -> Bool {
        properties.traits[trait, default: false]
    }

    private var isContainer: Bool {
        impliedVisibility(consideringParent: false, with: nil) == .containerElement
    }

    private var isPlainText: Bool {
        accessibilityRole() == NSAccessibility.Role.staticText.rawValue
    }

    /// In the hosting view, top left origin.
    var _finchFrame: CGRect {
        // a text or a control that represents a view has the view's place, a shape its own
        if accessibilityRole() != NSAccessibility.Role.unknown.rawValue, !isContainer,
           let frame = attachmentsStorage.lazy.compactMap(\.geometry).last(where: \.isRepresentation)?.frame { return frame }
        // the innermost is the content's own, and a control's is its own and not its label's
        let control = attachmentsStorage.lastIndex { $0.attachment.properties[AccessibilityProperties._FinchControlKey.self] } ?? 0
        if let geometry = attachmentsStorage[control...].lazy.compactMap(\.geometry).first(where: { $0.frame != nil }) {
            // what is drawn of a button, without the room around it
            if control > 0 || attachmentsStorage[0].attachment.properties[AccessibilityProperties._FinchControlKey.self],
               let path = geometry.path { return path.boundingRect }
            if let frame = geometry.frame { return frame }
        }
        if let frame = attachmentsStorage.lazy.compactMap(\.geometry?.frame).first { return frame }
        let frames = Self._finchElements(children).map(\._finchFrame)
        return frames.dropFirst().reduce(frames.first ?? .zero) { $0.union($1) }
    }

    @objc func isAccessibilityElement() -> Bool { true }

    @objc func accessibilityRole() -> String {
        if let role = properties.role { return role.rawValue }
        let role: NSAccessibility.Role = if isContainer { .group }
            else if trait(.isToggle) || trait(.isCheckbox) || trait(.isSwitch) { .checkBox }
            else if trait(.isRadioButton) { .radioButton }
            else if trait(.isHeader) { .init(rawValue: "AXHeading") }
            else if trait(.isLink) { .link }
            else if trait(.isButton) { .button }
            else if properties.actions.contains(where: { $0.matches(AccessibilityVoidAction(kind: .default)) }) { .button }
            else if trait(.isImage) { .image }
            else if trait(.isSearchField) { .textField }
            else if trait(.isStaticText) { .staticText }
            else { .unknown }
        return role.rawValue
    }

    @objc func accessibilitySubrole() -> String? {
        if let subrole = properties.subrole { return subrole.rawValue }
        if trait(.isSwitch) { return NSAccessibility.Subrole.switch.rawValue }
        if trait(.isToggle) { return NSAccessibility.Subrole.toggle.rawValue }
        if trait(.isSearchField) { return NSAccessibility.Subrole.searchField.rawValue }
        return nil
    }

    @objc func accessibilityRoleDescription() -> String? {
        if let text = resolvedPlainText(properties.roleDescription) { return text }
        let role = accessibilityRole()
        guard role != NSAccessibility.Role.unknown.rawValue else { return nil }
        return NSAccessibility.Role(rawValue: role).description(with: accessibilitySubrole().map { .init(rawValue: $0) })
    }

    /// Plain text is its element's value, as AppKit's static text; what has a value, or is
    /// something else, has its text as the label.
    @objc func accessibilityLabel() -> String? {
        isPlainText && resolvedPlainTextValue == nil ? nil : resolvedPlainTextLabel
    }

    @objc func accessibilityValue() -> Any? {
        if trait(.isToggle) || trait(.isCheckbox) || trait(.isSwitch) || trait(.isRadioButton) {
            return NSNumber(value: trait(.isSelected) ? 1 : 0)
        }
        if let number = properties.value?.platformNumberValue, properties.value?.description.text.isEmpty != false {
            return number
        }
        if let text = resolvedPlainTextValue { return text }
        return isPlainText ? resolvedPlainTextLabel : nil
    }

    @objc func accessibilityMinValue() -> Any? { properties.value?.platformMinValue }
    @objc func accessibilityMaxValue() -> Any? { properties.value?.platformMaxValue }
    @objc func accessibilityHelp() -> String? { resolvedPlainTexts(properties.hints) }
    @objc func accessibilityIdentifier() -> String { properties.identifierStorage?.value ?? "" }
    @objc func isAccessibilityEnabled() -> Bool { isEnabled }
    @objc func isAccessibilitySelected() -> Bool { trait(.isSelected) }
    @objc func accessibilityUserInputLabels() -> [String] { (properties.inputLabels ?? []).compactMap { resolvedPlainText($0) } }
    @objc func accessibilityCustomContent() -> [AXCustomContent] { properties.customContentList.resolve(in: environment) }
    @objc func accessibilityChartDescriptor() -> AXChartDescriptor? { try? properties.chartDescriptor?.resolve() }
    @objc func accessibilityChildren() -> [Any] { isContainer ? Self._finchElements(children) : [] }
    @objc func accessibilityWindow() -> Any? { _finchHost?.window }
    @objc func accessibilityTopLevelUIElement() -> Any? { _finchHost?.window }

    @objc func accessibilityParent() -> Any? {
        var node = parent
        while let current = node {
            if current.isContainer { return current }
            node = current.parent
        }
        return _finchHost
    }

    private func toScreen(_ rect: CGRect) -> CGRect {
        guard let host = _finchHost, let window = host.window else { return rect }
        return window.convertToScreen(host.convert(rect, to: nil))
    }

    @objc func accessibilityFrame() -> CGRect { toScreen(_finchFrame) }

    /// On the screen, whose y goes up: a point is from the top of the element, a unit point
    /// from its bottom, as Apple's are.
    func _finchPoint(_ location: AccessibilityActivationPoint.Location?) -> CGPoint {
        let frame = accessibilityFrame()
        return switch location {
        case let .point(p): CGPoint(x: frame.minX + p.x, y: frame.maxY - p.y)
        case let .unitPoint(p): CGPoint(x: frame.minX + frame.width * p.x, y: frame.minY + frame.height * p.y)
        default: CGPoint(x: frame.midX, y: frame.midY)
        }
    }

    @objc func accessibilityActivationPoint() -> CGPoint { _finchPoint(properties.activationPoint) }

    @objc func accessibilityLinkedUIElements() -> [Any]? {
        let mine = Set(properties._finchRelations.filter { $0.kind == .linked })
        guard !mine.isEmpty else { return nil }
        return _finchAllElements.filter { $0 !== self && !mine.isDisjoint(with: $0.properties._finchRelations) }
    }

    /// The element of a labelled pair that labels this one, or that this one labels.
    private func partners(_ kind: _FinchAccessibilityRelation.Kind, of own: _FinchAccessibilityRelation.Kind) -> [AccessibilityNode] {
        let wanted = Set(properties._finchRelations.filter { $0.kind == own }.map {
            _FinchAccessibilityRelation(kind: kind, id: $0.id, namespace: $0.namespace)
        })
        return wanted.isEmpty ? [] : _finchAllElements.filter { !wanted.isDisjoint(with: $0.properties._finchRelations) }
    }

    @objc func accessibilityTitleUIElement() -> Any? { partners(.label, of: .content).first }
    @objc func accessibilityServesAsTitleForUIElements() -> [Any]? {
        let served = partners(.content, of: .label)
        return served.isEmpty ? nil : served
    }

    @objc func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        properties.rotorInfo.compactMap { $0.resolve(in: environment, for: self) }
    }

    @objc func accessibilityCustomActions() -> [NSAccessibilityCustomAction] {
        properties.actions.compactMap { action in
            guard let text = action.name, let name = resolvedPlainText(text) else { return nil }
            return NSAccessibilityCustomAction(name: name) { [weak self] in self?.sendAction(named: name) ?? false }
        }
    }

    @objc func accessibilityPerformPress() -> Bool { sendAction(.default) }
    @objc func accessibilityPerformCancel() -> Bool { sendAction(.escape) }
    @objc func accessibilityPerformDelete() -> Bool { sendAction(.delete) }
    @objc func accessibilityPerformShowMenu() -> Bool { sendAction(.showMenu) }
    @objc func accessibilityPerformIncrement() -> Bool { sendAction(_FinchAdjustableAction(), value: .increment) }
    @objc func accessibilityPerformDecrement() -> Bool { sendAction(_FinchAdjustableAction(), value: .decrement) }

    private var scrollActions: [(name: String, edge: Edge)] {
        guard properties.actions.contains(where: { $0.matches(_FinchScrollAction()) }) else { return [] }
        return [("AXScrollUpByPage", .top), ("AXScrollDownByPage", .bottom),
                ("AXScrollLeftByPage", .trailing), ("AXScrollRightByPage", .leading)]
    }

    override func accessibilityActionNames() -> [NSAccessibility.Action] {
        scrollActions.map { NSAccessibility.Action(rawValue: $0.name) }
    }

    override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        if let scroll = scrollActions.first(where: { $0.name == action.rawValue }) {
            _ = sendAction(_FinchScrollAction(), value: scroll.edge)
        } else if action == .press {
            _ = accessibilityPerformPress()
        } else if action == .increment {
            _ = accessibilityPerformIncrement()
        } else if action == .decrement {
            _ = accessibilityPerformDecrement()
        }
    }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        for child in accessibilityChildren().compactMap({ $0 as? AccessibilityNode }).reversed() where child.accessibilityFrame().contains(point) {
            return child.accessibilityHitTest(point)
        }
        return self
    }
}

// MARK: - The hosting view

@MainActor
protocol _FinchAccessibilityHost {
    var _finchAccessibilityNodes: [AccessibilityNode] { get }
}

extension NSHostingView: _FinchAccessibilityHost {
    var _finchAccessibilityNodes: [AccessibilityNode] {
        if !viewGraph.accessibilityEnabled {
            viewGraph.accessibilityEnabled = true
            invalidateProperties(.environment)
        }
        render(targetTimestamp: nil)
        return Update.locked { viewGraph[_FinchAccessibilityFeature.self]?.pointee.nodes?.nodes ?? [] }
    }

    /// The nodes' elements, then the views this one hosts that no element speaks for.
    var _finchAccessibilityElements: [Any] {
        let nodes = AccessibilityNode._finchElements(_finchAccessibilityNodes)
        func leaves(_ nodes: [AccessibilityNode]) -> [CGRect] {
            nodes.flatMap { node in
                let children = node.accessibilityChildren().compactMap { $0 as? AccessibilityNode }
                return children.isEmpty ? [node._finchFrame] : leaves(children)
            }
        }
        // a control's own view, or one drawn within an element, is spoken for
        let covered = leaves(nodes)
        let hosted = hostedViews(in: self).filter { view in
            let frame = convert(view.bounds, from: view)
            return !covered.contains {
                let common = $0.intersection(frame)
                return !common.isNull && common.width * common.height * 2 >= frame.width * frame.height
            }
        }
        return nodes + NSAccessibility.unignoredChildren(from: hosted)
    }

    private func hostedViews(in view: NSView) -> [NSView] {
        view.subviews.flatMap { view -> [NSView] in
            guard !view.isHidden else { return [] }
            return view is any AnyPlatformViewHost ? view.subviews.filter { !$0.isHidden } : hostedViews(in: view)
        }
    }
}
