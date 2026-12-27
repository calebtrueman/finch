// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Anchor preferences, and views made from a preference's value: overlays and backgrounds that
// read what the content under them wrote, and _delay (the value handed to a view that is laid
// out with the views that write it).

import OpenAttributeGraphShims
public import OpenCoreGraphicsShims

// MARK: - Anchor preferences

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _AnchorWritingModifier<AnchorValue, Key>: ViewModifier, MultiViewModifier, PrimitiveViewModifier
    where Key: PreferenceKey {
    public var anchor: Anchor<AnchorValue>.Source
    public var transform: (Anchor<AnchorValue>) -> Key.Value

    @inlinable
    public init(anchor: Anchor<AnchorValue>.Source, transform: @escaping (Anchor<AnchorValue>) -> Key.Value) {
        self.anchor = anchor
        self.transform = transform
    }

    nonisolated public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        var childInputs = inputs
        childInputs.preferences.remove(Key.self)
        var outputs = body(_Graph(), childInputs)
        outputs.preferences.makePreferenceWriter(
            inputs: inputs.preferences,
            key: Key.self,
            value: Attribute(AnchorWriter(
                modifier: modifier.value, position: inputs.animatedPosition(), size: inputs.animatedCGSize(),
                transform: inputs.transform)))
        return outputs
    }

    private struct AnchorWriter: Rule {
        @Attribute var modifier: _AnchorWritingModifier
        @Attribute var position: ViewOrigin
        @Attribute var size: CGSize
        @Attribute var transform: ViewTransform

        var value: Key.Value {
            let geometry = AnchorGeometry(position: $position, size: $size, transform: $transform)
            return modifier.transform(modifier.anchor.prepare(geometry: geometry))
        }
    }

    public typealias Body = Never
}

@available(*, unavailable) extension _AnchorWritingModifier: Sendable {}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _AnchorTransformModifier<AnchorValue, Key>: ViewModifier, MultiViewModifier, PrimitiveViewModifier
    where Key: PreferenceKey {
    public var anchor: Anchor<AnchorValue>.Source
    public var transform: (inout Key.Value, Anchor<AnchorValue>) -> Void

    @inlinable
    public init(anchor: Anchor<AnchorValue>.Source, transform: @escaping (inout Key.Value, Anchor<AnchorValue>) -> Void) {
        self.anchor = anchor
        self.transform = transform
    }

    nonisolated public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        var outputs = body(_Graph(), inputs)
        outputs.preferences.makePreferenceTransformer(
            inputs: inputs.preferences,
            key: Key.self,
            transform: Attribute(AnchorTransform(
                modifier: modifier.value, position: inputs.animatedPosition(), size: inputs.animatedCGSize(),
                transform: inputs.transform)))
        return outputs
    }

    private struct AnchorTransform: Rule {
        @Attribute var modifier: _AnchorTransformModifier
        @Attribute var position: ViewOrigin
        @Attribute var size: CGSize
        @Attribute var transform: ViewTransform

        var value: (inout Key.Value) -> Void {
            let geometry = AnchorGeometry(position: $position, size: $size, transform: $transform)
            let anchor = modifier.anchor.prepare(geometry: geometry)
            let change = modifier.transform
            return { change(&$0, anchor) }
        }
    }

    public typealias Body = Never
}

@available(*, unavailable) extension _AnchorTransformModifier: Sendable {}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func anchorPreference<A, K>(key _: K.Type = K.self, value: Anchor<A>.Source,
                                                   transform: @escaping (Anchor<A>) -> K.Value) -> some View
        where K: PreferenceKey {
        return modifier(_AnchorWritingModifier<A, K>(anchor: value, transform: transform))
    }

    @inlinable
    nonisolated public func transformAnchorPreference<A, K>(key _: K.Type = K.self, value: Anchor<A>.Source,
                                                            transform: @escaping (inout K.Value, Anchor<A>) -> Void) -> some View
        where K: PreferenceKey {
        return modifier(_AnchorTransformModifier<A, K>(anchor: value, transform: transform))
    }
}

// MARK: - Views from preference values

