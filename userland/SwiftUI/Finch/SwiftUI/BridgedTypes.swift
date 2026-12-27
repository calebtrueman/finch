// SPDX-License-Identifier: MIT OR Apache-2.0
//
// AppKit's and Foundation's types to and from SwiftUI's: control sizes, activities' payloads, and changes run in an AppKit animation.

public import AppKit
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly) import SwiftUICore

@available(macOS 26.0, *)
extension NSControl.ControlSize {
    public init?(_ controlSize: ControlSize) {
        switch controlSize {
        case .mini: self = .mini
        case .small: self = .small
        case .regular: self = .regular
        case .large: self = .large
        case .extraLarge: self = .extraLarge
        @unknown default: return nil
        }
    }
}

@available(macOS 26.0, *)
extension ControlSize {
    public init(_ nsControlSize: NSControl.ControlSize) {
        switch nsControlSize {
        case .mini: self = .mini
        case .small: self = .small
        case .large: self = .large
        case .extraLarge: self = .extraLarge
        default: self = .regular
        }
    }
}

@available(macOS 11.0, *)
extension NSUserActivity {
    public enum TypedPayloadError: Error {
        case invalidContent
        case encodingError
    }

    /// Keeps a value's coded fields in `userInfo`.
    public func setTypedPayload<T>(_ payload: T) throws where T: Decodable, T: Encodable {
        guard let data = try? JSONEncoder().encode(payload),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TypedPayloadError.encodingError }
        userInfo = fields
    }

    public func typedPayload<T>(_ type: T.Type) throws -> T where T: Decodable, T: Encodable {
        guard let userInfo, JSONSerialization.isValidJSONObject(userInfo) else { throw TypedPayloadError.invalidContent }
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: userInfo))
    }
}

private struct DismissBehaviorKey: TransactionKey {
    static let defaultValue = DismissBehavior.interactive
}

@available(macOS 14.0, *)
extension Transaction {
    /// How a window being dismissed treats what it was asked to guard.
    public var dismissBehavior: DismissBehavior {
        get { self[DismissBehaviorKey.self] }
        set { self[DismissBehaviorKey.self] = newValue }
    }
}

@available(macOS 10.15, *)
extension GridItem.Size: Equatable {
    public static func == (a: GridItem.Size, b: GridItem.Size) -> Bool {
        switch (a, b) {
        case let (.fixed(a), .fixed(b)): a == b
        case let (.flexible(a, b), .flexible(c, d)), let (.adaptive(a, b), .adaptive(c, d)): a == c && b == d
        default: false
        }
    }
}

@available(macOS 10.15, *)
extension GridItem: Equatable {
    public static func == (a: GridItem, b: GridItem) -> Bool {
        a.size == b.size && a.spacing == b.spacing && a.alignment == b.alignment
    }
}

@available(macOS 15.0, *)
extension NSAnimationContext {
    /// Runs changes to AppKit's views in an animation as long as this one. (Its curve is
    /// AppKit's own: a group has one cubic timing function, which a spring isn't.)
    public static func animate(_ animation: Animation, changes: () -> Void, completion: (() -> Void)? = nil) {
        // how long the animation takes from 0 to 1, by running it
        var context = AnimationContext<Double>(environment: Attribute<EnvironmentValues>?.none)
        var time = 0.0
        while time < 30, animation.animate(value: 1, time: time, context: &context) != nil { time += 1.0 / 120 }
        runAnimationGroup({ group in
            group.duration = time
            group.allowsImplicitAnimation = true
            changes()
        }, completionHandler: completion)
    }
}
