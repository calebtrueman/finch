/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Path operations Skia's path ops don't have: the parts of a path's lines inside or
 * outside another path's area, and a path's separate components.
 */
#include "CGPathInternal.h"
#include <algorithm>
#include <math.h>
#include <vector>

namespace {

/* A segment as a Bezier curve of degree 1 to 3. */
struct Curve {
    int degree;
    CGPoint p[4];
};

struct Subpath {
    std::vector<Curve> curves;
    CGPoint start;
    bool closed;
};

}  // namespace

static CGPoint
mix(CGPoint a, CGPoint b, double t)
{
    double x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t;
    return CGPointMake(fabs(x) < 1e-12 ? 0 : x, fabs(y) < 1e-12 ? 0 : y); /* (rounding left over at an axis) */
}

static CGPoint
at(const Curve &c, double t)
{
    CGPoint q[4];
    std::copy(c.p, c.p + 4, q);
    for (int n = c.degree; n > 0; n--)
        for (int i = 0; i < n; i++)
            q[i] = mix(q[i], q[i + 1], t);
    return q[0];
}

static void
split(const Curve &c, double t, Curve *left, Curve *right)
{
    CGPoint q[4];
    std::copy(c.p, c.p + 4, q);
    Curve l = c, r = c;
    for (int n = c.degree, i = 0; n >= 0; n--, i++) {
        l.p[i] = q[0];
        r.p[n] = q[n];
        for (int k = 0; k < n; k++)
            q[k] = mix(q[k], q[k + 1], t);
    }
    if (left)
        *left = l;
    if (right)
        *right = r;
}

static Curve
part(const Curve &c, double t0, double t1)
{
    Curve out = c;
    if (t1 < 1)
        split(out, t1, &out, NULL);
    if (t0 > 0)
        split(out, t0 / t1, NULL, &out);
    return out;
}

static CGRect
hull(const Curve &c)
{
    double x0 = c.p[0].x, x1 = x0, y0 = c.p[0].y, y1 = y0;
    for (int i = 1; i <= c.degree; i++) {
        x0 = fmin(x0, c.p[i].x), x1 = fmax(x1, c.p[i].x);
        y0 = fmin(y0, c.p[i].y), y1 = fmax(y1, c.p[i].y);
    }
    return CGRectMake(x0, y0, x1 - x0, y1 - y0);
}

static bool
apart(CGRect a, CGRect b)
{
    return a.origin.x > b.origin.x + b.size.width || b.origin.x > a.origin.x + a.size.width || a.origin.y > b.origin.y + b.size.height ||
           b.origin.y > a.origin.y + a.size.height;
}

static bool
straight(const Curve &c, double tolerance)
{
    CGPoint a = c.p[0], b = c.p[c.degree];
    double dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy);
    for (int i = 1; i < c.degree; i++) {
        double d = length > 0 ? fabs((c.p[i].x - a.x) * dy - (c.p[i].y - a.y) * dx) / length : hypot(c.p[i].x - a.x, c.p[i].y - a.y);
        if (d > tolerance)
            return false;
    }
    return true;
}

/* Where along `a` (its t, from t0 to t1 of the whole) it meets `b`. */
static void
crossings(const Curve &a, double t0, double t1, const Curve &b, double tolerance, int depth, std::vector<double> *out)
{
    if (apart(hull(a), hull(b)))
        return;
    bool sa = straight(a, tolerance), sb = straight(b, tolerance);
    if (depth > 40 || (sa && sb)) {
        CGPoint p = a.p[0], q = a.p[a.degree], r = b.p[0], s = b.p[b.degree];
        double ux = q.x - p.x, uy = q.y - p.y, vx = s.x - r.x, vy = s.y - r.y, det = ux * vy - uy * vx;
        if (det == 0) {
            /* along each other: the ends of `b` that lie on `a` */
            double length2 = ux * ux + uy * uy;
            if (length2 == 0 || fabs((r.x - p.x) * uy - (r.y - p.y) * ux) > 1e-9 * length2)
                return;
            for (CGPoint e : {r, s}) {
                double t = ((e.x - p.x) * ux + (e.y - p.y) * uy) / length2;
                if (t >= 0 && t <= 1)
                    out->push_back(t0 + t * (t1 - t0));
            }
            return;
        }
        double t = ((r.x - p.x) * vy - (r.y - p.y) * vx) / det, w = ((r.x - p.x) * uy - (r.y - p.y) * ux) / det;
        const double slack = 1e-9;
        if (t >= -slack && t <= 1 + slack && w >= -slack && w <= 1 + slack)
            out->push_back(t0 + fmin(1, fmax(0, t)) * (t1 - t0));
        return;
    }
    if (!sa) {
        Curve l, r;
        split(a, 0.5, &l, &r);
        double m = (t0 + t1) / 2;
        crossings(l, t0, m, b, tolerance, depth + 1, out);
        crossings(r, m, t1, b, tolerance, depth + 1, out);
    } else {
        Curve l, r;
        split(b, 0.5, &l, &r);
        crossings(a, t0, t1, l, tolerance, depth + 1, out);
        crossings(a, t0, t1, r, tolerance, depth + 1, out);
    }
}

