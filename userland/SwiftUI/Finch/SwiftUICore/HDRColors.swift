// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Colours brighter than white, to Apple's interface. Finch's renderer has no extended range:
// they are drawn as Apple's are on a display without one, by the colour in the standard range.

public import Foundation

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Color {
    /// A resolved colour with its content headroom: how many times brighter than white it can be.
    @frozen
    public struct ResolvedHDR: Hashable, Sendable {
        @usableFromInline var base: Color.Resolved
        @usableFromInline var _headroom: Float

        public init(_ color: Color.Resolved, headroom: Float? = nil) {
            base = color
            _headroom = headroom ?? .nan
        }

        public var linearRed: Float {
            get { base.linearRed }
            set { base.linearRed = newValue }
        }
        public var linearGreen: Float {
            get { base.linearGreen }
            set { base.linearGreen = newValue }
        }
        public var linearBlue: Float {
            get { base.linearBlue }
            set { base.linearBlue = newValue }
        }
        public var red: Float {
            get { base.red }
            set { base.red = newValue }
        }
        public var green: Float {
            get { base.green }
            set { base.green = newValue }
        }
        public var blue: Float {
            get { base.blue }
            set { base.blue = newValue }
        }
        public var opacity: Float {
            get { base.opacity }
            set { base.opacity = newValue }
        }
        public var headroom: Float? {
            get { _headroom.isNaN ? nil : _headroom }
            set { _headroom = newValue ?? .nan }
        }

        public static func == (lhs: ResolvedHDR, rhs: ResolvedHDR) -> Bool {
            lhs.base == rhs.base && lhs.headroom == rhs.headroom
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(base)
            hasher.combine(headroom)
        }

        public struct _Animatable: VectorArithmetic, Sendable {
            var base: Color.Resolved.AnimatableData

            public static var zero: _Animatable { _Animatable(base: .zero) }
            public static func += (lhs: inout _Animatable, rhs: _Animatable) { lhs.base += rhs.base }
            public static func -= (lhs: inout _Animatable, rhs: _Animatable) { lhs.base -= rhs.base }
            public static func + (lhs: _Animatable, rhs: _Animatable) -> _Animatable { _Animatable(base: lhs.base + rhs.base) }
            public static func - (lhs: _Animatable, rhs: _Animatable) -> _Animatable { _Animatable(base: lhs.base - rhs.base) }
            public mutating func scale(by rhs: Double) { base.scale(by: rhs) }
            public var magnitudeSquared: Double { base.magnitudeSquared }
        }
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Color.ResolvedHDR: Animatable {
    public typealias AnimatableData = Color.ResolvedHDR._Animatable

    public var animatableData: AnimatableData {
        get { _Animatable(base: base.animatableData) }
        set { base.animatableData = newValue.base }
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Color.ResolvedHDR: CustomStringConvertible {
    public var description: String {
        headroom.map { "\(base)^\($0)" } ?? base.description
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Color.ResolvedHDR: Codable {
    private enum CodingKeys: String, CodingKey { case color, headroom }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(base, forKey: .color)
        try container.encodeIfPresent(headroom, forKey: .headroom)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try container.decode(Color.Resolved.self, forKey: .color),
                  headroom: try container.decodeIfPresent(Float.self, forKey: .headroom))
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Color.ResolvedHDR: ShapeStyle, PrimitiveShapeStyle {
    public typealias Resolved = Never

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        base._apply(to: &shape)
    }

    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        Color.Resolved._apply(to: &type)
    }
}

/// An app's own style that resolves to a colour with a headroom.
/// (of one type for all, for resolveHDR(in:) to know; styles are Sendable)
struct CustomHDRColor: ColorProvider, @unchecked Sendable {
    private var base: AnyHashable
    private var resolved: (EnvironmentValues) -> Color.ResolvedHDR

    init<P>(base: P) where P: Hashable, P: ShapeStyle, P.Resolved == Color.ResolvedHDR {
        self.base = AnyHashable(base)
        resolved = { base.resolve(in: $0) }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.base == rhs.base }
    func hash(into hasher: inout Hasher) { hasher.combine(base) }

    func resolve(in environment: EnvironmentValues) -> Color.Resolved { resolved(environment).base }
    func resolveHDR(in environment: EnvironmentValues) -> Color.ResolvedHDR { resolved(environment) }
    var colorDescription: String { String(describing: base.base) }
}

/// A resolved colour with a headroom, as a colour.
private struct ResolvedHDRColor: ColorProvider {
    var color: Color.ResolvedHDR

    func resolve(in environment: EnvironmentValues) -> Color.Resolved { color.base }
    func resolveHDR(in environment: EnvironmentValues) -> Color.ResolvedHDR { color }
    var colorDescription: String { color.description }
}

private struct HeadroomColor: ColorProvider {
    var base: Color
    var headroom: Float?

    func resolve(in environment: EnvironmentValues) -> Color.Resolved { base.resolve(in: environment) }
    func resolveHDR(in environment: EnvironmentValues) -> Color.ResolvedHDR {
        var color = base.resolveHDR(in: environment)
        color.headroom = headroom
        return color
    }
    var colorDescription: String { "\(base) headroom=" + (headroom.map { "\($0)" } ?? "none") }
}

/// A colour some times brighter, which only a display with the headroom shows.
private struct LinearScaleColor: ColorProvider {
    var base: Color
    var factor: Float

    func resolve(in environment: EnvironmentValues) -> Color.Resolved { base.resolve(in: environment) }
    func resolveHDR(in environment: EnvironmentValues) -> Color.ResolvedHDR {
        var color = base.resolveHDR(in: environment)
        color.linearRed *= factor
        color.linearGreen *= factor
        color.linearBlue *= factor
        color.headroom = (color.headroom ?? 1) * factor
        return color
    }
    var colorDescription: String { "\(base).linearScale(\(factor))" }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Color {
    public init(_ resolved: Color.ResolvedHDR) {
        self.init(provider: ResolvedHDRColor(color: resolved))
    }

    public func headroom(_ headroom: Double?) -> Color {
        Color(provider: HeadroomColor(base: self, headroom: headroom.map { Float($0) }))
    }

    public func exposureAdjust(_ stops: Double) -> Color {
        _linearScale(exp2(Float(stops)))
    }

    @usableFromInline
    func _linearScale(_ factor: Float) -> Color {
        Color(provider: LinearScaleColor(base: self, factor: factor))
    }
}

@available(OpenSwiftUI_v7_0, *)
extension Color {
    /// The colour with its headroom, if it has one: the system's have 1, the standard range's.
    public func resolveHDR(in environment: EnvironmentValues) -> Color.ResolvedHDR {
        if let color = provider.as(ResolvedHDRColor.self) { return color.resolveHDR(in: environment) }
        if let color = provider.as(CustomHDRColor.self) { return color.resolveHDR(in: environment) }
        if let color = provider.as(HeadroomColor.self) { return color.resolveHDR(in: environment) }
        if let color = provider.as(LinearScaleColor.self) { return color.resolveHDR(in: environment) }
        let isSystem = provider.as(SystemColorType.self) != nil
        return Color.ResolvedHDR(resolve(in: environment), headroom: isSystem ? 1 : nil)
    }
}
