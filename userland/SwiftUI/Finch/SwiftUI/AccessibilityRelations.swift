// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Accessibility modifiers that take a view, or relate elements to each other: labels made of
// views, labelled pairs, linked groups, charts, and where assistive focus starts.

public import Accessibility
import AppKit
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly) @_spi(Private) public import SwiftUICore

/// An element's place in a labelled pair.
@available(macOS 11.0, *)
@frozen
public enum AccessibilityLabeledPairRole {
    case label
    case content
}

@available(macOS 11.0, *)
extension View {
    nonisolated public func accessibilityLabeledPair<ID>(role: AccessibilityLabeledPairRole, id: ID, in namespace: Namespace.ID) -> some View where ID: Hashable {
        accessibility(AccessibilityProperties._FinchRelationsKey.self,
                      [.init(kind: role == .label ? .label : .content, id: AnyHashable(id), namespace: namespace)])
    }

    nonisolated public func accessibilityLinkedGroup<ID>(id: ID, in namespace: Namespace.ID) -> some View where ID: Hashable {
        accessibility(AccessibilityProperties._FinchRelationsKey.self,
                      [.init(kind: .linked, id: AnyHashable(id), namespace: namespace)])
    }
}

@available(macOS 12.0, *)
extension View {
    nonisolated public func accessibilityChartDescriptor<R>(_ representable: R) -> some View where R: AXChartDescriptorRepresentable {
        accessibility(AccessibilityProperties.ChartDescriptorKey.self, RepresentableChartDescriptorStorage(representable))
    }

    /// Assistive focus goes to `value` when the view appears and nothing else has it.
    nonisolated public func accessibilityDefaultFocus<Value>(_ binding: AccessibilityFocusState<Value>.Binding, _ value: Value) -> some View where Value: Hashable {
        onAppear {
            if NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled {
                binding.wrappedValue = value
            }
        }
    }
}

@available(macOS 15.0, *)
extension View {
    /// A label made of the text of `content`'s views, which can have the present label in it.
    nonisolated public func accessibilityLabel<V>(@ViewBuilder content: (_ label: PlaceholderContentView<Self>) -> V) -> some View where V: View {
        modifier(_FinchViewLabel<Self, V>(label: content(PlaceholderContentView<Self>())))
    }
}

/// The view, labelled with `label`; both have the view as their placeholder.
@available(macOS 15.0, *)
private struct _FinchViewLabel<Source, Label: View>: MultiViewModifier, PrimitiveViewModifier {
    var label: Label

    private struct Content: Rule {
        @Attribute var modifier: _FinchViewLabel
        var value: Labelled { Labelled(label: modifier.label) }
    }

    private struct Labelled: View {
        var label: Label
        var body: some View {
            PlaceholderContentView<Source>().accessibilityLabel(.assign) { label }
        }
    }

    nonisolated static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        var inputs = inputs
        inputs.pushModifierBody(PlaceholderContentView<Source>.self, body: body)
        return Labelled.makeDebuggableView(view: _GraphValue(Content(modifier: modifier.value)), inputs: inputs)
    }
}
