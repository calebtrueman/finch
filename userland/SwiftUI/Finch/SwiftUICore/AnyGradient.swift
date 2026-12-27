// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Type-erased gradients: a gradient's stops and the colour space it's interpolated in, or a
// colour's standard gradient.

import Foundation

@available(OpenSwiftUI_v4_0, *)
@frozen
public struct AnyGradient: Hashable, ShapeStyle, Sendable {
    package var provider: AnyGradientBox

    public init(_ gradient: Gradient) {
        provider = _FinchGradientBox(gradient, .perceptual)
    }

    init(provider: AnyGradientBox) {
        self.provider = provider
    }

    var gradient: Gradient { provider.gradient }

    var space: Gradient.ColorSpace { provider.space }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        provider.apply(to: &shape)
    }

    public func hash(into hasher: inout Hasher) {
        provider.hash(into: &hasher)
    }

    public static func == (lhs: AnyGradient, rhs: AnyGradient) -> Bool {
        lhs.provider === rhs.provider || lhs.provider.isEqual(to: rhs.provider)
    }

    public var hashValue: Int {
        var hasher = Hasher()
        hash(into: &hasher)
        return hasher.finalize()
    }

    @available(OpenSwiftUI_v5_0, *)
    public typealias Resolved = Never
}

@available(OpenSwiftUI_v4_0, *)
extension AnyGradient {
    public func colorSpace(_ space: Gradient.ColorSpace) -> AnyGradient {
        AnyGradient(provider: provider.colorSpace(space))
    }
}

@available(OpenSwiftUI_v4_0, *)
@usableFromInline
package class AnyGradientBox: AnyShapeStyleBox, @unchecked Sendable {
    let space: Gradient.ColorSpace

    init(space: Gradient.ColorSpace) {
        self.space = space
    }

    var gradient: Gradient { Gradient(stops: []) }

    func hash(into hasher: inout Hasher) {}

    func colorSpace(_ space: Gradient.ColorSpace) -> AnyGradientBox { self }

    /// The colours resolved, from the top.
    func stops(in environment: EnvironmentValues) -> [_FinchGradientPaint.Stop] {
        gradient.resolved(in: environment, space: space)
    }

    // (as a style on its own it runs from top to bottom)
    override package func apply(to shape: inout _ShapeStyle_Shape) {
        let environment = shape.environment
        _finchPaint(_FinchGradientPaint(kind: .linear(start: .top, end: .bottom), stops: stops(in: environment)),
                    gradient: gradient, to: &shape)
    }
}

private final class _FinchGradientBox: AnyGradientBox, @unchecked Sendable {
    let base: Gradient

    init(_ base: Gradient, _ space: Gradient.ColorSpace) {
        self.base = base
        super.init(space: space)
    }

    override var gradient: Gradient { base }

    override func hash(into hasher: inout Hasher) {
        hasher.combine(base)
        hasher.combine(space)
    }

    override func colorSpace(_ space: Gradient.ColorSpace) -> AnyGradientBox { _FinchGradientBox(base, space) }

    override package func isEqual(to other: AnyShapeStyleBox) -> Bool {
        guard let other = other as? _FinchGradientBox else { return false }
        return base == other.base && space == other.space
    }
}

/// A point of a colour's standard gradient: a little lighter at the top, and itself from 0.7
/// down; a bright colour is itself down to 0.3 and darkens to the bottom instead.
private struct _FinchColorEdge: ColorProvider {
    let base: Color
    let location: Float

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let color = base.resolve(in: environment)
        var rgb = SIMD3(color.red, color.green, color.blue)
        let weights = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        let luminance = (rgb * weights).sum()
        let toWhite: Float = luminance <= 0.255 ? 0.2 : luminance <= 0.5025 ? 0.25 : luminance <= 0.755 ? 0.3 : 0
        let amount = toWhite == 0 ? (location - 0.3) / 0.7 : 1 - location / 0.7
        guard amount > 0 else { return color }
        let plain = rgb
        rgb = toWhite == 0 ? rgb * 0.9 : rgb + (1 - rgb) * toWhite
        let gray = SIMD3(repeating: (rgb * weights).sum())
        rgb = gray + (rgb - gray) * 1.2
        rgb = plain + (rgb - plain).clamped(lowerBound: -plain, upperBound: 1 - plain) * amount
        return Color.Resolved(red: rgb.x, green: rgb.y, blue: rgb.z, opacity: color.opacity)
    }
}

@available(OpenSwiftUI_v4_0, *)
extension Color {
    /// The colour's standard gradient.
    public var gradient: AnyGradient {
        AnyGradient(Gradient(stops: [0, 0.3, 0.7, 1].map {
            Gradient.Stop(color: Color(provider: _FinchColorEdge(base: self, location: $0)), location: CGFloat($0))
        })).colorSpace(.device)
    }
}