static std::vector<Subpath>
subpaths(CGPathRef path)
{
    std::vector<Subpath> out;
    CGPoint current = CGPointZero, start = CGPointZero;
    bool open = false;
    auto begin = [&] {
        if (!open)
            out.push_back((Subpath){{}, start, false});
        open = true;
    };
    for (const CGPathElem &e : *path->elems) {
        switch (e.type) {
        case kCGPathElementMoveToPoint:
            current = start = e.p[0];
            open = false;
            break;
        case kCGPathElementAddLineToPoint:
            begin();
            out.back().curves.push_back((Curve){1, {current, e.p[0]}});
            current = e.p[0];
            break;
        case kCGPathElementAddQuadCurveToPoint:
            begin();
            out.back().curves.push_back((Curve){2, {current, e.p[0], e.p[1]}});
            current = e.p[1];
            break;
        case kCGPathElementAddCurveToPoint:
            begin();
            out.back().curves.push_back((Curve){3, {current, e.p[0], e.p[1], e.p[2]}});
            current = e.p[2];
            break;
        case kCGPathElementCloseSubpath:
            if (open) {
                if (!CGPointEqualToPoint(current, start))
                    out.back().curves.push_back((Curve){1, {current, start}});
                out.back().closed = true;
            }
            current = start;
            open = false;
            break;
        }
    }
    return out;
}

static void
add_curve(CGMutablePathRef out, const Curve &c)
{
    switch (c.degree) {
    case 1: CGPathAddLineToPoint(out, NULL, c.p[1].x, c.p[1].y); break;
    case 2: CGPathAddQuadCurveToPoint(out, NULL, c.p[1].x, c.p[1].y, c.p[2].x, c.p[2].y); break;
    case 3: CGPathAddCurveToPoint(out, NULL, c.p[1].x, c.p[1].y, c.p[2].x, c.p[2].y, c.p[3].x, c.p[3].y); break;
    }
}

/* The parts of `path`'s lines inside (or outside) `mask`'s area. */
static CGPathRef
line_operation(CGPathRef path, CGPathRef mask, bool even_odd, bool inside)
{
    if (!path || !mask)
        return NULL;
    CGMutablePathRef out = CGPathCreateMutable();
    std::vector<Curve> edges;
    for (Subpath &s : subpaths(mask)) {
        edges.insert(edges.end(), s.curves.begin(), s.curves.end());
        if (!s.closed && !s.curves.empty()) {  /* an open subpath's area is closed */
            const Curve &last = s.curves.back();
            edges.push_back((Curve){1, {last.p[last.degree], s.start}});
        }
    }
    CGRect all = CGRectUnion(CGPathGetBoundingBox(path), CGPathGetBoundingBox(mask));
    double size = CGRectIsNull(all) ? 1 : fmax(1, fmax(all.size.width, all.size.height));
    const double tolerance = size * 1e-7;
    for (Subpath &s : subpaths(path)) {
        /* runs of kept pieces, each unbroken */
        std::vector<std::vector<Curve>> runs;
        bool running = false, first_kept = false, cut = false;
        for (size_t i = 0; i < s.curves.size(); i++) {
            const Curve &c = s.curves[i];
            std::vector<double> t = {0, 1};
            for (const Curve &e : edges)
                crossings(c, 0, 1, e, tolerance, 0, &t);
            std::sort(t.begin(), t.end());
            std::vector<double> cuts = {0};
            for (double v : t)
                if (v - cuts.back() > 1e-7)
                    cuts.push_back(v);
            if (cuts.size() == 1)
                cuts.push_back(1);
            if (cuts.back() > 1 - 1e-7)
                cuts.back() = 1;
            /* neighbours on one side of the mask's edge stay one piece */
            std::vector<std::pair<double, bool>> pieces;  /* each one's end, and whether it is kept */
            for (size_t k = 0; k + 1 < cuts.size(); k++) {
                bool kept = CGPathContainsPoint(mask, NULL, at(c, (cuts[k] + cuts[k + 1]) / 2), even_odd) == inside;
                if (!pieces.empty() && pieces.back().second == kept)
                    pieces.back().first = cuts[k + 1];
                else
                    pieces.push_back({cuts[k + 1], kept});
            }
            double from = 0;
            for (auto [to, kept] : pieces) {
                if (kept) {
                    if (!running)
                        runs.push_back({});
                    runs.back().push_back(from == 0 && to == 1 ? c : part(c, from, to));
                    if (i == 0 && from == 0)
                        first_kept = true;
                } else {
                    cut = true;
                }
                running = kept;
                from = to;
            }
        }
        if (s.closed && cut && first_kept && running && runs.size() > 1) {
            /* the last run goes on through the start */
            std::vector<Curve> joined = runs.back();
            joined.insert(joined.end(), runs.front().begin(), runs.front().end());
            runs.front() = joined;
            runs.pop_back();
        }
        for (const std::vector<Curve> &run : runs) {
            bool whole = s.closed && !cut;
            CGPathMoveToPoint(out, NULL, run[0].p[0].x, run[0].p[0].y);
            for (size_t k = 0; k < run.size(); k++) {
                bool closing = whole && k + 1 == run.size() && run[k].degree == 1;  /* drawn by the close */
                if (!closing)
                    add_curve(out, run[k]);
            }
            if (whole)
                CGPathCloseSubpath(out);
        }
    }
    out->is_mutable = false;
    return out;
}

