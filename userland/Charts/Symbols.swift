// SPDX-License-Identifier: MIT OR Apache-2.0
// Symbols. The basic shapes have rounded corners and look as large as each other: each fills
// about the area of the unit square that it is drawn for.
import SwiftUI

public protocol ChartSymbolShape: Shape {
    var perceptualUnitRect: CGRect { get }
}

private struct StrokedSymbol<Base: InsettableShape & ChartSymbolShape>: ChartSymbolShape {
    var base: Base
    var style: StrokeStyle

    nonisolated func path(in rect: CGRect) -> Path {
        let outline = base.inset(by: style.lineWidth / 2).path(in: rect)
        return outline.strokedPath(style)
    }

    var perceptualUnitRect: CGRect { base.perceptualUnitRect }
}

extension ChartSymbolShape where Self: InsettableShape {
    public func strokeBorder(lineWidth: CGFloat = 1) -> some ChartSymbolShape { strokeBorder(style: StrokeStyle(lineWidth: lineWidth)) }
    public func strokeBorder(style: StrokeStyle) -> some ChartSymbolShape { StrokedSymbol(base: self, style: style) }
}

@frozen public struct AnyChartSymbolShape: ChartSymbolShape {
    internal let storage: any ChartSymbolShape
    nonisolated public init(_ content: any ChartSymbolShape) { storage = (content as? AnyChartSymbolShape)?.storage ?? content }
    nonisolated public func path(in rect: CGRect) -> Path { storage.path(in: rect) }
    public var perceptualUnitRect: CGRect { storage.perceptualUnitRect }
}

/// The square around a circle of area 1, in the middle of the unit square.
private let circleOfUnitArea: CGRect = {
    let side = 2 / Double.pi.squareRoot()
    return CGRect(x: (1 - side) / 2, y: (1 - side) / 2, width: side, height: side)
}()

extension Circle: ChartSymbolShape {
    public var perceptualUnitRect: CGRect { circleOfUnitArea }
}

public struct BasicChartSymbolShape: ChartSymbolShape {
    enum Kind { case circle, square, triangle, diamond, pentagon, plus, cross, asterisk }
    let kind: Kind
    /// the width of an outline, for a symbol that is only one
    var outline: CGFloat?

    public var perceptualUnitRect: CGRect { circleOfUnitArea }

    nonisolated public func path(in rect: CGRect) -> Path {
        let whole = filled(in: rect)
        guard let outline else { return whole }
        var ring = whole
        let bounds = whole.boundingRect
        guard bounds.width > 2 * outline, bounds.height > 2 * outline else { return whole }
        // the inside is the shape that is the outline's width away from the edge everywhere
        ring.addPath(filled(in: rect, inset: outline).reversed(in: rect))
        return ring
    }

    public func strokeBorder(lineWidth: CGFloat = 1) -> some ChartSymbolShape { BasicChartSymbolShape(kind: kind, outline: lineWidth) }

    nonisolated func filled(in rect: CGRect, inset: CGFloat = 0) -> Path {
        let side = min(rect.width, rect.height), center = CGPoint(x: rect.midX, y: rect.midY)
        if kind == .circle { return Path(ellipseIn: CGRect(x: center.x - side / 2 + inset, y: center.y - side / 2 + inset, width: side - 2 * inset, height: side - 2 * inset)) }
        return Path { path in outline(&path, center, side, inset) }
    }
}

extension BasicChartSymbolShape {
    /// Straight sides between corners that are all rounded by the same radius.
    fileprivate nonisolated func outline(_ path: inout Path, _ center: CGPoint, _ side: CGFloat, _ inset: CGFloat) {
        let points = SymbolOutline.points(kind).map { CGPoint(x: center.x + $0.x * side, y: center.y + $0.y * side) }
        guard points.count > 2 else { return }
        let radius = SymbolOutline.radius * side
        // each side moved inwards, then the corners between them rounded
        let moved = inset == 0 ? points : SymbolOutline.offset(points, by: inset)
        for index in moved.indices {
            let corner = moved[index], before = moved[(index + moved.count - 1) % moved.count], after = moved[(index + 1) % moved.count]
            let convex = SymbolOutline.turn(before, corner, after) > 0
            let rounding = convex ? max(radius - inset, 0) : 0
            guard rounding > 0 else { if index == 0 { path.move(to: corner) } else { path.addLine(to: corner) }; continue }
            // begins in the middle of a side, so that every corner is rounded the same way
            if index == 0 { path.move(to: SymbolOutline.middle(before, corner)) }
            path.addArc(tangent1End: corner, tangent2End: after, radius: rounding)
        }
        path.closeSubpath()
    }
}