/// The secondary view of a value the content writes: the content asked for the preference,
/// whether or not anything outside reads it.
private func _finchMakePreferenceLayer<Key: PreferenceKey, Layer: View>(
    key: Key.Type, transform: Attribute<(Key.Value) -> Layer>, alignment: Attribute<Alignment>, inputs: _ViewInputs,
    body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs, behind: Bool
) -> _ViewOutputs {
    let layer = Attribute(_FinchPreferenceLayer<Key, Layer>(transform: transform, value: .init()))
    let wanted = inputs.preferences.contains(Key.self)
    return makeSecondaryLayerView(
        secondaryLayer: layer,
        alignment: alignment,
        inputs: inputs,
        body: { graph, childInputs in
            var childInputs = childInputs
            childInputs.preferences.add(Key.self)
            var outputs = body(graph, childInputs)
            if let value = outputs.preferences[Key.self] {
                layer.mutateBody(as: _FinchPreferenceLayer<Key, Layer>.self, invalidating: true) { $0.$written = value }
            }
            if !wanted { outputs.preferences[Key.self] = nil }
            return outputs
        },
        flipOrder: behind)
}

private struct _FinchPreferenceLayer<Key: PreferenceKey, Layer: View>: Rule {
    @Attribute var transform: (Key.Value) -> Layer
    @OptionalAttribute var written: Key.Value?

    init(transform: Attribute<(Key.Value) -> Layer>, value: OptionalAttribute<Key.Value>) {
        _transform = transform
        _written = value
    }

    var value: Layer { transform(written ?? Key.defaultValue) }
}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _OverlayPreferenceModifier<Key, Overlay> where Key: PreferenceKey, Overlay: View {
    public var transform: (Key.Value) -> Overlay
    public var alignment: Alignment

    @inlinable
    public init(alignment: Alignment, @ViewBuilder transform: @escaping (Key.Value) -> Overlay) {
        self.transform = transform
        self.alignment = alignment
    }

    nonisolated public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        _finchMakePreferenceLayer(key: Key.self, transform: modifier.value[offset: { .of(&$0.transform) }],
                                  alignment: modifier.value[offset: { .of(&$0.alignment) }], inputs: inputs, body: body, behind: false)
    }

    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension _OverlayPreferenceModifier: ViewModifier, MultiViewModifier, PrimitiveViewModifier {}

@available(*, unavailable) extension _OverlayPreferenceModifier: Sendable {}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _BackgroundPreferenceModifier<Key, Overlay> where Key: PreferenceKey, Overlay: View {
    public var transform: (Key.Value) -> Overlay
    public var alignment: Alignment

    @inlinable
    public init(alignment: Alignment, @ViewBuilder transform: @escaping (Key.Value) -> Overlay) {
        self.transform = transform
        self.alignment = alignment
    }

    nonisolated public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        _finchMakePreferenceLayer(key: Key.self, transform: modifier.value[offset: { .of(&$0.transform) }],
                                  alignment: modifier.value[offset: { .of(&$0.alignment) }], inputs: inputs, body: body, behind: true)
    }

    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension _BackgroundPreferenceModifier: ViewModifier, MultiViewModifier, PrimitiveViewModifier {}

@available(*, unavailable) extension _BackgroundPreferenceModifier: Sendable {}

@available(OpenSwiftUI_v1_0, *)
public struct _PreferenceValue<Key> where Key: PreferenceKey {
    var attribute: WeakAttribute<Key.Value>
}

@available(*, unavailable) extension _PreferenceValue: Sendable {}

@available(OpenSwiftUI_v1_0, *)
extension _PreferenceValue {
    @inlinable
    public func _force<T>(_ transform: @escaping (Key.Value) -> T) -> _PreferenceReadingView<Key, T> where T: View {
        return _PreferenceReadingView(value: self, transform: transform)
    }
}

