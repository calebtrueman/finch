// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Shaders as values: libraries, functions, arguments and the effects made of them, to Apple's
// interface. Finch has no compiler for Metal's shading language in its renderer, so a shader
// can't be run: compiling one says so, a view with a shader effect is drawn without it, and a
// shape filled with one is empty (as Apple's is when the library has no such function).

public import Foundation

@available(OpenSwiftUI_v5_0, *)
@dynamicMemberLookup
public struct ShaderLibrary: Equatable, @unchecked Sendable {
    enum Source: Equatable {
        case bundle(Bundle), data(Data), url(URL)
    }

    var source: Source

    /// The main bundle's library.
    public static let `default` = ShaderLibrary(source: .bundle(.main))

    init(source: Source) {
        self.source = source
    }

    public static func bundle(_ bundle: Bundle) -> ShaderLibrary { ShaderLibrary(source: .bundle(bundle)) }
    public init(data: Data) { source = .data(data) }
    public init(url: URL) { source = .url(url) }

    public static subscript(dynamicMember name: String) -> ShaderFunction {
        ShaderFunction(library: .default, name: name)
    }

    public subscript(dynamicMember name: String) -> ShaderFunction {
        ShaderFunction(library: self, name: name)
    }

    public static func == (lhs: ShaderLibrary, rhs: ShaderLibrary) -> Bool { lhs.source == rhs.source }
}

@available(OpenSwiftUI_v5_0, *)
@dynamicCallable
public struct ShaderFunction: Equatable, Sendable {
    public var library: ShaderLibrary
    public var name: String

    public init(library: ShaderLibrary, name: String) {
        self.library = library
        self.name = name
    }

    public func dynamicallyCall(withArguments args: [Shader.Argument]) -> Shader {
        Shader(function: self, arguments: args)
    }
}

@available(OpenSwiftUI_v5_0, *)
extension Shader {
    public struct Argument: Equatable, Sendable {
        enum Value: Equatable {
            case floats([Float]), floatArray([Float]), boundingRect, colors([Color], isArray: Bool), image(Image), data(Data)
        }

        nonisolated(unsafe) var value: Value

        init(_ value: Value) {
            self.value = value
        }

        @usableFromInline static func _float(_ x: Float) -> Argument { Argument(.floats([x])) }
        @usableFromInline static func _float2(_ x: Float, _ y: Float) -> Argument { Argument(.floats([x, y])) }
        @usableFromInline static func _float3(_ x: Float, _ y: Float, _ z: Float) -> Argument { Argument(.floats([x, y, z])) }
        @usableFromInline static func _float4(_ x: Float, _ y: Float, _ z: Float, _ w: Float) -> Argument {
            Argument(.floats([x, y, z, w]))
        }

        public static func float<T>(_ x: T) -> Argument where T: BinaryFloatingPoint { _float(Float(x)) }
        public static func float2<T>(_ x: T, _ y: T) -> Argument where T: BinaryFloatingPoint { _float2(Float(x), Float(y)) }
        public static func float3<T>(_ x: T, _ y: T, _ z: T) -> Argument where T: BinaryFloatingPoint {
            _float3(Float(x), Float(y), Float(z))
        }
        public static func float4<T>(_ x: T, _ y: T, _ z: T, _ w: T) -> Argument where T: BinaryFloatingPoint {
            _float4(Float(x), Float(y), Float(z), Float(w))
        }
        public static func float2(_ point: CGPoint) -> Argument { _float2(Float(point.x), Float(point.y)) }
        public static func float2(_ size: CGSize) -> Argument { _float2(Float(size.width), Float(size.height)) }
        public static func float2(_ vector: CGVector) -> Argument { _float2(Float(vector.dx), Float(vector.dy)) }

