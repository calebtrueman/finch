// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Where a scroll view is or is asked to go, to Apple's interface.

public import OpenCoreGraphicsShims

@available(macOS 15.0, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
public extension ScrollPosition {
    init<ID>(id: ID, anchor: UnitPoint? = nil) where ID: Hashable & Sendable {
        self.init(idType: ID.self)
        scrollTo(id: id, anchor: anchor)
    }

    init<ID>(idType: ID.Type = Never.self) where ID: Hashable & Sendable {
        self.init()
        _idType = ObjectIdentifier(ID.self)
    }

    init<ID>(idType: ID.Type = Never.self, edge: Edge) where ID: Hashable & Sendable {
        self.init(idType: idType)
        scrollTo(edge: edge)
    }

    init<ID>(idType: ID.Type = Never.self, point: CGPoint) where ID: Hashable & Sendable {
        self.init(idType: idType)
        scrollTo(point: point)
    }

    init<ID>(idType: ID.Type = Never.self, x: CGFloat, y: CGFloat) where ID: Hashable & Sendable {
        self.init(idType: idType)
        scrollTo(x: x, y: y)
    }

    init<ID>(idType: ID.Type = Never.self, x: CGFloat) where ID: Hashable & Sendable {
        self.init(idType: idType)
        scrollTo(x: x)
    }

    init<ID>(idType: ID.Type = Never.self, y: CGFloat) where ID: Hashable & Sendable {
        self.init(idType: idType)
        scrollTo(y: y)
    }

    mutating func scrollTo<ID>(id: ID, anchor: UnitPoint? = nil) where ID: Hashable & Sendable {
        _finchScrollTo(id: id, anchor: anchor)
    }

    // (scrollPosition(id:anchor:) takes any Hashable ID, as Apple's does)
    package mutating func _finchScrollTo<ID>(id: ID, anchor: UnitPoint?) where ID: Hashable {
        _viewID = AnyHashable(id)
        _idType = ObjectIdentifier(ID.self)
        _edge = nil
        _point = nil
        _x = nil
        _y = nil
        _anchor = anchor
        _isPositionedByUser = false
    }

    mutating func scrollTo(edge: Edge) {
        _viewID = nil
        _edge = edge
        _point = nil
        _x = nil
        _y = nil
        _anchor = nil
        _isPositionedByUser = false
    }

    mutating func scrollTo(point: CGPoint) {
        _viewID = nil
        _edge = nil
        _point = point
        _x = point.x
        _y = point.y
        _anchor = nil
        _isPositionedByUser = false
    }

    mutating func scrollTo(x: CGFloat, y: CGFloat) {
        _viewID = nil
        _edge = nil
        _point = nil
        _x = x
        _y = y
        _anchor = nil
        _isPositionedByUser = false
    }

    mutating func scrollTo(x: CGFloat) {
        _viewID = nil
        _edge = nil
        _point = nil
        _x = x
        _y = nil
        _anchor = nil
        _isPositionedByUser = false
    }

    mutating func scrollTo(y: CGFloat) {
        _viewID = nil
        _edge = nil
        _point = nil
        _x = nil
        _y = y
        _anchor = nil
        _isPositionedByUser = false
    }

    var isPositionedByUser: Bool {
        get { _isPositionedByUser }
        set { _isPositionedByUser = newValue }
    }

    var edge: Edge? { _edge }

    var point: CGPoint? {
        if let _point { return _point }
        guard _x != nil || _y != nil else { return nil }
        return CGPoint(x: _x ?? 0, y: _y ?? 0)
    }

    @available(macOS 26.0, *)
    var x: CGFloat? { _x ?? _point?.x }

    @available(macOS 26.0, *)
    var y: CGFloat? { _y ?? _point?.y }

    var viewID: (any Hashable & Sendable)? {
        guard let id = _viewID?.base else { return nil }
        return id as! (any Hashable & Sendable)
    }

    func viewID<ID>(type: ID.Type) -> ID? where ID: Hashable & Sendable {
        _viewID?.base as? ID
    }

    package mutating func _finchSetIDType<ID>(_ type: ID.Type) where ID: Hashable {
        _idType = ObjectIdentifier(type)
    }

    package func _finchViewID<ID>(type: ID.Type) -> ID? where ID: Hashable {
        _viewID?.base as? ID
    }

    package mutating func _finchSetVisibleID(_ id: AnyHashable) {
        _viewID = id
        _edge = nil
        _point = nil
        _x = nil
        _y = nil
        _anchor = nil
        _isPositionedByUser = true
    }
}

@available(macOS 15.0, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension ScrollPosition: Equatable {
    public static func == (lhs: ScrollPosition, rhs: ScrollPosition) -> Bool {
        lhs._viewID == rhs._viewID && lhs._idType == rhs._idType && lhs._edge == rhs._edge &&
            lhs._point == rhs._point && lhs._x == rhs._x && lhs._y == rhs._y &&
            lhs._anchor == rhs._anchor && lhs._isPositionedByUser == rhs._isPositionedByUser
    }
}