CGPathRef
CGPathCreateCopyOfLineByIntersectingPath(CGPathRef path, CGPathRef maskPath, bool evenOddFillRule)
{
    return line_operation(path, maskPath, evenOddFillRule, true);
}

CGPathRef
CGPathCreateCopyOfLineBySubtractingPath(CGPathRef path, CGPathRef maskPath, bool evenOddFillRule)
{
    return line_operation(path, maskPath, evenOddFillRule, false);
}

static CGMutablePathRef
contour_path(const Subpath &s)
{
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, s.start.x, s.start.y);
    for (size_t k = 0; k < s.curves.size(); k++)
        if (k + 1 < s.curves.size() || s.curves[k].degree > 1)
            add_curve(p, s.curves[k]);
    CGPathCloseSubpath(p);
    return p;
}

/* Each area of the path on its own: an outline with the holes directly in it. */
CFArrayRef
CGPathCreateSeparateComponents(CGPathRef path, bool evenOddFillRule)
{
    if (!path)
        return NULL;
    CFMutableArrayRef out = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CGPathRef plain = CGPathCreateCopyByNormalizing(path, evenOddFillRule);
    if (!plain)
        return out;
    std::vector<Subpath> parts;
    for (Subpath &s : subpaths(plain))
        if (s.curves.size() > 1)
            parts.push_back(s);
    CGPathRelease(plain);
    /* Normalized contours don't cross, so one point tells whether one is in another. */
    size_t n = parts.size();
    std::vector<CGMutablePathRef> contours(n);
    for (size_t i = 0; i < n; i++)
        contours[i] = contour_path(parts[i]);
    std::vector<std::vector<bool>> within(n, std::vector<bool>(n));
    std::vector<size_t> depth(n);
    for (size_t i = 0; i < n; i++)
        for (size_t j = 0; j < n; j++)
            if (i != j && CGRectContainsRect(CGPathGetPathBoundingBox(contours[j]), CGPathGetPathBoundingBox(contours[i])) &&
                CGPathContainsPoint(contours[j], NULL, at(parts[i].curves[0], 0.5), true)) {
                within[i][j] = true;
                depth[i]++;
            }
    for (size_t i = 0; i < n; i++) {
        if (depth[i] % 2)
            continue;
        CGMutablePathRef component = CGPathCreateMutableCopy(contours[i]);
        for (size_t j = 0; j < n; j++)
            if (within[j][i] && depth[j] == depth[i] + 1)
                CGPathAddPath(component, NULL, contours[j]);
        component->is_mutable = false;
        CFArrayAppendValue(out, component);
        CGPathRelease(component);
    }
    for (CGMutablePathRef c : contours)
        CGPathRelease(c);
    return out;
}
