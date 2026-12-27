// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The user's accessibility display options, as the environment of hosting views' content: read
// from the workspace once, and again when it tells they changed. (What ImageRenderer draws has none.)

import AppKit
import SwiftUICore

@MainActor
enum _FinchDisplayOptions {
    private struct Options {
        var reduceMotion, reduceTransparency, differentiateWithoutColor, invertColors, increaseContrast: Bool

        @MainActor init() {
            let workspace = NSWorkspace.shared
            reduceMotion = workspace.accessibilityDisplayShouldReduceMotion
            reduceTransparency = workspace.accessibilityDisplayShouldReduceTransparency
            differentiateWithoutColor = workspace.accessibilityDisplayShouldDifferentiateWithoutColor
            invertColors = workspace.accessibilityDisplayShouldInvertColors
            increaseContrast = workspace.accessibilityDisplayShouldIncreaseContrast
        }
    }

    private static var current: Options = {
        _ = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                              object: nil, queue: nil) { _ in
            onMainThread {
                current = Options()
                HostingViewRegistry.shared.forEach { ($0 as? any _FinchDisplayOptionsUser)?._finchDisplayOptionsDidChange() }
            }
        }
        return Options()
    }()

    private nonisolated static func onMainThread(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(body) } else { DispatchQueue.main.async(execute: body) }
    }

    static func apply(to environment: inout EnvironmentValues) {
        environment._accessibilityReduceMotion = current.reduceMotion
        environment._accessibilityReduceTransparency = current.reduceTransparency
        environment._accessibilityDifferentiateWithoutColor = current.differentiateWithoutColor
        environment._accessibilityInvertColors = current.invertColors
        environment._accessibilityShowButtonShapes = current.increaseContrast
        environment._colorSchemeContrast = current.increaseContrast ? .increased : .standard
    }
}

extension View {
    /// The view with every option off, as images are drawn.
    nonisolated func _finchWithoutDisplayOptions() -> some View {
        environment(\._accessibilityReduceMotion, false)
            .environment(\._accessibilityReduceTransparency, false)
            .environment(\._accessibilityDifferentiateWithoutColor, false)
            .environment(\._accessibilityInvertColors, false)
            .environment(\._accessibilityShowButtonShapes, false)
            .environment(\._colorSchemeContrast, .standard)
    }
}

@MainActor
protocol _FinchDisplayOptionsUser: AnyObject {
    func _finchDisplayOptionsDidChange()
}

extension NSHostingView: _FinchDisplayOptionsUser {
    func _finchDisplayOptionsDidChange() { invalidateProperties(.environment) }
}
