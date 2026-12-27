// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Path operations upstream leaves out, as Apple's: rectangles with a radius for each corner, and
// parts of a path by length.

import Foundation
import OpenCoreGraphicsShims

extension Path {
    /// The outline Apple's draws: down the right side from the middle of its straight part, and
    /// round clockwise. Corners that don't fit give way: a pair may take half a side each, and
    /// either one what the other leaves.
    static func _finchUnevenRoundedRect(_ rect: CGRect, _ radii: RectangleCornerRadii, _ style: RoundedCornerStyle) -> Path {
        let rect = rect.standardized
        let (w, h) = (rect.width, rect.height)
        let asked = (tl: max(radii.topLeading, 0), tr: max(radii.topTrailing, 0),
                     bl: max(radii.bottomLeading, 0), br: max(radii.bottomTrailing, 0))
        func fit(_ radius: CGFloat, _ besides: CGFloat, _ below: CGFloat) -> CGFloat {
            min(radius, max(w / 2, w - besides), max(h / 2, h - below))
        }
        let tl = fit(asked.tl, asked.tr, asked.bl), tr = fit(asked.tr, asked.tl, asked.br)
        let bl = fit(asked.bl, asked.br, asked.tl), br = fit(asked.br, asked.bl, asked.tr)

        func round(_ radius: CGFloat) -> CGSize { CGSize(width: radius, height: radius) }
        return _finchRoundedRect(rect, tl: round(tl), tr: round(tr), bl: round(bl), br: round(br), style)
    }

