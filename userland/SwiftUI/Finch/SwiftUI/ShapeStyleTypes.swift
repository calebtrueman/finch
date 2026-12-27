// SPDX-License-Identifier: MIT OR Apache-2.0
//
// System shape styles, in the Mac's colours for each colour scheme.

@_spi(ForOpenSwiftUIOnly) import SwiftUICore

@available(macOS 14.0, *)
@frozen
public struct FillShapeStyle: ShapeStyle {
    public init() {}

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        _FinchFillLevels()._apply(to: &shape)
    }

    public typealias Resolved = Never
}

@available(macOS 14.0, *)
@frozen
public struct PlaceholderTextShapeStyle: ShapeStyle {
    public init() {}

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        HierarchicalShapeStyle.secondary._apply(to: &shape)
    }

    public typealias Resolved = Never
}

@available(macOS 14.0, *)
@frozen
public struct LinkShapeStyle: ShapeStyle {
    public init() {}

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        Color(light: 0x0068DA, dark: 0x419CFF)._apply(to: &shape)
    }

    public typealias Resolved = Never
}

@available(macOS 12.0, *)
public struct SelectionShapeStyle: ShapeStyle {
    public init() {}

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        Color(light: 0xDCDCDC, dark: 0x464646)._apply(to: &shape)
    }

    @available(macOS 14.0, *)
    public typealias Resolved = Never
}

@available(macOS 14.0, *)
@frozen
public struct WindowBackgroundShapeStyle: ShapeStyle {
    public init() {}

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        BackgroundStyle()._apply(to: &shape)
    }

    public typealias Resolved = Never
}

@available(macOS 14.0, *)
extension ShapeStyle where Self == FillShapeStyle {
    public static var fill: FillShapeStyle { .init() }
}

@available(macOS 14.0, *)
extension ShapeStyle where Self == PlaceholderTextShapeStyle {
    public static var placeholder: PlaceholderTextShapeStyle { .init() }
}

@available(macOS 14.0, *)
extension ShapeStyle where Self == LinkShapeStyle {
    public static var link: LinkShapeStyle { .init() }
}

@available(macOS 12.0, *)
extension ShapeStyle where Self == SelectionShapeStyle {
    public static var selection: SelectionShapeStyle { .init() }
}

@available(macOS 14.0, *)
extension ShapeStyle where Self == WindowBackgroundShapeStyle {
    public static var windowBackground: WindowBackgroundShapeStyle { .init() }
}