enum SymbolOutline {
    /// a part of the side of the square, as are the points
    static let radius = 0.124310

    static func points(_ kind: BasicChartSymbolShape.Kind) -> [CGPoint] {
        func polygon(_ count: Int, _ reach: Double) -> [CGPoint] {
            (0..<count).map { let angle = 2 * Double.pi * Double($0) / Double(count) - .pi / 2; return CGPoint(x: reach * cos(angle), y: reach * sin(angle)) }
        }
        /// arms of a width around the middle, meeting at inner corners
        func arms(_ count: Int, _ half: Double, _ reach: Double, _ start: Double) -> [CGPoint] {
            let inner = half / tan(.pi / Double(count))
            return (0..<count).flatMap { arm in
                let angle = 2 * Double.pi * Double(arm) / Double(count) + start
                return [(reach, -half), (reach, half), (inner, half)].map { CGPoint(x: $0.0 * cos(angle) - $0.1 * sin(angle), y: $0.0 * sin(angle) + $0.1 * cos(angle)) }
            }
        }
        switch kind {
        case .circle: return []
        case .square: let s = 0.4573231; return [CGPoint(x: -s, y: -s), CGPoint(x: s, y: -s), CGPoint(x: s, y: s), CGPoint(x: -s, y: s)]
        case .triangle:
            let half = 0.6366328, base = 0.48909, height = half * 3.0.squareRoot()
            return [CGPoint(x: 0, y: base - height), CGPoint(x: half, y: base), CGPoint(x: -half, y: base)]
        case .diamond: return polygon(4, 0.6013252)
        case .pentagon: return polygon(5, 0.59341).map { CGPoint(x: $0.x, y: $0.y + 0.04199) }
        case .plus: return arms(4, 0.187155, 0.569010, 0)
        case .cross: return arms(4, 0.187155, 0.582998, .pi / 4)
        case .asterisk: return arms(6, 0.14848, 0.583, -.pi / 2)
        }
    }

    static func turn(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat { (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x) }

    static func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

    static func offset(_ points: [CGPoint], by inset: CGFloat) -> [CGPoint] {
        points.indices.map { index in
            let before = points[(index + points.count - 1) % points.count], corner = points[index], after = points[(index + 1) % points.count]
            let u = CGVector(dx: corner.x - before.x, dy: corner.y - before.y), v = CGVector(dx: after.x - corner.x, dy: after.y - corner.y)
            let lu = hypot(u.dx, u.dy), lv = hypot(v.dx, v.dy)
            let a = CGPoint(x: before.x - u.dy / lu * inset, y: before.y + u.dx / lu * inset), b = CGPoint(x: corner.x - v.dy / lv * inset, y: corner.y + v.dx / lv * inset)
            let cross = u.dx * v.dy - u.dy * v.dx
            guard abs(cross) > 1e-12 else { return a }
            let t = ((b.x - a.x) * v.dy - (b.y - a.y) * v.dx) / cross
            return CGPoint(x: a.x + u.dx * t, y: a.y + u.dy * t)
        }
    }
}

extension Path {
    /// The same outline the other way round, so that it cuts a hole.
    func reversed(in rect: CGRect) -> Path {
        var starts: [CGPoint] = [], parts: [(CGPoint, (CGPoint, CGPoint)?)] = []
        forEach { element in
            switch element {
            case .move(let to): starts.append(to); parts.append((to, nil))
            case .line(let to): parts.append((to, nil))
            case .curve(let to, let one, let two): parts.append((to, (one, two)))
            case .quadCurve(let to, let control): parts.append((to, (control, control)))
            case .closeSubpath: break
            }
        }
        return Path { path in
            guard let last = parts.last else { return }
            path.move(to: last.0)
            for index in parts.indices.reversed().dropLast() {
                let to = parts[index - 1].0
                if let (one, two) = parts[index].1 { path.addCurve(to: to, control1: two, control2: one) } else { path.addLine(to: to) }
            }
            path.closeSubpath()
        }
    }
}

extension ChartSymbolShape where Self == BasicChartSymbolShape {
    public static var circle: BasicChartSymbolShape { .init(kind: .circle) }
    public static var square: BasicChartSymbolShape { .init(kind: .square) }
    public static var triangle: BasicChartSymbolShape { .init(kind: .triangle) }
    public static var diamond: BasicChartSymbolShape { .init(kind: .diamond) }
    public static var pentagon: BasicChartSymbolShape { .init(kind: .pentagon) }
    public static var plus: BasicChartSymbolShape { .init(kind: .plus) }
    public static var cross: BasicChartSymbolShape { .init(kind: .cross) }
    public static var asterisk: BasicChartSymbolShape { .init(kind: .asterisk) }
}
