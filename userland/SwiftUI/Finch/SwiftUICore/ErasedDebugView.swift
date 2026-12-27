// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The type eraser debug builds wrap views in, so previews can replace them: an AnyView.

@available(OpenSwiftUI_v7_0, *)
public struct DebugReplaceableView: View, PrimitiveView {
    var storage: DebugReplaceableViewStorageBase

    public init<V>(erasing view: V) where V: View {
        self.init(_erasing: view)
    }

    @usableFromInline
    init<V>(_erasing view: V) where V: View {
        storage = (view as? DebugReplaceableView)?.storage ?? DebugReplaceableViewStorageBase(AnyView(view))
    }

    nonisolated public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        AnyView._makeView(view: view[\.storage.view], inputs: inputs)
    }

    nonisolated public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
        AnyView._makeViewList(view: view[\.storage.view], inputs: inputs)
    }

    nonisolated public static func _viewListCount(inputs: _ViewListCountInputs) -> Int? { nil }

    public typealias Body = Never
}

@available(*, unavailable) extension DebugReplaceableView: Sendable {}

@available(OpenSwiftUI_v7_0, *)
@usableFromInline
class DebugReplaceableViewStorageBase {
    let view: AnyView

    init(_ view: AnyView) {
        self.view = view
    }
}

@available(*, unavailable) extension DebugReplaceableViewStorageBase: Sendable {}
