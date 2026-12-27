/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Layers in perspective. A layer is flat, so a 4x4 transform puts its plane into its superlayer's by a homography:
 * (x, y) goes to ((ax + cy + e) / w, (bx + dy + f) / w) with w = gx + hy + i. CoreGraphics has affine transforms only,
 * so a layer whose w varies is drawn into a bitmap, and each pixel it covers on the screen is looked up in that.
 */
#import "CAPlay_Finch.h"

typedef struct { double a, b, g, c, d, h, e, f, i; } Homography; /* rows: x, y and 1; columns: x', y' and w */

static Homography
plane_of(CATransform3D m)
{
    return (Homography){m.m11, m.m12, m.m14, m.m21, m.m22, m.m24, m.m41, m.m42, m.m44};
}

static double
determinant(Homography p)
{
    return p.a * (p.d * p.i - p.h * p.f) - p.b * (p.c * p.i - p.h * p.e) + p.g * (p.c * p.f - p.d * p.e);
}

BOOL
FinchTransformIsFlat(CATransform3D m)
{
    return fabs(m.m14) < 1e-9 && fabs(m.m24) < 1e-9 && m.m44 > 1e-9;
}

CGAffineTransform
FinchTransformFlattened(CATransform3D m)
{
    return CGAffineTransformMake(m.m11 / m.m44, m.m12 / m.m44, m.m21 / m.m44, m.m22 / m.m44, m.m41 / m.m44, m.m42 / m.m44);
}

/* Whether the back of a layer shows. (A mirrored layer isn't turned round: its space is.) */
BOOL
FinchTransformShowsBack(CATransform3D m)
{
    double whole = m.m11 * (m.m22 * (m.m33 * m.m44 - m.m34 * m.m43) - m.m23 * (m.m32 * m.m44 - m.m34 * m.m42) + m.m24 * (m.m32 * m.m43 - m.m33 * m.m42)) -
                   m.m12 * (m.m21 * (m.m33 * m.m44 - m.m34 * m.m43) - m.m23 * (m.m31 * m.m44 - m.m34 * m.m41) + m.m24 * (m.m31 * m.m43 - m.m33 * m.m41)) +
                   m.m13 * (m.m21 * (m.m32 * m.m44 - m.m34 * m.m42) - m.m22 * (m.m31 * m.m44 - m.m34 * m.m41) + m.m24 * (m.m31 * m.m42 - m.m32 * m.m41)) -
                   m.m14 * (m.m21 * (m.m32 * m.m43 - m.m33 * m.m42) - m.m22 * (m.m31 * m.m43 - m.m33 * m.m41) + m.m23 * (m.m31 * m.m42 - m.m32 * m.m41));
    return determinant(plane_of(m)) * whole < 0;
}

/* The box around a rect once it is placed: what is in front of the viewer, for a plane that goes past. */
CGRect
FinchTransformRect(CATransform3D m, CGRect r)
{
    if (CGRectIsEmpty(r) || CGRectIsInfinite(r))
        return r;
    if (FinchTransformIsFlat(m))
        return CGRectApplyAffineTransform(r, FinchTransformFlattened(m));
    Homography p = plane_of(m);
    double corners[4][3], x0 = INFINITY, y0 = INFINITY, x1 = -INFINITY, y1 = -INFINITY;
    for (int k = 0; k < 4; k++) {
        double x = k == 0 || k == 3 ? CGRectGetMinX(r) : CGRectGetMaxX(r), y = k < 2 ? CGRectGetMinY(r) : CGRectGetMaxY(r);
        corners[k][0] = p.a * x + p.c * y + p.e;
        corners[k][1] = p.b * x + p.d * y + p.f;
        corners[k][2] = p.g * x + p.h * y + p.i;
    }
    const double near = 1e-3;
    for (int k = 0; k < 4; k++) {
        double *v = corners[k], *next = corners[(k + 1) % 4], cut[3];
        if ((v[2] > near) != (next[2] > near)) {
            double t = (near - v[2]) / (next[2] - v[2]);
            for (int j = 0; j < 3; j++)
                cut[j] = v[j] + t * (next[j] - v[j]);
            x0 = MIN(x0, cut[0] / near), x1 = MAX(x1, cut[0] / near);
            y0 = MIN(y0, cut[1] / near), y1 = MAX(y1, cut[1] / near);
        }
        if (v[2] > near) {
            x0 = MIN(x0, v[0] / v[2]), x1 = MAX(x1, v[0] / v[2]);
            y0 = MIN(y0, v[1] / v[2]), y1 = MAX(y1, v[1] / v[2]);
        }
    }
    return x0 <= x1 ? CGRectMake(x0, y0, x1 - x0, y1 - y0) : CGRectNull;
}

static CGContextRef
bitmap_of(size_t w, size_t h)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef bitmap = CGBitmapContextCreate(NULL, w, h, 8, 0, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    return bitmap;
}

