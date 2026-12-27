// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Drawing groups, symbols' variable-value mode, and rounded rectangular shapes, to Apple's
// interface (GraphicsContext itself: GraphicsContextFinch.swift, text renderers:
// TextRenderers.swift). A drawing group is the view itself (Finch already draws views through
// CoreGraphics).

public import Foundation
import OpenAttributeGraphShims
public import OpenCoreGraphicsShims

// MARK: - Drawing groups

@available(OpenSwiftUI_v1_0, *)
extension View {
    nonisolated public func drawingGroup(opaque: Bool = false, colorMode: ColorRenderingMode = .nonLinear) -> some View {
        self
    }
}

// MARK: - Symbols' variable values

@available(OpenSwiftUI_v7_0, *)
public struct SymbolVariableValueMode: Equatable, Sendable {
    let isDraw: Bool
    public static let color = SymbolVariableValueMode(isDraw: false)
    public static let draw = SymbolVariableValueMode(isDraw: true)
    public static func == (a: SymbolVariableValueMode, b: SymbolVariableValueMode) -> Bool { a.isDraw == b.isDraw }
}
