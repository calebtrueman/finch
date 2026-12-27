// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The modifier older apps' inlined `_onBindingChange` makes: an action for a binding's new values.

package import OpenAttributeGraphShims

@available(OpenSwiftUI_v2_0, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
@frozen
public struct _BindingActionModifier<Value>: ViewModifier, PrimitiveViewModifier where Value: Equatable {
    public var binding: Binding<Value>
    public var action: (Value) -> Void

    @inlinable
    public init(binding: Binding<Value>, action: @escaping (Value) -> Void) {
        (self.binding, self.action) = (binding, action)
    }

    nonisolated public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        let change = Attribute(Change(modifier: modifier.value))
        return _ValueActionModifier<Value>._makeView(modifier: _GraphValue(change), inputs: inputs, body: body)
    }

    nonisolated public static func _makeViewList(modifier: _GraphValue<Self>, inputs: _ViewListInputs,
                                                 body: @escaping (_Graph, _ViewListInputs) -> _ViewListOutputs) -> _ViewListOutputs {
        let change = Attribute(Change(modifier: modifier.value))
        return _ValueActionModifier<Value>._makeViewList(modifier: _GraphValue(change), inputs: inputs, body: body)
    }

    private struct Change: Rule {
        @Attribute var modifier: _BindingActionModifier
        var value: _ValueActionModifier<Value> { .init(value: modifier.binding.wrappedValue, action: modifier.action) }
    }
}

@available(*, unavailable)
extension _BindingActionModifier: Sendable {}

@available(macOS 11.0, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension View {
    @inlinable
    @MainActor
    @preconcurrency
    public func _onBindingChange<Value>(_ binding: Binding<Value>, perform action: @escaping (Value) -> Void) -> some View
        where Value: Equatable {
        modifier(_BindingActionModifier(binding: binding, action: action))
    }
}
