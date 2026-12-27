// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The previews of a program's views, to Apple's interface: providers, and what they say about
// each preview (traits of the previewed views, read by `_allPreviews`).

public import DeveloperToolsSupport
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

@available(macOS 10.15, *)
public enum PreviewPlatform: Sendable {
    case iOS
    case macOS
    case tvOS
    case watchOS
}

@available(macOS 10.15, *)
public struct PreviewDevice: RawRepresentable, ExpressibleByStringLiteral, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral: String) { rawValue = stringLiteral }
}

@available(macOS 11.0, *)
public protocol PreviewContextKey {
    associatedtype Value
    static var defaultValue: Self.Value { get }
}

@available(macOS 11.0, *)
public protocol PreviewContext {
    subscript<Key>(key: Key.Type) -> Key.Value where Key: PreviewContextKey { get }
}

@available(macOS 12.0, *)
public struct InterfaceOrientation: CaseIterable, Identifiable, Equatable, Sendable {
    public let id: String

    public static var allCases: [InterfaceOrientation] { [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight] }

    public static let portrait = InterfaceOrientation(id: "portrait")
    public static let portraitUpsideDown = InterfaceOrientation(id: "portraitUpsideDown")
    public static let landscapeLeft = InterfaceOrientation(id: "landscapeLeft")
    public static let landscapeRight = InterfaceOrientation(id: "landscapeRight")
}

// MARK: - Traits

@usableFromInline
struct PreviewDeviceTraitKey: _ViewTraitKey {
    @inlinable static var defaultValue: PreviewDevice? { nil }
    @usableFromInline typealias Value = PreviewDevice?
}

@usableFromInline
struct PreviewLayoutTraitKey: _ViewTraitKey {
    @inlinable static var defaultValue: PreviewLayout { .device }
    @usableFromInline typealias Value = PreviewLayout
}

@usableFromInline
struct PreviewDisplayNameTraitKey: _ViewTraitKey {
    @inlinable static var defaultValue: String? { nil }
    @usableFromInline typealias Value = String?
}

@usableFromInline
struct PreviewContextTraitKey: _ViewTraitKey {
    @inlinable static var defaultValue: (any PreviewContext)? { nil }
    @usableFromInline typealias Value = (any PreviewContext)?
}

@usableFromInline
struct PreviewInterfaceOrientationTraitKey: _ViewTraitKey {
    @inlinable static var defaultValue: InterfaceOrientation { .portrait }
    @usableFromInline typealias Value = InterfaceOrientation
}

@available(*, unavailable) extension PreviewDeviceTraitKey: Sendable {}
@available(*, unavailable) extension PreviewLayoutTraitKey: Sendable {}
@available(*, unavailable) extension PreviewDisplayNameTraitKey: Sendable {}
@available(*, unavailable) extension PreviewContextTraitKey: Sendable {}
@available(*, unavailable) extension PreviewInterfaceOrientationTraitKey: Sendable {}

@available(macOS 10.15, *)
extension View {
    @inlinable
    nonisolated public func previewDevice(_ value: PreviewDevice?) -> some View { _trait(PreviewDeviceTraitKey.self, value) }

    @inlinable
    nonisolated public func previewLayout(_ value: PreviewLayout) -> some View { _trait(PreviewLayoutTraitKey.self, value) }

    @inlinable
    nonisolated public func previewDisplayName(_ value: String?) -> some View { _trait(PreviewDisplayNameTraitKey.self, value) }

    @available(macOS 11.0, *)
    @inlinable
    nonisolated public func previewContext<C>(_ value: C) -> some View where C: PreviewContext { _trait(PreviewContextTraitKey.self, value) }

    @available(macOS 12.0, *)
    nonisolated public func previewInterfaceOrientation(_ value: InterfaceOrientation) -> some View {
        _trait(PreviewInterfaceOrientationTraitKey.self, value)
    }
}

// MARK: - Providers

@available(macOS 10.15, *)
public protocol _PreviewProviderLocator {
    static var previewProviders: [any _PreviewProvider.Type] { get }
}

@available(macOS 10.15, *)
@preconcurrency
@MainActor
public protocol _PreviewProvider {
    @MainActor @preconcurrency static var _previews: Any { get }
    @MainActor @preconcurrency static var _platform: PreviewPlatform? { get }
}

@available(macOS 10.15, *)
@preconcurrency
@MainActor
public protocol PreviewProvider: _PreviewProvider {
    associatedtype Previews: View
    @ViewBuilder @preconcurrency @MainActor static var previews: Self.Previews { get }
    @preconcurrency @MainActor static var platform: PreviewPlatform? { get }
}

@available(macOS 10.15, *)
extension PreviewProvider {
    @MainActor @preconcurrency public static var platform: PreviewPlatform? { nil }
    @MainActor @preconcurrency public static var _previews: Any { previews }
    @MainActor @preconcurrency public static var _platform: PreviewPlatform? { platform }
}