/* Adds what a picture has at a point (in pixels, rows from the top), between its pixels, to four sums. */
static inline void
look_up(const uint8_t *pixels, size_t w, size_t h, size_t row, double x, double y, float sum[4])
{
    x -= 0.5, y -= 0.5;
    if (x <= -1 || y <= -1 || x >= w || y >= h)
        return;
    double fx = floor(x), fy = floor(y);
    float tx = (float)(x - fx), ty = (float)(y - fy);
    ptrdiff_t ix = (ptrdiff_t)fx, iy = (ptrdiff_t)fy;
    for (int k = 0; k < 4; k++) {
        ptrdiff_t px = ix + (k & 1), py = iy + (k >> 1);
        if (px < 0 || py < 0 || px >= (ptrdiff_t)w || py >= (ptrdiff_t)h)
            continue;
        float part = (k & 1 ? tx : 1 - tx) * (k >> 1 ? ty : 1 - ty);
        const uint8_t *at = pixels + (size_t)py * row + (size_t)px * 4;
        for (int j = 0; j < 4; j++)
            sum[j] += part * at[j];
    }
}

/* Draws what `draw` draws in a layer's coordinates, all of it within `extent`, through a transform into the context's. */
void
FinchDrawInPerspective(CGContextRef cg, CATransform3D m, CGRect extent, void (^draw)(CGContextRef))
{
    CGRect clip = CGContextGetClipBoundingBox(cg);
    CGRect seen = CGRectIntersection(FinchTransformRect(m, extent), clip);
    if (CGRectIsEmpty(extent) || CGRectIsNull(seen) || CGRectIsEmpty(seen))
        return;
    CGAffineTransform device = CGContextGetUserSpaceToDeviceSpaceTransform(cg);
    CGRect out = CGRectIntegral(CGRectApplyAffineTransform(seen, device));
    /* the layer's plane to the device's pixels, and back */
    Homography p = plane_of(CATransform3DConcat(m, CATransform3DMakeAffineTransform(device)));
    double det = determinant(p);
    if (fabs(det) < 1e-12 || out.size.width > 16384 || out.size.height > 16384)
        return;
    Homography q = {(p.d * p.i - p.h * p.f) / det, (p.g * p.f - p.b * p.i) / det, (p.b * p.h - p.g * p.d) / det,
                    (p.h * p.e - p.c * p.i) / det, (p.a * p.i - p.g * p.e) / det, (p.g * p.c - p.a * p.h) / det,
                    (p.c * p.f - p.d * p.e) / det, (p.b * p.e - p.a * p.f) / det, (p.a * p.d - p.b * p.c) / det};
    /* sharp enough for its nearest corner, within reason */
    double scale = 0;
    for (int k = 0; k < 4; k++) {
        double x = k & 1 ? CGRectGetMaxX(extent) : CGRectGetMinX(extent), y = k & 2 ? CGRectGetMaxY(extent) : CGRectGetMinY(extent);
        double w = p.g * x + p.h * y + p.i;
        if (w > 1e-3)
            scale = MAX(scale, sqrt(fabs(det) / (w * w * w)));
    }
    double whole = sqrt(fabs(device.a * device.d - device.b * device.c));
    scale = MIN(MAX(scale, whole), 4 * whole);
    scale = MIN(scale, 4096 / MAX(extent.size.width, extent.size.height));
    size_t w = (size_t)ceil(extent.size.width * scale), h = (size_t)ceil(extent.size.height * scale);
    CGContextRef flat = w && h ? bitmap_of(w, h) : NULL, bitmap = flat ? bitmap_of((size_t)out.size.width, (size_t)out.size.height) : NULL;
    if (!bitmap) {
        CGContextRelease(flat);
        return;
    }
    CGContextScaleCTM(flat, scale, scale);
    CGContextTranslateCTM(flat, -extent.origin.x, -extent.origin.y);
    draw(flat);
    const uint8_t *from = CGBitmapContextGetData(flat);
    uint8_t *to = CGBitmapContextGetData(bitmap);
    size_t from_row = CGBitmapContextGetBytesPerRow(flat), to_row = CGBitmapContextGetBytesPerRow(bitmap);
    size_t columns = (size_t)out.size.width, rows = (size_t)out.size.height;
    enum { SIDE = 3 }; /* samples of a pixel, each way */
    for (size_t row = 0; row < rows; row++)
        for (size_t column = 0; column < columns; column++) {
            float sum[4] = {0};
            for (int k = 0; k < SIDE * SIDE; k++) {
                double x = out.origin.x + (double)column + (k % SIDE + 0.5) / SIDE;
                double y = out.origin.y + (double)(rows - 1 - row) + (k / SIDE + 0.5) / SIDE;
                double z = q.g * x + q.h * y + q.i;
                if (z == 0)
                    continue;
                double lx = (q.a * x + q.c * y + q.e) / z, ly = (q.b * x + q.d * y + q.f) / z;
                if (p.g * lx + p.h * ly + p.i <= 0) /* (behind the viewer) */
                    continue;
                look_up(from, w, h, from_row, (lx - extent.origin.x) * scale, (double)h - (ly - extent.origin.y) * scale, sum);
            }
            uint8_t *at = to + row * to_row + column * 4;
            for (int j = 0; j < 4; j++)
                at[j] = (uint8_t)MIN(255, sum[j] / (SIDE * SIDE) + 0.5f);
        }
    CGImageRef image = CGBitmapContextCreateImage(bitmap);
    CGContextRelease(bitmap);
    CGContextRelease(flat);
    CGContextSaveGState(cg);
    CGContextConcatCTM(cg, CGAffineTransformInvert(device));
    CGContextSetInterpolationQuality(cg, kCGInterpolationNone);
    CGContextDrawImage(cg, out, image);
    CGContextRestoreGState(cg);
    CGImageRelease(image);
}