        public static func floatArray(_ array: [Float]) -> Argument { Argument(.floatArray(array)) }
        public static var boundingRect: Argument { Argument(.boundingRect) }
        public static func color(_ color: Color) -> Argument { Argument(.colors([color], isArray: false)) }
        public static func colorArray(_ array: [Color]) -> Argument { Argument(.colors(array, isArray: true)) }
        public static func image(_ image: Image) -> Argument { Argument(.image(image)) }
        public static func data(_ data: Data) -> Argument { Argument(.data(data)) }
    }

    /// Why a shader can't be compiled.
    struct CompileError: LocalizedError {
        var function: String
        var errorDescription: String? { "The shader function “\(function)” can’t be compiled: Finch doesn’t run shaders." }
    }

    @available(OpenSwiftUI_v6_0, *)
    public func compile(as type: UsageType) async throws {
        throw CompileError(function: function.name)
    }

    @available(OpenSwiftUI_v6_0, *)
    public struct UsageType: Hashable, Sendable {
        enum Kind: Hashable { case shapeStyle, colorEffect, distortionEffect, layerEffect }
        var kind: Kind

        public static let shapeStyle = UsageType(kind: .shapeStyle)
        public static let colorEffect = UsageType(kind: .colorEffect)
        public static let distortionEffect = UsageType(kind: .distortionEffect)
        public static let layerEffect = UsageType(kind: .layerEffect)
    }
}

@available(OpenSwiftUI_v5_0, *)
extension Shader: ShapeStyle, PrimitiveShapeStyle {
    public typealias Resolved = Never

    nonisolated public func _apply(to shape: inout _ShapeStyle_Shape) {
        Color.clear._apply(to: &shape)
    }
}

/// A shader applied to a view's pixels, which are drawn as they are.
@available(OpenSwiftUI_v5_0, *)
public struct _ShaderFilterEffect: Sendable, ViewModifier, MultiViewModifier, PrimitiveViewModifier {
    var shader: Shader
    var maxSampleOffset: CGSize
    var isEnabled: Bool

    nonisolated public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        body(_Graph(), inputs)
    }

    public typealias Body = Never
}

@available(OpenSwiftUI_v5_0, *)
extension _ShaderFilterEffect: VisualEffect {
    public static func _makeVisualEffect(effect: _GraphValue<Self>, inputs: _ViewInputs,
                                         body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        body(_Graph(), inputs)
    }

    public typealias AnimatableData = EmptyAnimatableData
}

@available(OpenSwiftUI_v5_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension View {
    nonisolated public func colorEffect(_ shader: Shader, isEnabled: Bool = true) -> some View {
        modifier(_ShaderFilterEffect(shader: shader, maxSampleOffset: .zero, isEnabled: isEnabled))
    }

    nonisolated public func distortionEffect(_ shader: Shader, maxSampleOffset: CGSize, isEnabled: Bool = true) -> some View {
        modifier(_ShaderFilterEffect(shader: shader, maxSampleOffset: maxSampleOffset, isEnabled: isEnabled))
    }

    nonisolated public func layerEffect(_ shader: Shader, maxSampleOffset: CGSize, isEnabled: Bool = true) -> some View {
        modifier(_ShaderFilterEffect(shader: shader, maxSampleOffset: maxSampleOffset, isEnabled: isEnabled))
    }
}

@available(OpenSwiftUI_v5_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension VisualEffect {
    public func colorEffect(_ shader: Shader, isEnabled: Bool = true) -> some VisualEffect {
        combining(_ShaderFilterEffect(shader: shader, maxSampleOffset: .zero, isEnabled: isEnabled))
    }

    public func distortionEffect(_ shader: Shader, maxSampleOffset: CGSize, isEnabled: Bool = true) -> some VisualEffect {
        combining(_ShaderFilterEffect(shader: shader, maxSampleOffset: maxSampleOffset, isEnabled: isEnabled))
    }

    public func layerEffect(_ shader: Shader, maxSampleOffset: CGSize, isEnabled: Bool = true) -> some VisualEffect {
        combining(_ShaderFilterEffect(shader: shader, maxSampleOffset: maxSampleOffset, isEnabled: isEnabled))
    }
}