@available(macOS 10.15, *)
public struct _Preview {
    public let id: Int
    public let contentType: String
    var _content: AnyView
    var traits: _FinchPreviewTraits

    public var content: AnyView { _content }
    public var context: (any PreviewContext)? { traits.context }
    public var displayName: String? { traits.name }
    public var device: PreviewDevice? { traits.device }
    public var layout: PreviewLayout { traits.layout }
    @available(macOS 12.0, *)
    public var interfaceOrientation: InterfaceOrientation { traits.orientation }
}

@available(*, unavailable) extension _Preview: Sendable {}

/// What the trait modifiers on a previewed view's outside say.
struct _FinchPreviewTraits {
    var context: (any PreviewContext)?
    var name: String?
    var device: PreviewDevice?
    var layout = PreviewLayout.device
    var orientation = InterfaceOrientation.portrait
}

/// The views of a builder's result, those of its groups too.
private func _finchFlattened(_ content: Any) -> [any View] {
    if let views = content as? any _FinchViewSequence { return views._finchViews.flatMap(_finchFlattened) }
    return (content as? any View).map { [$0] } ?? []
}

/// A view with a trait written on it, to look for the previews' traits without a graph.
private protocol _FinchPreviewModified {
    func collect(_ traits: inout _FinchPreviewTraits)
}

extension ModifiedContent: _FinchPreviewModified {
    fileprivate func collect(_ traits: inout _FinchPreviewTraits) {
        (content as? any _FinchPreviewModified)?.collect(&traits)
        switch modifier {
        case let m as _TraitWritingModifier<PreviewDeviceTraitKey>: traits.device = m.value
        case let m as _TraitWritingModifier<PreviewLayoutTraitKey>: traits.layout = m.value
        case let m as _TraitWritingModifier<PreviewDisplayNameTraitKey>: traits.name = m.value
        case let m as _TraitWritingModifier<PreviewContextTraitKey>: traits.context = m.value
        case let m as _TraitWritingModifier<PreviewInterfaceOrientationTraitKey>: traits.orientation = m.value
        default: break
        }
    }
}

@available(macOS 10.15, *)
extension _PreviewProvider {
    /// Each view the provider previews.
    @MainActor
    @preconcurrency
    public static var _allPreviews: [_Preview] {
        _finchFlattened(_previews).enumerated().map { index, view in
            var traits = _FinchPreviewTraits()
            (view as? any _FinchPreviewModified)?.collect(&traits)
            return _Preview(id: index, contentType: "Element", _content: AnyView(view), traits: traits)
        }
    }
}

// MARK: - The Preview macro's

@available(macOS 14.0, *)
@_silgen_name("_FinchMakePreview")
private func makePreview(name: String?, content: (any Sendable)?) -> DeveloperToolsSupport.Preview

@available(macOS 14.0, *)
@_silgen_name("_FinchMakePreviewTrait")
private func makePreviewTrait(name: String) -> PreviewTrait<DeveloperToolsSupport.Preview.ViewTraits>

private struct _FinchPreviewBody: @unchecked Sendable {
    var body: @MainActor () -> any View
    var traits: [PreviewTrait<DeveloperToolsSupport.Preview.ViewTraits>]
}

@available(macOS 14.0, *)
extension DeveloperToolsSupport.Preview {
    @MainActor
    public init(_ name: String? = nil, traits: PreviewTrait<DeveloperToolsSupport.Preview.ViewTraits>...,
                body: @escaping @MainActor () -> any View) {
        self = makePreview(name: name, content: _FinchPreviewBody(body: body, traits: traits))
    }
}

/// What previews share: a context made once for all of them, and a modifier with it.
@available(macOS 15.0, *)
@MainActor
public protocol PreviewModifier {
    associatedtype Context = Void
    associatedtype Body: View
    typealias Content = PreviewModifierContent
    @MainActor static func makeSharedContext() async throws -> Self.Context
    @ViewBuilder @MainActor func body(content: Self.Content, context: Self.Context) -> Self.Body
}

@available(macOS 15.0, *)
extension PreviewModifier where Self.Context == () {
    @MainActor public static func makeSharedContext() async throws -> Self.Context { () }
}

/// The preview a modifier is given.
@available(macOS 15.0, *)
public struct PreviewModifierContent: ViewAlias {
    public typealias Body = Never
    init() {}
}

@available(*, unavailable) extension PreviewModifierContent: Sendable {}

@available(macOS 15.0, *)
extension PreviewTrait where T == DeveloperToolsSupport.Preview.ViewTraits {
    @MainActor
    public static func modifier(_ modifier: some PreviewModifier) -> PreviewTrait<T> {
        makePreviewTrait(name: "modifier(\(modifier))")
    }
}
