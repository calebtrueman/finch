// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Navigation transitions. macOS has only the automatic one, which this names; a matched source is
// kept for the zoom other systems have, and is its view as it is.

public import SwiftUICore

@available(macOS 15.0, *)
public protocol NavigationTransition {
    func _outputs(for inputs: _NavigationTransitionInputs) -> _NavigationTransitionOutputs
}

@available(macOS 15.0, *)
public struct _NavigationTransitionInputs {}
@available(*, unavailable) extension _NavigationTransitionInputs: Sendable {}

@available(macOS 15.0, *)
public struct _NavigationTransitionOutputs {}
@available(*, unavailable) extension _NavigationTransitionOutputs: Sendable {}

@available(macOS 15.0, *)
public struct AutomaticNavigationTransition: NavigationTransition {
    public func _outputs(for inputs: _NavigationTransitionInputs) -> _NavigationTransitionOutputs { .init() }
}

@available(*, unavailable) extension AutomaticNavigationTransition: Sendable {}

@available(macOS 15.0, *)
extension NavigationTransition where Self == AutomaticNavigationTransition {
    public static var automatic: AutomaticNavigationTransition { .init() }
}

@available(macOS 15.0, *)
public protocol MatchedTransitionSourceConfiguration {
    func _update(configuration: inout _ResolvedMatchedTransitionSourceConfiguration)
}

@available(macOS 15.0, *)
public struct _ResolvedMatchedTransitionSourceConfiguration {
    var clipShape: RoundedRectangle?
    var background: Color?
    var shadow: (color: Color, radius: CGFloat, offset: CGSize)?
}

@available(*, unavailable) extension _ResolvedMatchedTransitionSourceConfiguration: Sendable {}

@available(macOS 15.0, *)
public struct EmptyMatchedTransitionSourceConfiguration: MatchedTransitionSourceConfiguration {
    public func _update(configuration: inout _ResolvedMatchedTransitionSourceConfiguration) {}
}

@available(*, unavailable) extension EmptyMatchedTransitionSourceConfiguration: Sendable {}

@available(macOS 15.0, *)
private struct ChangedConfiguration<Base: MatchedTransitionSourceConfiguration>: MatchedTransitionSourceConfiguration {
    var base: Base
    var change: (inout _ResolvedMatchedTransitionSourceConfiguration) -> Void

    func _update(configuration: inout _ResolvedMatchedTransitionSourceConfiguration) {
        base._update(configuration: &configuration)
        change(&configuration)
    }
}

@available(macOS 15.0, *)
extension MatchedTransitionSourceConfiguration {
    public func shadow(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat, x: CGFloat = 0,
                       y: CGFloat = 0) -> some MatchedTransitionSourceConfiguration {
        ChangedConfiguration(base: self) { $0.shadow = (color, radius, CGSize(width: x, height: y)) }
    }

    public func clipShape(_ shape: RoundedRectangle) -> some MatchedTransitionSourceConfiguration {
        ChangedConfiguration(base: self) { $0.clipShape = shape }
    }

    public func background(_ style: Color) -> some MatchedTransitionSourceConfiguration {
        ChangedConfiguration(base: self) { $0.background = style }
    }
}

extension View {
    @available(macOS 15.0, *)
    nonisolated public func navigationTransition(_ style: some NavigationTransition) -> some View { self }

    @available(macOS 15.0, *)
    nonisolated public func matchedTransitionSource(id: some Hashable, in namespace: Namespace.ID) -> some View { self }

    @available(macOS 15.0, *)
    nonisolated public func matchedTransitionSource(id: some Hashable, in namespace: Namespace.ID,
                                                    configuration: (EmptyMatchedTransitionSourceConfiguration) -> some MatchedTransitionSourceConfiguration) -> some View {
        self
    }
}

@available(macOS 26.0, *)
extension ToolbarContent {
    nonisolated public func matchedTransitionSource(id: some Hashable, in namespace: Namespace.ID) -> some ToolbarContent { self }
}

@available(macOS 26.0, *)
extension CustomizableToolbarContent {
    nonisolated public func matchedTransitionSource(id: some Hashable, in namespace: Namespace.ID) -> some CustomizableToolbarContent { self }
}
