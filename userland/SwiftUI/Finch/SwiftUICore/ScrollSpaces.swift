// SPDX-License-Identifier: MIT OR Apache-2.0
//
// What a scroll view tells its content through the graph: the scroll view's coordinate spaces,
// the size views can be relative to (containerRelativeFrame), and the effects made from where
// a view is in the visible part (scrollTransition).

package import OpenAttributeGraphShims
package import OpenCoreGraphicsShims

// MARK: - Spaces

/// Put around a scroll view's visible part: its named spaces, and the container's size.
package struct _FinchScrollSpaces: MultiViewModifier, PrimitiveViewModifier {
    var axes: Axis.Set
    /// The visible size, once known.
    var visible: CGSize?
    var margins: EdgeInsets

    package init(axes: Axis.Set, visible: CGSize?, margins: EdgeInsets) {
        self.axes = axes
        self.visible = visible
        self.margins = margins
    }

    nonisolated package static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                              body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        var inputs = inputs
        inputs.base[_FinchIsInScrollView.self] = true
        if inputs.needsGeometry {
            inputs.transform = Attribute(Transform(modifier: modifier.value, position: inputs.position, size: inputs.size,
                                                   transform: inputs.transform))
        }
        inputs.containerSize = OptionalAttribute(Attribute(Container(
            modifier: modifier.value, outer: inputs.containerSize)))
        return body(_Graph(), inputs)
    }

    private struct Transform: Rule {
        @Attribute var modifier: _FinchScrollSpaces
        @Attribute var position: ViewOrigin
        @Attribute var size: ViewSize
        @Attribute var transform: ViewTransform

        var value: ViewTransform {
            var transform = transform.withPosition(position)
            if modifier.axes.contains(.vertical) { transform.appendSizedSpace(id: ScrollCoordinateSpace.vertical, size: size.value) }
            if modifier.axes.contains(.horizontal) { transform.appendSizedSpace(id: ScrollCoordinateSpace.horizontal, size: size.value) }
            transform.appendSizedSpace(id: ScrollCoordinateSpace.all, size: size.value)
            return transform
        }
    }

    private struct Container: Rule {
        @Attribute var modifier: _FinchScrollSpaces
        @OptionalAttribute var outer: ViewSize?

        var value: ViewSize {
            let size = modifier.visible ?? outer?.value ?? .zero, margins = modifier.margins
            return .fixed(CGSize(width: max(0, size.width - margins.leading - margins.trailing),
                                 height: max(0, size.height - margins.top - margins.bottom)))
        }
    }
}

/// Whether a scroll view is around, whose content's collections then say where their elements are.
struct _FinchIsInScrollView: ViewInputBoolFlag {}

// MARK: - Frames relative to the container

/// A frame whose lengths come from those of the container around: the scroll view's visible part,
/// or the window's content.
package struct _FinchContainerRelativeFrame: UnaryViewModifier, PrimitiveViewModifier {
    var axes: Axis.Set
    var alignment: Alignment
    var length: (CGFloat, Axis) -> CGFloat

    package init(axes: Axis.Set, alignment: Alignment, length: @escaping (CGFloat, Axis) -> CGFloat) {
        self.axes = axes
        self.alignment = alignment
        self.length = length
    }

    nonisolated package static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                              body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        let frame = Attribute(Frame(modifier: modifier.value, container: inputs.containerSize))
        return _FrameLayout._makeView(modifier: _GraphValue(frame), inputs: inputs, body: body)
    }

    private struct Frame: Rule {
        @Attribute var modifier: _FinchContainerRelativeFrame
        @OptionalAttribute var container: ViewSize?

        var value: _FrameLayout {
            let size = container?.value
            func along(_ axis: Axis, _ value: CGFloat?) -> CGFloat? {
                guard modifier.axes.contains(axis == .horizontal ? .horizontal : .vertical), let value else { return nil }
                return max(0, modifier.length(value, axis))
            }
            return _FrameLayout(width: along(.horizontal, size?.width), height: along(.vertical, size?.height),
                                alignment: modifier.alignment)
        }
    }
}

// MARK: - Effects by place

/// An effect between what it is in the middle of a scroll view and what it is past an edge.
package struct _FinchScrollEffect<Effect>: MultiViewModifier, PrimitiveViewModifier where Effect: VisualEffect {
    /// The effect as for a place, and how far towards it.
    var effect: (GeometryProxy) -> (Effect, Effect, Double)

    package init(_ effect: @escaping (GeometryProxy) -> (Effect, Effect, Double)) {
        self.effect = effect
    }

    nonisolated package static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                              body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        guard inputs.needsGeometry || inputs.preferences.requiresDisplayList else { return body(_Graph(), inputs) }
        let value = Attribute(Value(
            modifier: modifier.value, position: inputs.position, size: inputs.size, transform: inputs.transform,
            environment: inputs.environment, safeAreaInsets: inputs.safeAreaInsets, seed: 0))
        return Effect._makeVisualEffect(effect: _GraphValue(value), inputs: inputs, body: body)
    }

    private struct Value: StatefulRule {
        @Attribute var modifier: _FinchScrollEffect
        @Attribute var position: ViewOrigin
        @Attribute var size: ViewSize
        @Attribute var transform: ViewTransform
        @Attribute var environment: EnvironmentValues
        @OptionalAttribute var safeAreaInsets: SafeAreaInsets?
        var seed: UInt32

        typealias Value = Effect

        mutating func updateValue() {
            seed &+= 1
            let proxy = GeometryProxy(
                owner: attribute.identifier, size: $size, environment: $environment, transform: $transform,
                position: $position, safeAreaInsets: $safeAreaInsets, seed: seed)
            let (from, to, amount) = proxy.asCurrent { modifier.effect(proxy) }
            var effect = from
            if amount >= 1 {
                effect = to
            } else if amount > 0 {
                var change = to.animatableData
                change -= from.animatableData
                change.scale(by: amount)
                effect.animatableData += change
            }
            value = effect
        }
    }
}

// MARK: - Where in the visible part

extension GeometryProxy {
    /// Where a view is along an axis of the scroll view around it: its ends measured from the
    /// visible part's start, and the visible length. Nil outside of one.
    package func _finchScrollPlace(_ axis: Axis) -> (start: CGFloat, end: CGFloat, length: CGFloat)? {
        guard let bounds = bounds(of: .scrollView(axis: axis)) else { return nil }
        return axis == .vertical ? (-bounds.minY, size.height - bounds.minY, bounds.height)
            : (-bounds.minX, size.width - bounds.minX, bounds.width)
    }

    /// How much of the view shows in the scroll view around it: all of it outside of one.
    package var _finchVisibleFraction: Double {
        guard let bounds = bounds(of: .scrollView) else { return 1 }
        let frame = CGRect(origin: .zero, size: size)
        guard frame.width > 0, frame.height > 0 else { return bounds.contains(frame.origin) ? 1 : 0 }
        let shown = frame.intersection(bounds)
        return shown.isNull ? 0 : shown.width * shown.height / (frame.width * frame.height)
    }
}

private struct _FinchScrollAxesKey: EnvironmentKey {
    static var defaultValue: Axis.Set { [] }
}


extension EnvironmentValues {
    /// The axes the innermost scroll view around scrolls.
    package var _finchScrollAxes: Axis.Set {
        get { self[_FinchScrollAxesKey.self] }
        set { self[_FinchScrollAxesKey.self] = newValue }
    }
}

/// Whether a scroll view's content says which views are its targets (scrollTargetLayout).
package struct _FinchHasScrollTargetLayoutKey: PreferenceKey {
    package static var defaultValue: Bool { false }
    package static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
