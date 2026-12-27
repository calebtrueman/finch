// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Rectangles' corners: their styles, the shapes that have them, and rectangles whose corners
// are concentric with their container's (containerShape), to Apple's interface.
//
// A concentric corner's radius is the container's at that corner less how far in the rectangle
// is there: the larger of the distances to the corner's two edges.

public import Foundation
import OpenAttributeGraphShims
public import OpenCoreGraphicsShims

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Edge {
    /// A rectangle's corner.
    public enum Corner: Int8, CaseIterable, Hashable, Sendable {
        case topLeading, topTrailing, bottomLeading, bottomTrailing

        /// A set of corners.
        public struct Set: OptionSet, Hashable, Sendable {
            public typealias Element = Edge.Corner.Set

            public let rawValue: Int8

            public init(rawValue: Int8) {
                self.rawValue = rawValue
            }

            public static let none = Set([])
            public static let topLeading = Set(.topLeading)
            public static let topTrailing = Set(.topTrailing)
            public static let bottomLeading = Set(.bottomLeading)
            public static let bottomTrailing = Set(.bottomTrailing)
            public static let all: Set = [.topLeading, .topTrailing, .bottomLeading, .bottomTrailing]
            public static let leading: Set = [.topLeading, .bottomLeading]
            public static let trailing: Set = [.topTrailing, .bottomTrailing]
            public static let bottom: Set = [.bottomLeading, .bottomTrailing]
            public static let top: Set = [.topLeading, .topTrailing]

            public init(_ corner: Edge.Corner) {
                rawValue = 1 << corner.rawValue
            }

            public func contains(_ corner: Edge.Corner) -> Bool {
                contains(Set(corner))
            }
        }

        /// A corner's rounding: a fixed radius, or concentric with its container's.
        public struct Style: Sendable, Hashable, Animatable {
            enum Representation: Hashable, Sendable {
                case fixed(radius: CGFloat)
                case concentric(strict: Bool)

                /// (radius, how concentric it is)
                var values: (Double, Double) {
                    switch self {
                    case let .fixed(radius): (Double(radius), 0)
                    case .concentric: (0, 1)
                    }
                }
            }

            var representation: Representation
            var minimum: Representation
            // Between two styles while one animates to the other.
            var animated: AnimatableData

            init(_ representation: Representation, minimum: Representation = .fixed(radius: 0)) {
                self.representation = representation
                self.minimum = minimum
                let (radius, ratio) = representation.values
                let least = minimum.values.0
                animated = AnimatableData(values: ratio == 1 ? [least, 1, 1, least] : [radius, 0, 0, 0])
            }

            public static func fixed(_ radius: CGFloat) -> Style { Style(.fixed(radius: radius)) }
            public static var concentric: Style { Style(.concentric(strict: true)) }
            public static func concentric(minimum: Style? = nil) -> Style {
                Style(.concentric(strict: true), minimum: minimum?.representation ?? .fixed(radius: 0))
            }

            public static func == (a: Style, b: Style) -> Bool {
                a.representation == b.representation && a.minimum == b.minimum && a.animated == b.animated
            }

            public func hash(into hasher: inout Hasher) {
                hasher.combine(representation)
                hasher.combine(minimum)
                hasher.combine(animated.values)
            }

            /// The corner's radius, where one concentric with the container's would be `concentric`.
            func radius(concentric: CGFloat) -> CGFloat {
                let (fixed, ratio, least) = (animated.values.x, animated.values.y, animated.values.w)
                let inner = max(Double(concentric), least)
                return CGFloat(ratio == 0 ? fixed : ratio == 1 ? inner : fixed + (inner - fixed) * ratio)
            }

            public var animatableData: AnimatableData {
                get { animated }
                set { animated = newValue }
            }

            public struct AnimatableData: VectorArithmetic, Sendable {
                // the fixed radius, how concentric, how strictly so, and the least radius
                var values: SIMD4<Double>
                public static func - (lhs: AnimatableData, rhs: AnimatableData) -> AnimatableData { AnimatableData(values: lhs.values - rhs.values) }
                public static func + (lhs: AnimatableData, rhs: AnimatableData) -> AnimatableData { AnimatableData(values: lhs.values + rhs.values) }
                public mutating func scale(by rhs: Double) { values *= rhs }
                public var magnitudeSquared: Double { (values * values).sum() }
                public static var zero: AnimatableData { AnimatableData(values: .zero) }
            }
        }
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Edge.Corner.Style: ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
    public typealias FloatLiteralType = Float
    public typealias IntegerLiteralType = Int
    public init(floatLiteral value: Float) { self = .fixed(CGFloat(value)) }
    public init(integerLiteral value: Int) { self = .fixed(CGFloat(value)) }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Edge.Corner: CustomDebugStringConvertible {
    // Apple's too calls the last corner ".bottomLeading".
    public var debugDescription: String {
        switch self {
        case .topLeading: ".topLeading"
        case .topTrailing: ".topTrailing"
        case .bottomLeading, .bottomTrailing: ".bottomLeading"
        }
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Edge.Corner.Set: CustomDebugStringConvertible {
    public var debugDescription: String {
        "[" + Edge.Corner.allCases.filter { contains($0) }.map(\.debugDescription).joined(separator: ", ") + "]"
    }
}

// MARK: - Rounded rectangular shapes

@available(OpenSwiftUI_v7_0, *)
public struct RoundedRectangularShapeCorners: Sendable, Hashable, Animatable {
    public var topLeading: Edge.Corner.Style
    public var bottomLeading: Edge.Corner.Style
    public var topTrailing: Edge.Corner.Style
    public var bottomTrailing: Edge.Corner.Style

    public init(topLeading: Edge.Corner.Style = 0, topTrailing: Edge.Corner.Style = 0, bottomLeading: Edge.Corner.Style = 0,
                bottomTrailing: Edge.Corner.Style = 0) {
        self.topLeading = topLeading
        self.topTrailing = topTrailing
        self.bottomLeading = bottomLeading
        self.bottomTrailing = bottomTrailing
    }

    public init(all: Edge.Corner.Style) {
        self.init(topLeading: all, topTrailing: all, bottomLeading: all, bottomTrailing: all)
    }

    public static func fixed(_ radius: CGFloat) -> RoundedRectangularShapeCorners { .init(all: .fixed(radius)) }
    public static var concentric: RoundedRectangularShapeCorners { .init(all: .concentric) }
    public static func concentric(minimum: Edge.Corner.Style? = nil) -> RoundedRectangularShapeCorners {
        .init(all: .concentric(minimum: minimum))
    }

    public subscript(corner: Edge.Corner) -> Edge.Corner.Style {
        switch corner {
        case .topLeading: topLeading
        case .topTrailing: topTrailing
        case .bottomLeading: bottomLeading
        case .bottomTrailing: bottomTrailing
        }
    }

    /// The radii, for a container without corners to be concentric with.
    var radii: RectangleCornerRadii {
        radii(concentric: RectangleCornerRadii())
    }

    func radii(concentric: RectangleCornerRadii) -> RectangleCornerRadii {
        RectangleCornerRadii(topLeading: topLeading.radius(concentric: concentric.topLeading),
                             bottomLeading: bottomLeading.radius(concentric: concentric.bottomLeading),
                             bottomTrailing: bottomTrailing.radius(concentric: concentric.bottomTrailing),
                             topTrailing: topTrailing.radius(concentric: concentric.topTrailing))
    }

    public var animatableData: AnimatableData {
        get {
            AnimatableData(topLeading: topLeading.animated, topTrailing: topTrailing.animated,
                           bottomLeading: bottomLeading.animated, bottomTrailing: bottomTrailing.animated)
        }
        set {
            topLeading.animated = newValue.topLeading
            topTrailing.animated = newValue.topTrailing
            bottomLeading.animated = newValue.bottomLeading
            bottomTrailing.animated = newValue.bottomTrailing
        }
    }

    public struct AnimatableData: Equatable, VectorArithmetic, Sendable {
        var topLeading, topTrailing, bottomLeading, bottomTrailing: Edge.Corner.Style.AnimatableData

        public mutating func scale(by rhs: Double) {
            topLeading.scale(by: rhs)
            topTrailing.scale(by: rhs)
            bottomLeading.scale(by: rhs)
            bottomTrailing.scale(by: rhs)
        }

        public var magnitudeSquared: Double {
            topLeading.magnitudeSquared + topTrailing.magnitudeSquared + bottomLeading.magnitudeSquared
                + bottomTrailing.magnitudeSquared
        }

        public static var zero: AnimatableData {
            AnimatableData(topLeading: .zero, topTrailing: .zero, bottomLeading: .zero, bottomTrailing: .zero)
        }

        public static func + (lhs: AnimatableData, rhs: AnimatableData) -> AnimatableData {
            AnimatableData(topLeading: lhs.topLeading + rhs.topLeading, topTrailing: lhs.topTrailing + rhs.topTrailing,
                           bottomLeading: lhs.bottomLeading + rhs.bottomLeading,
                           bottomTrailing: lhs.bottomTrailing + rhs.bottomTrailing)
        }

        public static func - (lhs: AnimatableData, rhs: AnimatableData) -> AnimatableData {
            AnimatableData(topLeading: lhs.topLeading - rhs.topLeading, topTrailing: lhs.topTrailing - rhs.topTrailing,
                           bottomLeading: lhs.bottomLeading - rhs.bottomLeading,
                           bottomTrailing: lhs.bottomTrailing - rhs.bottomTrailing)
        }
    }
}

@available(OpenSwiftUI_v7_0, *)
public protocol RoundedRectangularShape: InsettableShape {
    typealias Corners = RoundedRectangularShapeCorners
    func corners(in size: CGSize?) -> Self.Corners?
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Rectangle: RoundedRectangularShape {
    public func corners(in size: CGSize?) -> Rectangle.Corners? { .init(all: 0) }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension RoundedRectangle: RoundedRectangularShape {
    public func corners(in size: CGSize?) -> RoundedRectangle.Corners? {
        .fixed(min(cornerSize.width, cornerSize.height))
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension UnevenRoundedRectangle: RoundedRectangularShape {
    public func corners(in size: CGSize?) -> UnevenRoundedRectangle.Corners? {
        .init(topLeading: .fixed(cornerRadii.topLeading), topTrailing: .fixed(cornerRadii.topTrailing),
              bottomLeading: .fixed(cornerRadii.bottomLeading), bottomTrailing: .fixed(cornerRadii.bottomTrailing))
    }
}

/// Half the shorter side; without a size, more than any rectangle's.
private func fullyRounded(_ size: CGSize?) -> RoundedRectangularShapeCorners {
    .fixed(size.map { min($0.width, $0.height) / 2 } ?? .infinity)
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Circle: RoundedRectangularShape {
    public func corners(in size: CGSize?) -> Circle.Corners? { fullyRounded(size) }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Capsule: RoundedRectangularShape {
    public func corners(in size: CGSize?) -> Capsule.Corners? { fullyRounded(size) }
}

// MARK: - ConcentricRectangle

/// A rectangle with corners concentric with its container's, or of fixed radii.
@available(OpenSwiftUI_v7_0, *)
public struct ConcentricRectangle: Shape, Animatable {
    var corners: RoundedRectangularShapeCorners
    // The groups of corners that all take their group's largest radius.
    var uniform: [Edge.Corner.Set]

    init(_ corners: RoundedRectangularShapeCorners, uniform: [Edge.Corner.Set] = []) {
        self.corners = corners
        self.uniform = uniform
    }

    public init() {
        self.init(.concentric)
    }

    public init(corners: Edge.Corner.Style, isUniform: Bool = false) {
        self.init(.init(all: corners), uniform: isUniform ? [.all] : [])
    }

    public init(topLeadingCorner: Edge.Corner.Style = .concentric, topTrailingCorner: Edge.Corner.Style = .concentric,
                bottomLeadingCorner: Edge.Corner.Style = .concentric, bottomTrailingCorner: Edge.Corner.Style = .concentric) {
        self.init(.init(topLeading: topLeadingCorner, topTrailing: topTrailingCorner, bottomLeading: bottomLeadingCorner,
                        bottomTrailing: bottomTrailingCorner))
    }

    public init(uniformTopCorners: Edge.Corner.Style = .concentric, uniformBottomCorners: Edge.Corner.Style = .concentric) {
        self.init(.init(topLeading: uniformTopCorners, topTrailing: uniformTopCorners, bottomLeading: uniformBottomCorners,
                        bottomTrailing: uniformBottomCorners), uniform: [.top, .bottom])
    }

    public init(uniformLeadingCorners: Edge.Corner.Style = .concentric, uniformTrailingCorners: Edge.Corner.Style = .concentric) {
        self.init(.init(topLeading: uniformLeadingCorners, topTrailing: uniformTrailingCorners,
                        bottomLeading: uniformLeadingCorners, bottomTrailing: uniformTrailingCorners),
                  uniform: [.leading, .trailing])
    }

    public init(uniformTopCorners: Edge.Corner.Style = .concentric, bottomLeadingCorner: Edge.Corner.Style = .concentric,
                bottomTrailingCorner: Edge.Corner.Style = .concentric) {
        self.init(.init(topLeading: uniformTopCorners, topTrailing: uniformTopCorners, bottomLeading: bottomLeadingCorner,
                        bottomTrailing: bottomTrailingCorner), uniform: [.top])
    }

    public init(uniformBottomCorners: Edge.Corner.Style = .concentric, topLeadingCorner: Edge.Corner.Style = .concentric,
                topTrailingCorner: Edge.Corner.Style = .concentric) {
        self.init(.init(topLeading: topLeadingCorner, topTrailing: topTrailingCorner, bottomLeading: uniformBottomCorners,
                        bottomTrailing: uniformBottomCorners), uniform: [.bottom])
    }

    public init(uniformLeadingCorners: Edge.Corner.Style = .concentric, topTrailingCorner: Edge.Corner.Style = .concentric,
                bottomTrailingCorner: Edge.Corner.Style = .concentric) {
        self.init(.init(topLeading: uniformLeadingCorners, topTrailing: topTrailingCorner,
                        bottomLeading: uniformLeadingCorners, bottomTrailing: bottomTrailingCorner), uniform: [.leading])
    }

    public init(uniformTrailingCorners: Edge.Corner.Style = .concentric, topLeadingCorner: Edge.Corner.Style = .concentric,
                bottomLeadingCorner: Edge.Corner.Style = .concentric) {
        self.init(.init(topLeading: topLeadingCorner, topTrailing: uniformTrailingCorners, bottomLeading: bottomLeadingCorner,
                        bottomTrailing: uniformTrailingCorners), uniform: [.trailing])
    }

    nonisolated public func path(in rect: CGRect) -> Path {
        var concentric = RectangleCornerRadii()
        if let proxy = GeometryProxy.current {
            switch proxy._finchContainerCorners(in: rect) {
            case let .radii(radii): concentric = radii
            // a container without corners to follow: its own shape, inset
            case let .path(path): return path
            case nil: break
            }
        }
        var radii = corners.radii(concentric: concentric)
        for group in uniform {
            let members = Edge.Corner.allCases.filter { group.contains($0) }
            let largest = members.map { radii[$0] }.max() ?? 0
            members.forEach { radii[$0] = largest }
        }
        let largest = min(rect.width, rect.height) / 2
        for corner in Edge.Corner.allCases {
            radii[corner] = min(radii[corner], largest)
        }
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
    }

    public var animatableData: AnimatableData {
        get { AnimatableData(corners: corners.animatableData) }
        set { corners.animatableData = newValue.corners }
    }

    public struct AnimatableData: Equatable, VectorArithmetic, Sendable {
        var corners: RoundedRectangularShapeCorners.AnimatableData

        public mutating func scale(by rhs: Double) { corners.scale(by: rhs) }
        public var magnitudeSquared: Double { corners.magnitudeSquared }
        public static var zero: AnimatableData { AnimatableData(corners: .zero) }
        public static func + (lhs: AnimatableData, rhs: AnimatableData) -> AnimatableData {
            AnimatableData(corners: lhs.corners + rhs.corners)
        }
        public static func - (lhs: AnimatableData, rhs: AnimatableData) -> AnimatableData {
            AnimatableData(corners: lhs.corners - rhs.corners)
        }
    }
}

@available(OpenSwiftUI_v7_0, *)
extension Shape where Self == ConcentricRectangle {
    public static func rect(corners: Edge.Corner.Style, isUniform: Bool = false) -> Self {
        .init(corners: corners, isUniform: isUniform)
    }

    public static func rect(topLeadingCorner: Edge.Corner.Style, topTrailingCorner: Edge.Corner.Style,
                            bottomLeadingCorner: Edge.Corner.Style, bottomTrailingCorner: Edge.Corner.Style) -> Self {
        .init(topLeadingCorner: topLeadingCorner, topTrailingCorner: topTrailingCorner,
              bottomLeadingCorner: bottomLeadingCorner, bottomTrailingCorner: bottomTrailingCorner)
    }

    public static func rect(uniformTopCorners: Edge.Corner.Style, uniformBottomCorners: Edge.Corner.Style) -> Self {
        .init(uniformTopCorners: uniformTopCorners, uniformBottomCorners: uniformBottomCorners)
    }

    public static func rect(uniformLeadingCorners: Edge.Corner.Style, uniformTrailingCorners: Edge.Corner.Style) -> Self {
        .init(uniformLeadingCorners: uniformLeadingCorners, uniformTrailingCorners: uniformTrailingCorners)
    }

    public static func rect(uniformTopCorners: Edge.Corner.Style, bottomLeadingCorner: Edge.Corner.Style,
                            bottomTrailingCorner: Edge.Corner.Style) -> Self {
        .init(uniformTopCorners: uniformTopCorners, bottomLeadingCorner: bottomLeadingCorner,
              bottomTrailingCorner: bottomTrailingCorner)
    }

    public static func rect(uniformBottomCorners: Edge.Corner.Style, topLeadingCorner: Edge.Corner.Style,
                            topTrailingCorner: Edge.Corner.Style) -> Self {
        .init(uniformBottomCorners: uniformBottomCorners, topLeadingCorner: topLeadingCorner,
              topTrailingCorner: topTrailingCorner)
    }

    public static func rect(uniformLeadingCorners: Edge.Corner.Style, topTrailingCorner: Edge.Corner.Style,
                            bottomTrailingCorner: Edge.Corner.Style) -> Self {
        .init(uniformLeadingCorners: uniformLeadingCorners, topTrailingCorner: topTrailingCorner,
              bottomTrailingCorner: bottomTrailingCorner)
    }

    public static func rect(uniformTrailingCorners: Edge.Corner.Style, topLeadingCorner: Edge.Corner.Style,
                            bottomLeadingCorner: Edge.Corner.Style) -> Self {
        .init(uniformTrailingCorners: uniformTrailingCorners, topLeadingCorner: topLeadingCorner,
              bottomLeadingCorner: bottomLeadingCorner)
    }
}

// MARK: - Containers

/// What a container's shape makes of a rectangle in it.
enum _FinchContainerCorners {
    case radii(RectangleCornerRadii)
    case path(Path)
}

/// The radii concentric with a container's corners, for `rect` in the container's coordinates.
func _finchConcentricRadii(_ corners: RoundedRectangularShapeCorners, size: CGSize, rect: CGRect) -> RectangleCornerRadii {
    let radii = corners.radii
    let (left, top) = (max(rect.minX, 0), max(rect.minY, 0))
    let (right, bottom) = (max(size.width - rect.maxX, 0), max(size.height - rect.maxY, 0))
    let limit = min(size.width, size.height) / 2
    func inner(_ radius: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
        max(min(radius, limit) - max(x, y), 0)
    }
    return RectangleCornerRadii(topLeading: inner(radii.topLeading, left, top),
                                bottomLeading: inner(radii.bottomLeading, left, bottom),
                                bottomTrailing: inner(radii.bottomTrailing, right, bottom),
                                topTrailing: inner(radii.topTrailing, right, top))
}

@available(OpenSwiftUI_v7_0, *)
public struct _ContainerRoundedRectangularShapeModifier<Shape> where Shape: RoundedRectangularShape {
    public var shape: Shape

    public init(shape: Shape) {
        self.shape = shape
    }

    public typealias Body = Never
}

@available(*, unavailable)
extension _ContainerRoundedRectangularShapeModifier: Sendable {}

@available(OpenSwiftUI_v7_0, *)
extension _ContainerRoundedRectangularShapeModifier: ViewModifier, MultiViewModifier, PrimitiveViewModifier {
    nonisolated public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        var inputs = inputs
        let shape = Shape.makeAnimatable(value: modifier[offset: { .of(&$0.shape) }], inputs: inputs.base)
        inputs.setContainerShape(shape, isSystemShape: false)
        return body(_Graph(), inputs)
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension View {
    nonisolated public func containerShape(_ shape: some RoundedRectangularShape) -> some View {
        modifier(_ContainerRoundedRectangularShapeModifier(shape: shape))
    }

    /// Moves content clear of the window's rounded corners. Finch's windows, like views outside a
    /// window on macOS, report no corner insets, so the content stays where it is.
    nonisolated public func containerCornerOffset(_ edges: Edge.Set, sizeToFit: Bool = false) -> some View {
        self
    }
}

/// How far a container's rounded corners reach into it.
@available(OpenSwiftUI_v7_0, *)
@frozen
public struct RectangleCornerInsets: Hashable, Sendable {
    public var topLeading: CGSize
    public var topTrailing: CGSize
    public var bottomLeading: CGSize
    public var bottomTrailing: CGSize

    public init() {
        self.init(topLeading: .zero, topTrailing: .zero, bottomLeading: .zero, bottomTrailing: .zero)
    }

    public init(topLeading: CGSize, topTrailing: CGSize, bottomLeading: CGSize, bottomTrailing: CGSize) {
        self.topLeading = topLeading
        self.topTrailing = topTrailing
        self.bottomLeading = bottomLeading
        self.bottomTrailing = bottomTrailing
    }

    public static func == (a: RectangleCornerInsets, b: RectangleCornerInsets) -> Bool {
        a.topLeading == b.topLeading && a.topTrailing == b.topTrailing && a.bottomLeading == b.bottomLeading
            && a.bottomTrailing == b.bottomTrailing
    }

    public func hash(into hasher: inout Hasher) {
        for size in [topLeading, topTrailing, bottomLeading, bottomTrailing] {
            hasher.combine(size.width)
            hasher.combine(size.height)
        }
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension GeometryProxy {
    /// No window on Finch insets its content for its corners.
    public var containerCornerInsets: RectangleCornerInsets { RectangleCornerInsets() }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension EdgeInsets {
    /// Insets that also clear the corners at the ends of the edges in `edges`: an edge inset with
    /// its neighbours clears the larger of its two corners.
    public func inset(by corners: RectangleCornerInsets, edges: Edge.Set = .all) -> EdgeInsets {
        var insets = self
        if edges.contains(.top) { insets.top += max(corners.topLeading.height, corners.topTrailing.height) }
        if edges.contains(.leading) { insets.leading += max(corners.topLeading.width, corners.bottomLeading.width) }
        if edges.contains(.bottom) { insets.bottom += max(corners.bottomLeading.height, corners.bottomTrailing.height) }
        if edges.contains(.trailing) { insets.trailing += max(corners.topTrailing.width, corners.bottomTrailing.width) }
        return insets
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension RectangleCornerRadii {
    package(set) public subscript(corner: Edge.Corner) -> CGFloat {
        get {
            switch corner {
            case .topLeading: topLeading
            case .topTrailing: topTrailing
            case .bottomLeading: bottomLeading
            case .bottomTrailing: bottomTrailing
            }
        }
        set {
            switch corner {
            case .topLeading: topLeading = newValue
            case .topTrailing: topTrailing = newValue
            case .bottomLeading: bottomLeading = newValue
            case .bottomTrailing: bottomTrailing = newValue
            }
        }
    }
}
