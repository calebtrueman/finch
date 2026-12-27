// SPDX-License-Identifier: MIT OR Apache-2.0
//
// ScrollPosition, to Apple's interface. Identified children report their frames into the
// scroll view; an ID, edge or point update moves that scroll view, and user scrolling updates
// the bound position to the first visible identified child.

import Foundation
import SwiftUICore

@available(macOS 15.0, *)
public struct ScrollAnchorRole: Hashable, Sendable {
    private enum Kind: Hashable, Sendable { case initialOffset, sizeChanges, alignment }
    private var kind: Kind

    private init(_ kind: Kind) { self.kind = kind }

    public static var initialOffset: Self { .init(.initialOffset) }
    public static var sizeChanges: Self { .init(.sizeChanges) }
    public static var alignment: Self { .init(.alignment) }

    fileprivate var finchRole: _FinchScrollAnchorRole {
        switch kind {
        case .initialOffset: .initialOffset
        case .sizeChanges: .sizeChanges
        case .alignment: .alignment
        }
    }
}

enum _FinchScrollAnchorRole: Hashable {
    case initialOffset, sizeChanges, alignment
}

private struct _FinchScrollPositionKey: EnvironmentKey {
    static var defaultValue: Binding<ScrollPosition>? { nil }
}

private struct _FinchScrollPositionAnchorKey: EnvironmentKey {
    static var defaultValue: UnitPoint? { nil }
}

private struct _FinchScrollClipDisabledKey: EnvironmentKey {
    static var defaultValue = false
}

private struct _FinchDefaultScrollAnchorKey: EnvironmentKey {
    static var defaultValue: UnitPoint? { nil }
}

private struct _FinchDefaultScrollAnchorRolesKey: EnvironmentKey {
    static var defaultValue: [_FinchScrollAnchorRole: UnitPoint] { [:] }
}

extension EnvironmentValues {
    var _finchScrollPosition: Binding<ScrollPosition>? {
        get { self[_FinchScrollPositionKey.self] }
        set { self[_FinchScrollPositionKey.self] = newValue }
    }

    var _finchScrollPositionAnchor: UnitPoint? {
        get { self[_FinchScrollPositionAnchorKey.self] }
        set { self[_FinchScrollPositionAnchorKey.self] = newValue }
    }

    var _finchScrollClipDisabled: Bool {
        get { self[_FinchScrollClipDisabledKey.self] }
        set { self[_FinchScrollClipDisabledKey.self] = newValue }
    }

    var _finchDefaultScrollAnchor: UnitPoint? {
        get { self[_FinchDefaultScrollAnchorKey.self] }
        set { self[_FinchDefaultScrollAnchorKey.self] = newValue }
    }

    var _finchDefaultScrollAnchors: [_FinchScrollAnchorRole: UnitPoint] {
        get { self[_FinchDefaultScrollAnchorRolesKey.self] }
        set { self[_FinchDefaultScrollAnchorRolesKey.self] = newValue }
    }
}

extension View {
    nonisolated public func scrollPosition(_ position: Binding<ScrollPosition>, anchor: UnitPoint? = nil) -> some View {
        environment(\._finchScrollPosition, position)
            .environment(\._finchScrollPositionAnchor, anchor)
    }

    nonisolated public func scrollPosition<ID>(id: Binding<ID?>, anchor: UnitPoint? = nil) -> some View
        where ID: Hashable {
        let position = Binding<ScrollPosition>(get: {
            var value = ScrollPosition()
            value._finchSetIDType(ID.self)
            if let id = id.wrappedValue { value._finchScrollTo(id: id, anchor: anchor) }
            return value
        }, set: { value in
            id.wrappedValue = value._finchViewID(type: ID.self)
        })
        return scrollPosition(position, anchor: anchor)
    }

    nonisolated public func scrollTargetLayout(isEnabled: Bool = true) -> some View {
        environment(\._finchReportsScrollTargets, isEnabled)
            .preference(key: _FinchHasScrollTargetLayoutKey.self, value: isEnabled)
    }

    nonisolated public func scrollClipDisabled(_ disabled: Bool = true) -> some View {
        environment(\._finchScrollClipDisabled, disabled)
    }

    @available(macOS 14.0, *)
    nonisolated public func defaultScrollAnchor(_ anchor: UnitPoint?) -> some View {
        environment(\._finchDefaultScrollAnchor, anchor)
    }

    @available(macOS 15.0, *)
    nonisolated public func defaultScrollAnchor(_ anchor: UnitPoint?, for role: ScrollAnchorRole) -> some View {
        transformEnvironment(\._finchDefaultScrollAnchors) { anchors in
            if let anchor {
                anchors[role.finchRole] = anchor
            } else {
                anchors.removeValue(forKey: role.finchRole)
            }
        }
    }
}
