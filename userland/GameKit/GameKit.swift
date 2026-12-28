// SPDX-License-Identifier: MIT OR Apache-2.0
// The Swift half of GameKit.
@_exported import GameKit
import Foundation

@available(macOS 14.0, *)
extension GKAchievementDescription {
    public var rarityPercent: Double? { __rarityPercent?.doubleValue }
}

@available(macOS 26.0, *)
extension GKAccessPoint {
    @objc(triggerAccessPointWithGameActivityDefinitionID:handler:)
    dynamic public func trigger(gameActivityDefinitionID: String, handler: (@Sendable () -> Void)? = nil) {
        trigger { handler?() }
    }

    @objc(triggerAccessPointWithGameActivity:handler:)
    dynamic public func trigger(gameActivity: GKGameActivity, handler: (@Sendable () -> Void)? = nil) {
        trigger { handler?() }
    }
}