    /// The outline for corners that fit, each with its radii across and down.
    static func _finchRoundedRect(_ rect: CGRect, tl: CGSize, tr: CGSize, bl: CGSize, br: CGSize, _ style: RoundedCornerStyle) -> Path {
        let (w, h) = (rect.width, rect.height)
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: (rect.minY + tr.height + rect.maxY - br.height) / 2))
        guard [tl, tr, bl, br].contains(where: { $0.width > 0 || $0.height > 0 }) else {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.closeSubpath()
            return path
        }

        // a corner seen from its point: `along` the side the outline comes by and `out` the one it
        // leaves by, with the radius and the room for each
        func corner(_ point: CGPoint, along: CGVector, _ r: CGFloat, _ before: CGFloat, out: CGVector, _ q: CGFloat, _ after: CGFloat) {
            func at(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
                CGPoint(x: point.x + along.dx * a + out.dx * b, y: point.y + along.dy * a + out.dy * b)
            }
            guard style == .continuous else {
                let control: CGFloat = 1 - 0.5522847498307936
                path.addLine(to: at(r, 0))
                path.addCurve(to: at(0, q), control1: at(r * control, 0), control2: at(0, q * control))
                return
            }
            // A continuous corner reaches 1.53 radii along a side; with less room it is squeezed
            // between that and one radius.
            func reach(_ radius: CGFloat, _ room: CGFloat) -> (start: CGFloat, first: CGFloat, second: CGFloat) {
                guard radius > 0 else { return (0, 0, 0) }
                let start = min(room, 1.528664945 * radius)
                let f = min(max((start / radius - 1) / 0.528664945, 0), 1)
                return (start, radius * (0.96 + f * 0.128492935), radius * (0.82 + f * 0.048406945))
            }
            let a = reach(r, before), b = reach(q, after)
            path.addLine(to: at(a.start, 0))
            path.addCurve(to: at(0.63149399 * r, 0.07491100 * q), control1: at(a.first, 0), control2: at(a.second, 0))
            path.addCurve(to: at(0.07491100 * r, 0.63149399 * q),
                          control1: at(0.37282392 * r, 0.16906013 * q), control2: at(0.16906013 * r, 0.37282392 * q))
            path.addCurve(to: at(0, b.start), control1: at(0, b.second), control2: at(0, b.first))
        }
        /// The part of a side a corner may use: by its share of the two radii.
        func room(_ radius: CGFloat, _ other: CGFloat, _ side: CGFloat) -> CGFloat {
            radius + other > 0 && 1.528664945 * (radius + other) > side ? side * radius / (radius + other) : .infinity
        }
        let up = CGVector(dx: 0, dy: -1), down = CGVector(dx: 0, dy: 1)
        let left = CGVector(dx: -1, dy: 0), right = CGVector(dx: 1, dy: 0)
        corner(CGPoint(x: rect.maxX, y: rect.maxY), along: up, br.height, room(br.height, tr.height, h),
               out: left, br.width, room(br.width, bl.width, w))
        corner(CGPoint(x: rect.minX, y: rect.maxY), along: right, bl.width, room(bl.width, br.width, w),
               out: up, bl.height, room(bl.height, tl.height, h))
        corner(CGPoint(x: rect.minX, y: rect.minY), along: down, tl.height, room(tl.height, bl.height, h),
               out: right, tl.width, room(tl.width, tr.width, w))
        corner(CGPoint(x: rect.maxX, y: rect.minY), along: left, tr.width, room(tr.width, tl.width, w),
               out: down, tr.height, room(tr.height, br.height, h))
        path.closeSubpath()
        return path
    }

    /// The part between two fractions of the path's length, closing lines counted.
    func _finchTrimmed(from: CGFloat, to: CGFloat) -> Path {
        enum Segment {
            case line(CGPoint, CGPoint)
            case curve(CGPoint, CGPoint, CGPoint, CGPoint)

            func point(_ t: CGFloat) -> CGPoint {
                switch self {
                case let .line(a, b): return mix(a, b, t)
                case let .curve(a, b, c, d):
                    let ab = mix(a, b, t), bc = mix(b, c, t), cd = mix(c, d, t)
                    return mix(mix(ab, bc, t), mix(bc, cd, t), t)
                }
            }
        }
        struct Measured {
            var segment: Segment
            var startsSubpath: Bool
            /// the lengths up to each of the points it is measured at
            var lengths: [CGFloat]
            var length: CGFloat { lengths.last! }

            func parameter(at length: CGFloat) -> CGFloat {
                guard let i = lengths.firstIndex(where: { $0 >= length }), i > 0 else { return length <= 0 ? 0 : 1 }
                return (CGFloat(i - 1) + (length - lengths[i - 1]) / (lengths[i] - lengths[i - 1])) / CGFloat(lengths.count - 1)
            }
        }
        var segments: [Measured] = []
        var start = CGPoint.zero, current = CGPoint.zero, begins = true
        func add(_ segment: Segment, to end: CGPoint) {
            var steps = 1
            if case .curve = segment { steps = 256 }
            var lengths: [CGFloat] = [0]
            var last = current
            for i in 1 ... steps {
                let next = i == steps ? end : segment.point(CGFloat(i) / CGFloat(steps))
                lengths.append(lengths[i - 1] + hypot(next.x - last.x, next.y - last.y))
                last = next
            }
            if lengths[steps] > 0 {
                segments.append(Measured(segment: segment, startsSubpath: begins, lengths: lengths))
                begins = false
            }
            current = end
        }
        forEach { element in
            switch element {
            case let .move(p): (start, current, begins) = (p, p, true)
            case let .line(p): add(.line(current, p), to: p)
            case let .quadCurve(p, c):
                add(.curve(current, mix(current, c, 2 / 3), mix(p, c, 2 / 3), p), to: p)
            case let .curve(p, c1, c2): add(.curve(current, c1, c2, p), to: p)
            case .closeSubpath:
                add(.line(current, start), to: start)
                begins = true
            }
        }
        let total = segments.reduce(0) { $0 + $1.length }
        let first = max(from, 0) * total, last = min(to, 1) * total
        var result = Path()
        var position: CGFloat = 0, drawing = false
        for part in segments {
            defer { position += part.length }
            let a = max(first - position, 0), b = min(last - position, part.length)
            guard b - a > 1e-9 * total else { continue }
            let t0 = part.parameter(at: a), t1 = b == part.length ? 1 : part.parameter(at: b)
            if !drawing || part.startsSubpath { result.move(to: part.segment.point(t0)) }
            drawing = true
            switch part.segment {
            case .line: result.addLine(to: part.segment.point(t1))
            case let .curve(p0, p1, p2, p3):
                // the polar form's values at the two ends are the part's control points
                func blossom(_ u: CGFloat, _ v: CGFloat, _ w: CGFloat) -> CGPoint {
                    let a = mix(p0, p1, u), b = mix(p1, p2, u), c = mix(p2, p3, u)
                    return mix(mix(a, b, v), mix(b, c, v), w)
                }
                result.addCurve(to: blossom(t1, t1, t1), control1: blossom(t0, t0, t1), control2: blossom(t0, t1, t1))
            }
        }
        return result
    }
}

private func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
    CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
}

// By their C names, as upstream's other path operations are.
@_silgen_name("CGPathCreateCopyOfLineByIntersectingPath")
func finchPathCreateCopyOfLineByIntersectingPath(_ path: CGPath, _ other: CGPath, _ evenOdd: Bool) -> CGPath?

@_silgen_name("CGPathCreateCopyOfLineBySubtractingPath")
func finchPathCreateCopyOfLineBySubtractingPath(_ path: CGPath, _ other: CGPath, _ evenOdd: Bool) -> CGPath?