/// A view whose content is given the value of a preference that the content itself writes.
@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _DelayedPreferenceView<Key, Content>: View, UnaryView, PrimitiveView where Key: PreferenceKey, Content: View {
    public var transform: (_PreferenceValue<Key>) -> Content

    @inlinable
    public init(transform: @escaping (_PreferenceValue<Key>) -> Content) {
        self.transform = transform
    }

    nonisolated public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let wanted = inputs.preferences.contains(Key.self)
        // the value, which the content's own outputs provide once they're made
        let value = Attribute(DelayedValue(source: .init()))
        let content = Attribute(DelayedContent(view: view.value, preference: value))
        var childInputs = inputs
        childInputs.preferences.add(Key.self)
        var outputs = Content.makeDebuggableView(view: _GraphValue(content), inputs: childInputs)
        if let source = outputs.preferences[Key.self] {
            value.mutateBody(as: DelayedValue.self, invalidating: true) { $0.$source = source }
        }
        if !wanted { outputs.preferences[Key.self] = nil }
        return outputs
    }

    private struct DelayedValue: Rule {
        @OptionalAttribute var source: Key.Value?
        var value: Key.Value { source ?? Key.defaultValue }
    }

    private struct DelayedContent: Rule {
        @Attribute var view: _DelayedPreferenceView
        // held, not read: reading it here would make the content depend on itself
        let preference: Attribute<Key.Value>
        var value: Content { view.transform(_PreferenceValue(attribute: WeakAttribute(preference))) }
    }

    public typealias Body = Never
}

@available(*, unavailable) extension _DelayedPreferenceView: Sendable {}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _PreferenceReadingView<Key, Content>: View, UnaryView, PrimitiveView where Key: PreferenceKey, Content: View {
    public var value: _PreferenceValue<Key>
    public var transform: (Key.Value) -> Content

    @inlinable
    public init(value: _PreferenceValue<Key>, transform: @escaping (Key.Value) -> Content) {
        self.value = value
        self.transform = transform
    }

    nonisolated public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        // what this view shows can't add to the value it shows
        var childInputs = inputs
        childInputs.preferences.remove(Key.self)
        return Content.makeDebuggableView(view: _GraphValue(Attribute(Reading(view: view.value))), inputs: childInputs)
    }

    private struct Reading: Rule {
        @Attribute var view: _PreferenceReadingView
        var value: Content { view.transform(view.value.attribute.wrappedValue ?? Key.defaultValue) }
    }

    public typealias Body = Never
}

@available(*, unavailable) extension _PreferenceReadingView: Sendable {}

@available(OpenSwiftUI_v1_0, *)
extension PreferenceKey {
    @inlinable
    public static func _delay<T>(_ transform: @escaping (_PreferenceValue<Self>) -> T) -> some View where T: View {
        return _DelayedPreferenceView(transform: transform)
    }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @available(OpenSwiftUI_v4_0, *)
    @inlinable
    nonisolated public func overlayPreferenceValue<K, V>(_ key: K.Type, alignment: Alignment = .center,
                                                         @ViewBuilder _ transform: @escaping (K.Value) -> V) -> some View
        where K: PreferenceKey, V: View {
        return modifier(_OverlayPreferenceModifier<K, V>(alignment: alignment, transform: transform))
    }

    @available(OpenSwiftUI_v4_0, *)
    @inlinable
    nonisolated public func backgroundPreferenceValue<K, V>(_ key: K.Type, alignment: Alignment = .center,
                                                            @ViewBuilder _ transform: @escaping (K.Value) -> V) -> some View
        where K: PreferenceKey, V: View {
        return modifier(_BackgroundPreferenceModifier<K, V>(alignment: alignment, transform: transform))
    }

    @inlinable
    @_disfavoredOverload
    nonisolated public func overlayPreferenceValue<Key, T>(_ key: Key.Type = Key.self,
                                                           @ViewBuilder _ transform: @escaping (Key.Value) -> T) -> some View
        where Key: PreferenceKey, T: View {
        return Key._delay { self.overlay($0._force(transform)) }
    }

    @inlinable
    @_disfavoredOverload
    nonisolated public func backgroundPreferenceValue<Key, T>(_ key: Key.Type = Key.self,
                                                              @ViewBuilder _ transform: @escaping (Key.Value) -> T) -> some View
        where Key: PreferenceKey, T: View {
        return Key._delay { self.background($0._force(transform)) }
    }
}
