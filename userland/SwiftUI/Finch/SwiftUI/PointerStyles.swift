// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The pointer over a view, to Apple's interface: AppKit's cursor of the same look, while the
// pointer is over the view.

import AppKit
public import DeveloperToolsSupport
public import SwiftUICore

@available(macOS 15.0, *)
@frozen
public enum FrameResizePosition: Int8, CaseIterable {
    case top
    case leading
    case bottom
    case trailing
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing
}

@available(macOS 15.0, *)
@frozen
public enum FrameResizeDirection: Int8, CaseIterable {
    case inward
    case outward

    @frozen
    public struct Set: OptionSet, Equatable, Hashable {
        public let rawValue: Int8

        public init(rawValue: Int8) { self.rawValue = rawValue }

        public static let inward = FrameResizeDirection.Set(.inward)
        public static let outward = FrameResizeDirection.Set(.outward)
        public static let all: FrameResizeDirection.Set = [.inward, .outward]

        public init(_ direction: FrameResizeDirection) { rawValue = 1 << direction.rawValue }
    }
}

@available(macOS 15.0, *)
public struct PointerStyle: Sendable {
    enum Kind: @unchecked Sendable {
        case system(@MainActor () -> NSCursor)
        case image(Image, UnitPoint)
    }

    var kind: Kind

    private init(_ cursor: @escaping @MainActor () -> NSCursor) { kind = .system(cursor) }
    private init(kind: Kind) { self.kind = kind }

    public static let `default` = PointerStyle { .arrow }
    public static let horizontalText = PointerStyle { .iBeam }
    public static let verticalText = PointerStyle { .iBeamCursorForVerticalLayout }
    public static let rectSelection = PointerStyle { .crosshair }
    public static let grabIdle = PointerStyle { .openHand }
    public static let grabActive = PointerStyle { .closedHand }
    public static let link = PointerStyle { .pointingHand }
    public static let zoomIn = PointerStyle { .zoomIn }
    public static let zoomOut = PointerStyle { .zoomOut }
    public static let columnResize = PointerStyle { .columnResize }

    public static func columnResize(directions: HorizontalDirection.Set) -> PointerStyle {
        PointerStyle {
            var native: NSHorizontalDirection.Set = []
            if directions.contains(.leading) { native.insert(.left) }
            if directions.contains(.trailing) { native.insert(.right) }
            return .columnResize(directions: native)
        }
    }

    public static let rowResize = PointerStyle { .rowResize }

    public static func rowResize(directions: VerticalDirection.Set) -> PointerStyle {
        PointerStyle {
            var native: NSVerticalDirection.Set = []
            if directions.contains(.up) { native.insert(.up) }
            if directions.contains(.down) { native.insert(.down) }
            return .rowResize(directions: native)
        }
    }

    public static func frameResize(position: FrameResizePosition, directions: FrameResizeDirection.Set = .all) -> PointerStyle {
        PointerStyle {
            let place: NSCursor.FrameResizePosition = switch position {
            case .top: .top
            case .leading: .left
            case .bottom: .bottom
            case .trailing: .right
            case .topLeading: .topLeft
            case .topTrailing: .topRight
            case .bottomLeading: .bottomLeft
            case .bottomTrailing: .bottomRight
            }
            var native: NSCursor.FrameResizeDirection.Set = []
            if directions.contains(.inward) { native.insert(.inward) }
            if directions.contains(.outward) { native.insert(.outward) }
            return .frameResize(position: place, directions: native)
        }
    }

    public static func image(_ image: Image, hotSpot: UnitPoint) -> PointerStyle { PointerStyle(kind: .image(image, hotSpot)) }

    public static func image(_ resource: ImageResource, hotSpot: UnitPoint) -> PointerStyle { .image(Image(resource), hotSpot: hotSpot) }

    @MainActor
    var cursor: NSCursor {
        switch kind {
        case let .system(cursor): return cursor()
        case let .image(image, hotSpot):
            guard let native = ImageRenderer(content: image).nsImage else { return .arrow }
            return NSCursor(image: native, hotSpot: NSPoint(x: native.size.width * hotSpot.x, y: native.size.height * hotSpot.y))
        }
    }
}

/// An AppKit view over the content that takes no clicks and has a cursor.
private struct _FinchCursorRegion: NSViewRepresentable {
    /// The style, or nil for none; hidden is no cursor at all.
    var style: PointerStyle?
    var hidden = false

    final class RegionView: NSView {
        var cursor: NSCursor?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func resetCursorRects() { if let cursor { addCursorRect(visibleRect, cursor: cursor) } }
    }

    func makeNSView(context: Context) -> RegionView { RegionView() }

    func updateNSView(_ view: RegionView, context: Context) {
        view.cursor = hidden ? NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero) : style?.cursor
        view.window?.invalidateCursorRects(for: view)
    }
}

@available(macOS 15.0, *)
extension View {
    nonisolated public func pointerStyle(_ style: PointerStyle?) -> some View { overlay(_FinchCursorRegion(style: style)) }

    nonisolated public func pointerVisibility(_ visibility: Visibility) -> some View {
        overlay(_FinchCursorRegion(style: nil, hidden: visibility == .hidden))
    }
}
