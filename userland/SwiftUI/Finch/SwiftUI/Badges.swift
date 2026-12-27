// SPDX-License-Identifier: MIT OR Apache-2.0
//
// badge and badgeProminence, to Apple's interface: a view's badge is a trait that a list
// draws at the trailing end of the row; anywhere else it shows nothing, as Apple's.

public import Foundation
public import SwiftUICore

@available(macOS 14.0, *)
public struct BadgeProminence: Hashable, Sendable {
    enum Guts { case decreased, standard, increased }
    var guts: Guts

    public static let decreased = BadgeProminence(guts: .decreased)
    public static let standard = BadgeProminence(guts: .standard)
    public static let increased = BadgeProminence(guts: .increased)
}

private struct _FinchBadgeProminenceKey: EnvironmentKey {
    static var defaultValue: BadgeProminence { .standard }
}

@available(macOS 14.0, *)
extension EnvironmentValues {
    public var badgeProminence: BadgeProminence {
        get { self[_FinchBadgeProminenceKey.self] }
        set { self[_FinchBadgeProminenceKey.self] = newValue }
    }
}

struct _FinchBadge {
    var text: Text
    var prominence: BadgeProminence
}

struct _FinchBadgeTraitKey: _ViewTraitKey {
    static var defaultValue: _FinchBadge? { nil }
}

/// Writes the badge with the prominence in force where the badge is.
private struct _FinchBadgeModifier: ViewModifier {
    var text: Text?
    @Environment(\.badgeProminence) private var prominence

    func body(content: Content) -> some View {
        content._trait(_FinchBadgeTraitKey.self, text.map { _FinchBadge(text: $0, prominence: prominence) })
    }
}

/// The badge as a row shows it.
struct _FinchBadgeView: View {
    var badge: _FinchBadge

    var body: some View {
        switch badge.prominence.guts {
        case .decreased: badge.text.foregroundStyle(.tertiary)
        case .standard: badge.text.foregroundStyle(.secondary)
        case .increased:
            badge.text.font(.subheadline).foregroundStyle(Color.white).padding(.horizontal, 6).padding(.vertical, 1)
                .background(Color.red, in: Capsule())
        }
    }
}

@available(macOS 12.0, *)
extension View {
    /// A badge with a count; none for zero.
    nonisolated public func badge(_ count: Int) -> some View {
        modifier(_FinchBadgeModifier(text: count == 0 ? nil : Text(count, format: .number)))
    }

    nonisolated public func badge(_ label: Text?) -> some View {
        modifier(_FinchBadgeModifier(text: label))
    }

    nonisolated public func badge(_ key: LocalizedStringKey?) -> some View {
        modifier(_FinchBadgeModifier(text: key.map { Text($0) }))
    }

    @_disfavoredOverload
    nonisolated public func badge(_ resource: LocalizedStringResource?) -> some View {
        modifier(_FinchBadgeModifier(text: resource.map { Text($0) }))
    }

    @_disfavoredOverload
    nonisolated public func badge<S>(_ label: S?) -> some View where S: StringProtocol {
        modifier(_FinchBadgeModifier(text: label.map { Text($0) }))
    }

    @available(macOS 14.0, *)
    @inlinable
    nonisolated public func badgeProminence(_ prominence: BadgeProminence) -> some View {
        environment(\.badgeProminence, prominence)
    }
}
