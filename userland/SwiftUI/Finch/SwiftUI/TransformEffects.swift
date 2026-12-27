// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The projection effect, and flipping for right-to-left layouts.

import OpenAttributeGraphShims
public import OpenCoreGraphicsShims
@_spi(ForOpenSwiftUIOnly) public import SwiftUICore

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _ProjectionEffect: GeometryEffect, Equatable {
    public var transform: ProjectionTransform

    @inlinable
    nonisolated public init(transform: ProjectionTransform) {
        self.transform = transform
    }

    public func effectValue(size: CGSize) -> ProjectionTransform { transform }

    public static func == (a: _ProjectionEffect, b: _ProjectionEffect) -> Bool { a.transform == b.transform }

    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = Never
}

/// Mirrors the view about its middle when the layout runs from right to left.
@available(OpenSwiftUI_v2_0, *)
@frozen
public struct _FlipForRTLEffect: ViewModifier, Equatable {
    public var isEnabled: Bool

    @inlinable
    public init(isEnabled: Bool) {
        self.isEnabled = isEnabled
    }

    public static func == (a: _FlipForRTLEffect, b: _FlipForRTLEffect) -> Bool { a.isEnabled == b.isEnabled }

    public typealias Body = Never
}

@available(OpenSwiftUI_v2_0, *)
extension _FlipForRTLEffect: MultiViewModifier, PrimitiveViewModifier {
    nonisolated public static func _makeView(modifier: _GraphValue<_FlipForRTLEffect>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        let scale = Attribute(FlipScale(modifier: modifier.value, direction: inputs.layoutDirection))
        return _ScaleEffect._makeView(modifier: _GraphValue(scale), inputs: inputs, body: body)
    }

    private struct FlipScale: Rule {
        @Attribute var modifier: _FlipForRTLEffect
        @Attribute var direction: LayoutDirection
        var value: _ScaleEffect {
            _ScaleEffect(scale: CGSize(width: modifier.isEnabled && direction == .rightToLeft ? -1 : 1, height: 1))
        }
    }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func projectionEffect(_ transform: ProjectionTransform) -> some View {
        return modifier(_ProjectionEffect(transform: transform))
    }

    @available(OpenSwiftUI_v2_0, *)
    @inlinable
    nonisolated public func flipsForRightToLeftLayoutDirection(_ enabled: Bool) -> some View {
        modifier(_FlipForRTLEffect(isEnabled: enabled))
    }
}
