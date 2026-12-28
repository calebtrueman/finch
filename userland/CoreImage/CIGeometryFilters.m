/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The filters that move pixels about: distortions, tiles, perspective and scaling. Most
 * say, for each pixel of the output, where in the input it comes from (ci_warp).
 */
#import "CIKernels.h"

/* An image that keeps its place, and is drawn as far as the circle the filter works in. */
static CGRect
with_circle(CIImage *in, CGPoint c, double r)
{
    return CGRectUnion(in.extent, around(c, r));
}

/* --- distortions --- */

CIImage *
out_CIBumpDistortion(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double r = num(f, kCIInputRadiusKey), scale = num(f, kCIInputScaleKey);
    return ci_warp(in, with_circle(in, c, r), ^(double x, double y, double *sx, double *sy) {
      double k = 1 - scale * smooth01(1 - hypot(x - c.x, y - c.y) / r);
      *sx = c.x + (x - c.x) * k;
      *sy = c.y + (y - c.y) * k;
    });
}

CIImage *
out_CIBumpDistortionLinear(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double r = num(f, kCIInputRadiusKey), scale = num(f, kCIInputScaleKey), a = num(f, kCIInputAngleKey);
    double nx = -sin(a), ny = cos(a); /* across the line */
    return ci_warp(in, in.extent, ^(double x, double y, double *sx, double *sy) {
      double d = (x - c.x) * nx + (y - c.y) * ny;
      double k = (scale - 1) * smooth01(1 - fabs(d) / r);
      *sx = x + d * k * nx;
      *sy = y + d * k * ny;
    });
}

CIImage *
out_CICircleSplashDistortion(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double r = num(f, kCIInputRadiusKey);
    return ci_warp(in, CGRectInfinite, ^(double x, double y, double *sx, double *sy) {
      double d = hypot(x - c.x, y - c.y), k = d > r ? r / d : 1;
      *sx = c.x + (x - c.x) * k;
      *sy = c.y + (y - c.y) * k;
    });
}

/* The image bent round a circle, its right edge at the angle: as wide as it is, wherever it was. */
CIImage *
out_CICircularWrap(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double r = num(f, kCIInputRadiusKey), angle = num(f, kCIInputAngleKey);
    double w = in.extent.size.width, h = in.extent.size.height;
    if (CGRectIsInfinite(in.extent) || r <= 0)
        return nil;
    double from = angle - (w - 1) / r, outer = r + h - 1;
    /* the box round the arc */
    double x0 = INFINITY, x1 = -INFINITY, y0 = INFINITY, y1 = -INFINITY;
    double span = fmin(angle - from, 2 * M_PI);
    double turns[8] = {from, from + span};
    int n = 2;
    for (double q = ceil(from / M_PI_2) * M_PI_2; q <= from + span && n < 8; q += M_PI_2)
        turns[n++] = q;
    for (int i = 0; i < n; i++)
        for (int j = 0; j < 2; j++) {
            double d = j ? outer : r, x = c.x + d * cos(turns[i]), y = c.y + d * sin(turns[i]);
            x0 = fmin(x0, x), x1 = fmax(x1, x), y0 = fmin(y0, y), y1 = fmax(y1, y);
        }
    return ci_warp(in, CGRectIntegral(CGRectMake(x0, y0, x1 - x0, y1 - y0)), ^(double x, double y, double *sx, double *sy) {
      double t = fract((atan2(y - c.y, x - c.x) - from) / (2 * M_PI)) * 2 * M_PI;
      *sx = w - 0.5 - t * r;
      *sy = hypot(x - c.x, y - c.y) + 0.5 - r;
    });
}

CIImage *
out_CIDisplacementDistortion(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CIImage *by = img(f, @"inputDisplacementImage");
    if (!by)
        return in;
    double k = num(f, kCIInputScaleKey);
    return ci_kernel(@[ in, by ], in.extent, INFINITY, ^(double x, double y, const CISamples *s, float *out) {
      float e = ci_sample_red(&s[1], x + 1, y), b = ci_sample_red(&s[1], x, y - 1), m = ci_sample_red(&s[1], x, y);
      ci_sample(&s[0], x + k * (e - m), y + k * (b - m), out);
    });
}

/* Escher's picture gallery: the plane's logarithm, turned and scaled so that going once round comes back
   a size smaller. */
CIImage *
out_CIDroste(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint p0 = point(f, @"inputInsetPoint0"), p1 = point(f, @"inputInsetPoint1");
    CGRect e = in.extent;
    double strands = num(f, @"inputStrands"), period = num(f, @"inputPeriodicity"), turn = num(f, @"inputRotation"), zoom = num(f, @"inputZoom");
    CGRect inset = CGRectMake(fmin(p0.x, p1.x), fmin(p0.y, p1.y), fabs(p1.x - p0.x), fabs(p1.y - p0.y));
    CGPoint c = CGPointMake(CGRectGetMidX(inset), CGRectGetMidY(inset));
    double hw = inset.size.width / 2, hh = inset.size.height / 2;
    /* how many times bigger the image is than its inset, on the side that has least room */
    double room = fmin(fmin((c.x - CGRectGetMinX(e)) / hw, (CGRectGetMaxX(e) - c.x) / hw),
                       fmin((c.y - CGRectGetMinY(e)) / hh, (CGRectGetMaxY(e) - c.y) / hh));
    double scale = log(room), twist = strands * scale / (2 * M_PI);
    return ci_warp([in imageByClampingToExtent], CGRectInfinite, ^(double x, double y, double *sx, double *sy) {
      double l = log(hypot(x - c.x, y - c.y)), t = atan2(y - c.y, x - c.x) + turn;
      double rl = l * period - t * twist, rt = l * twist + t * period;
      double px = exp(rl) * cos(rt) / zoom, py = exp(rl) * sin(rt) / zoom;
      double d = fmax(fabs(px) / hw, fabs(py) / hh), ld = log(d);
      double k = exp(ld - scale * floor(ld / scale)) / d;
      *sx = c.x + px * k;
      *sy = c.y + py * k;
    });
}

CIImage *
out_CIGlassDistortion(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CIImage *glass = img(f, @"inputTexture");
    if (!glass)
        return in;
    CGPoint c = point(f, kCIInputCenterKey);
    double k = num(f, kCIInputScaleKey), w = glass.extent.size.width - 1, h = glass.extent.size.height - 1;
    return ci_kernel(@[ in, glass ], in.extent, INFINITY, ^(double x, double y, const CISamples *s, float *out) {
      /* (both ways by the width, as macOS steps through the texture) */
      double u = x / w, v = y / w;
      double gx = fract(u - c.x / w) * w + 0.5, gy = fract(v - c.y / h) * h + 0.5;
      float m = ci_sample_red(&s[1], gx, gy);
      float dx = ci_sample_red(&s[1], fract(u - (c.x - 1) / w) * w + 0.5, gy);
      float dy = ci_sample_red(&s[1], gx, fract(v - (c.y - 1) / h) * h + 0.5);
      ci_sample(&s[0], x + k * (dx - m), y + k * (dy - m), out);
    });
}

/* A ray going straight down through glass whose surface slopes by (nx, ny): how far aside it lands,
   when the surface is height up. NO: reflected inside. */
static BOOL
refract_down(double nx, double ny, double index, double height, double *dx, double *dy)
{
    double nz = sqrt(1 - nx * nx - ny * ny), eta = 1 / index;
    double cs2 = 1 - eta * eta * (1 - nz * nz);
    double k = eta * nz - sqrt(fabs(cs2)), rz = k * nz - eta;
    double t = -height / rz;
    *dx = t * k * nx;
    *dy = t * k * ny;
    return cs2 >= 0;
}

CIImage *
out_CIGlassLozenge(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint p0 = point(f, @"inputPoint0"), p1 = point(f, @"inputPoint1");
    double r = num(f, kCIInputRadiusKey), index = num(f, @"inputRefraction");
    double len = hypot(p1.x - p0.x, p1.y - p0.y), ux = len > 0 ? (p1.x - p0.x) / len : 1, uy = len > 0 ? (p1.y - p0.y) / len : 0;
    CGRect box = CGRectUnion(around(p0, r), around(p1, r));
    return ci_kernel(@[ in ], CGRectUnion(in.extent, box), INFINITY, ^(double x, double y, const CISamples *s, float *out) {
      /* the nearest point of the line between the ends */
      double t = (x - p0.x) * ux + (y - p0.y) * uy;
      t = t < 0 ? 0 : t > len ? len : t;
      double vx = x - (p0.x + ux * t), vy = y - (p0.y + uy * t), d = hypot(vx, vy);
      float plain[4], bent[4] = {0, 0, 0, 0};
      ci_sample(s, x, y, plain);
      float k = clampf((float)(r - d), 0, 1);
      if (k > 0) {
          double nx = vx / r, ny = vy / r, dx, dy;
          if (refract_down(nx, ny, index, sqrt(1 - nx * nx - ny * ny) * r + 2 * r, &dx, &dy))
              ci_sample(s, x + fmax(-2 * r, fmin(2 * r, dx)), y + fmax(-2 * r, fmin(2 * r, dy)), bent);
      }
      for (int c = 0; c < 4; c++)
          out[c] = mixf(plain[c], bent[c], k);
    });
}

CIImage *
out_CITorusLensDistortion(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double r = num(f, kCIInputRadiusKey), half = num(f, kCIInputWidthKey) / 2, index = num(f, @"inputRefraction");
    return ci_kernel(@[ in ], with_circle(in, c, r), INFINITY, ^(double x, double y, const CISamples *s, float *out) {
      double d = hypot(x - c.x, y - c.y), slope = (d - (r - half)) / half;
      float plain[4], bent[4] = {0, 0, 0, 0};
      ci_sample(s, x, y, plain);
      float k = clampf((float)((1 - fabs(slope)) * half), 0, 1);
      if (k > 0) {
          double nx = d > 0 ? slope * (x - c.x) / d : 0, ny = d > 0 ? slope * (y - c.y) / d : 0, dx, dy;
          if (refract_down(nx, ny, index, sqrt(1 - nx * nx - ny * ny) * half + 2 * half, &dx, &dy))
              ci_sample(s, x + dx, y + dy, bent);
      }
      for (int i = 0; i < 4; i++)
          out[i] = mixf(plain[i], bent[i], k);
    });
}

CIImage *
out_CIHoleDistortion(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double r = num(f, kCIInputRadiusKey);
    CGRect e = in.extent;
    if (!CGRectIsInfinite(e)) {
        /* where each side is pushed to */
        double (^out)(double) = ^double(double d) { return d > 0 ? (d + sqrt(d * d + 4 * r * r)) / 2 : d; };
        double x0 = c.x - out(c.x - CGRectGetMinX(e)), x1 = c.x + out(CGRectGetMaxX(e) - c.x);
        double y0 = c.y - out(c.y - CGRectGetMinY(e)), y1 = c.y + out(CGRectGetMaxY(e) - c.y);
        e = CGRectIntegral(CGRectMake(x0, y0, x1 - x0, y1 - y0));
    }
    CIImage *pushed = ci_warp(in, e, ^(double x, double y, double *sx, double *sy) {
      double d2 = (x - c.x) * (x - c.x) + (y - c.y) * (y - c.y), k = d2 <= r * r ? 1 : r * r / d2;
      *sx = x - (x - c.x) * k;
      *sy = y - (y - c.y) * k;
    });
    return ci_combine(@[ pushed ], e, ^(double x, double y, const float *const *p, float *o) {
      float k = clampf((float)(hypot(x - c.x, y - c.y) - r), 0, 1);
      for (int i = 0; i < 4; i++)
          o[i] = p[0][i] * k;
    });
}

CIImage *
out_CILightTunnel(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double r = num(f, kCIInputRadiusKey), turn = num(f, @"inputRotation") / (2 * M_PI);
    return ci_warp(in, CGRectInfinite, ^(double x, double y, double *sx, double *sy) {
      double k = r / hypot(x - c.x, y - c.y), a = log(k) * turn;
      *sx = x, *sy = y;
      if (k > 1)
          return;
      double cs = cos(a), sn = sin(a), dx = x - c.x, dy = y - c.y;
      *sx = c.x + (dx * cs + dy * sn) * k;
      *sy = c.y + (dy * cs - dx * sn) * k;
    });
}

CIImage *
out_CIPinchDistortion(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double r = num(f, kCIInputRadiusKey), scale = num(f, kCIInputScaleKey);
    if (scale >= 2) {
        NSLog(@"Invalid scale %g in CIPinchDistortion, must be less than 2", scale);
        return nil;
    }
    CGRect e = in.extent;
    if (!CGRectIsInfinite(e)) {
        /* where the corners go */
        double x0 = INFINITY, x1 = -INFINITY, y0 = INFINITY, y1 = -INFINITY;
        for (int i = 0; i < 4; i++) {
            double dx = (i & 1 ? CGRectGetMaxX(e) : CGRectGetMinX(e)) - c.x, dy = (i & 2 ? CGRectGetMaxY(e) : CGRectGetMinY(e)) - c.y;
            double d = hypot(dx, dy), to;
            if (scale >= 1 && d > r) {
                to = r * pow(d / r, 1 / (1 - scale / 2));
            } else if (scale == 1) {
                to = d * d / r;
            } else {
                double b = scale * sqrt(r), u = (-b + sqrt(b * b + 4 * (1 - scale) * d)) / (2 * (1 - scale));
                to = u * u;
            }
            double k = d > 0 ? to / d : 0;
            x0 = fmin(x0, c.x + dx * k), x1 = fmax(x1, c.x + dx * k);
            y0 = fmin(y0, c.y + dy * k), y1 = fmax(y1, c.y + dy * k);
        }
        e = CGRectIntegral(CGRectMake(x0, y0, x1 - x0, y1 - y0));
    }
    return ci_warp(in, e, ^(double x, double y, double *sx, double *sy) {
      double d = hypot(x - c.x, y - c.y) / r + 1e-6;
      double k = scale >= 1 && d > 1 ? pow(d, -scale / 2) : 1 - scale + scale / sqrt(d);
      *sx = c.x + (x - c.x) * k;
      *sy = c.y + (y - c.y) * k;
    });
}

CIImage *
out_CITwirlDistortion(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double r = num(f, kCIInputRadiusKey), angle = num(f, kCIInputAngleKey);
    return ci_warp(in, with_circle(in, c, r), ^(double x, double y, double *sx, double *sy) {
      double dx = x - c.x, dy = y - c.y, a = angle * smooth01(1 - hypot(dx, dy) / r), cs = cos(a), sn = sin(a);
      *sx = c.x + dx * cs + dy * sn;
      *sy = c.y + dy * cs - dx * sn;
    });
}

CIImage *
out_CIVortexDistortion(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double r = num(f, kCIInputRadiusKey), angle = num(f, kCIInputAngleKey);
    return ci_warp(in, with_circle(in, c, r), ^(double x, double y, double *sx, double *sy) {
      double dx = x - c.x, dy = y - c.y, d = hypot(dx, dy), in01 = d / r - 1;
      *sx = x, *sy = y;
      if (in01 >= 0 || d == 0)
          return;
      double a = in01 * in01 * angle / d, cs = cos(a), sn = sin(a);
      *sx = c.x + dx * cs + dy * sn;
      *sy = c.y + dy * cs - dx * sn;
    });
}

/* Along one axis of a stretched image: the middle takes the growth, the ends keep their size. */
CIImage *
out_CINinePartStretched(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint a = point(f, @"inputBreakpoint0"), b = point(f, @"inputBreakpoint1"), g = point(f, @"inputGrowAmount");
    CGRect e = in.extent;
    if (CGRectIsInfinite(e))
        return in;
    e.size.width += g.x;
    e.size.height += g.y;
    double kx = (b.x - a.x) / (b.x - a.x + g.x), ky = (b.y - a.y) / (b.y - a.y + g.y);
    return ci_warp(in, e, ^(double x, double y, double *sx, double *sy) {
      *sx = fmax(fmin(x, a.x + (x - a.x) * kx), x - g.x);
      *sy = fmax(fmin(y, a.y + (y - a.y) * ky), y - g.y);
    });
}

CIImage *
out_CINinePartTiled(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint a = point(f, @"inputBreakpoint0"), b = point(f, @"inputBreakpoint1"), g = point(f, @"inputGrowAmount");
    CGRect e = in.extent;
    if (CGRectIsInfinite(e))
        return in;
    e.size.width += g.x;
    e.size.height += g.y;
    double fromY = num(f, @"inputFlipYTiles") ? b.y + g.y : a.y; /* the tiles are laid from the top, or the bottom */
    return ci_warp(in, e, ^(double x, double y, double *sx, double *sy) {
      double w = b.x - a.x, h = b.y - a.y;
      *sx = x < a.x ? x : x < b.x + g.x ? a.x + fract((x - a.x) / w) * w : x - g.x;
      *sy = y < a.y ? y : y < b.y + g.y ? a.y + fract((y - fromY) / h) * h : y - g.y;
    });
}

/* The image brought to another shape: some of what's too much cropped, the rest squeezed or stretched,
   least in the middle. */
CIImage *
out_CIStretchCrop(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CIVector *size = vec(f, @"inputSize");
    double w = [size X], h = [size Y], crop = num(f, @"inputCropAmount"), middle = num(f, @"inputCenterStretchAmount");
    CGRect e = in.extent;
    if (CGRectIsInfinite(e) || w <= 0 || h <= 0)
        return nil;
    double iw = e.size.width, ih = e.size.height;
    BOOL wide = w / h > iw / ih; /* the image is too tall */
    double all = wide ? ih : iw, kept = wide ? iw * h / w : ih * w / h;
    double shown = all - (all - kept) * crop, scale = (wide ? h : w) / shown;
    double sw = wide ? iw * scale : w, sh = wide ? h : ih * scale;
    double ox = e.origin.x + (wide ? 0 : (iw - shown) / 2), oy = e.origin.y + (wide ? (ih - shown) / 2 : 0);
    double rx = w / sw, ry = h / sh, ax = 1 + (rx - 1) * middle, ay = 1 + (ry - 1) * middle;
    double bx = 2 * (rx - ax) / rx, by = 2 * (ry - ay) / ry;
    return ci_warp(in, CGRectMake(0, 0, w, h), ^(double x, double y, double *sx, double *sy) {
      double u = (x - w / 2) / sw, v = (y - h / 2) / sh;
      u = u / (ax + bx * fabs(u)) + 0.5;
      v = v / (ay + by * fabs(v)) + 0.5;
      *sx = ox + u * sw / scale;
      *sy = oy + v * sh / scale;
    });
}

/* --- tiles --- */

typedef struct {
    double ux, uy, vx, vy; /* the tile's sides */
} Tile;

static CGPoint
in_tile(Tile t, double x, double y)
{
    double det = t.ux * t.vy - t.uy * t.vx;
    return CGPointMake((x * t.vy - y * t.vx) / det, (y * t.ux - x * t.uy) / det);
}

/* A tile's sides at an angle, the second acute further round. */
static Tile
tile_at(double angle, double acute, double w)
{
    return (Tile){w * cos(angle), w * sin(angle), w * cos(angle + acute), w * sin(angle + acute)};
}

/* The plane covered by tiles: place gets a position in the tile's sides (0..1 of each inside the first
   tile), and says which position of the first tile is shown there. */
static CIImage *
tiled(CIImage *in, CGPoint c, Tile t, CGPoint (^place)(double u, double v))
{
    CGPoint (^fn)(double, double) = [[place copy] autorelease];
    return ci_warp(in, CGRectInfinite, ^(double x, double y, double *sx, double *sy) {
      CGPoint p = in_tile(t, x - c.x, y - c.y);
      p = fn(p.x, p.y);
      *sx = c.x + p.x * t.ux + p.y * t.vx;
      *sy = c.y + p.x * t.uy + p.y * t.vy;
    });
}

#define TILE_INPUTS                                                                                             \
    IMAGE_OR_NIL(in, kCIInputImageKey);                                                                         \
    CGPoint c = point(f, kCIInputCenterKey);                                                                    \
    double angle = num(f, kCIInputAngleKey), width = num(f, kCIInputWidthKey);                                  \
    if (width <= 0)                                                                                             \
        return nil;

static double
folded(double t)
{
    t = fract(t);
    return fmin(t, 1 - t);
}

static BOOL
odd(double t)
{
    return fract(floor(t) / 2) != 0;
}

CIImage *
out_CIFourfoldTranslatedTile(CIFilter *f)
{
    TILE_INPUTS
    return tiled(in, c, tile_at(angle, num(f, @"inputAcuteAngle"), width), ^(double u, double v) { return CGPointMake(fract(u), fract(v)); });
}

CIImage *
out_CIFourfoldReflectedTile(CIFilter *f)
{
    TILE_INPUTS
    return tiled(in, c, tile_at(angle, num(f, @"inputAcuteAngle"), width),
                 ^(double u, double v) { return CGPointMake(2 * folded(u / 2), 2 * folded(v / 2)); });
}

CIImage *
out_CIParallelogramTile(CIFilter *f)
{
    return out_CIFourfoldReflectedTile(f);
}

CIImage *
out_CIFourfoldRotatedTile(CIFilter *f)
{
    TILE_INPUTS
    return tiled(in, c, tile_at(angle, M_PI_2, width), ^(double u, double v) {
      double a = fract(u), b = fract(v);
      if (!odd(u))
          return odd(v) ? CGPointMake(1 - b, a) : CGPointMake(a, b);
      return odd(v) ? CGPointMake(1 - a, 1 - b) : CGPointMake(b, 1 - a);
    });
}

CIImage *
out_CIGlideReflectedTile(CIFilter *f)
{
    TILE_INPUTS
    return tiled(in, c, tile_at(angle, M_PI_2, width), ^(double u, double v) {
      double a = fract(u), b = fract(v);
      return CGPointMake(odd(u) ? 1 - a : a, odd(u) != odd(v) ? b + 1 : b);
    });
}

CIImage *
out_CIEightfoldReflectedTile(CIFilter *f)
{
    TILE_INPUTS
    return tiled(in, c, tile_at(angle, M_PI_2, width), ^(double u, double v) {
      double a = folded(u), b = folded(v);
      return CGPointMake(fmax(a, b), fmin(a, b));
    });
}

/* The tiles of six and twelve are on a lattice of two sides 60 degrees apart, either side of the angle. */
static Tile
hexagonal(double angle, double width)
{
    return tile_at(angle - M_PI / 6, M_PI / 3, width);
}

CIImage *
out_CISixfoldRotatedTile(CIFilter *f)
{
    TILE_INPUTS
    return tiled(in, c, hexagonal(angle, width), ^(double u, double v) {
      double a = fract(u), b = fract(v), t;
      if (a + b >= 1) /* the half beyond the diagonal, turned onto the first */
          t = a, a = 1 - b, b = t + b - 1;
      if (2 * a + b > 1)
          t = a, a = b, b = 1 - t - b;
      if (2 * b + a > 1)
          t = a, a = 1 - t - b, b = t;
      if (2 * a + b > 1)
          t = a, a = b, b = 1 - t - b;
      return CGPointMake(a, b);
    });
}

static CIImage *
sixfold_reflected(CIImage *in, CGPoint c, double angle, double width)
{
    return tiled(in, c, hexagonal(angle, width), ^(double u, double v) {
      double a = fract(u), b = fract(v), lo = fmin(a, b), hi = fmax(a, b);
      if (lo + 2 * hi > 2) /* mirrored in the three lines through a triangle's corners */
          hi = 2 - lo - hi;
      if (2 * lo + hi < 1)
          lo = 1 - lo - hi;
      return CGPointMake(fmin(lo, hi), fmax(lo, hi));
    });
}

CIImage *
out_CISixfoldReflectedTile(CIFilter *f)
{
    TILE_INPUTS
    return sixfold_reflected(in, c, angle, width);
}

CIImage *
out_CITwelvefoldReflectedTile(CIFilter *f)
{
    TILE_INPUTS
    return tiled(in, c, hexagonal(angle, width), ^(double u, double v) {
      double a = fract(u), b = fract(v), lo = fmin(a, b), hi = fmax(a, b), t;
      if (lo + hi > 1)
          t = lo, lo = 1 - hi, hi = 1 - t;
      if (2 * lo + hi > 1)
          lo = 1 - lo - hi;
      if (lo / 2 + hi > 0.5)
          hi = 1 - lo - hi;
      return CGPointMake(lo, hi);
    });
}

CIImage *
out_CITriangleTile(CIFilter *f)
{
    /* a sixfold reflected one, but that it's sampled in linear light */
    TILE_INPUTS
    return sixfold_reflected(ci_in_linear_light(in), c, angle, width);
}

CIImage *
out_CITriangleKaleidoscope(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint p = point(f, @"inputPoint");
    double size = num(f, @"inputSize"), decay = num(f, @"inputDecay");
    if (size <= 0)
        return nil;
    /* the point is the middle of the triangle that's repeated */
    Tile t = hexagonal(num(f, @"inputRotation"), size * sqrt(3));
    CGPoint c = CGPointMake(p.x - (t.ux + 2 * t.vx) / 3, p.y - (t.uy + 2 * t.vy) / 3);
    CIImage *tiles = tiled(in, c, t, ^(double u, double v) {
      double a = fract(u), b = fract(v), lo = fmin(a, b), hi = fmax(a, b);
      if (lo + 2 * hi > 2)
          hi = 2 - lo - hi;
      if (2 * lo + hi < 1)
          lo = 1 - lo - hi;
      return CGPointMake(fmin(lo, hi), fmax(lo, hi));
    });
    /* darker with each mirror between here and there */
    return ci_combine(@[ tiles ], CGRectInfinite, ^(double x, double y, const float *const *q, float *o) {
      CGPoint at = in_tile(t, x - c.x, y - c.y);
      double mirrors = fabs(floor(1 + at.x - at.y)) + fabs(floor(2 - at.x - 2 * at.y)) + fabs(floor(2 - 2 * at.x - at.y));
      float k = (float)pow(decay, mirrors);
      for (int i = 0; i < 3; i++)
          o[i] = q[0][i] * k;
      o[3] = q[0][3];
    });
}

CIImage *
out_CIKaleidoscope(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double n = fmax(1, num(f, @"inputCount")), angle = num(f, kCIInputAngleKey), sector = 2 * M_PI / n;
    CGRect e = in.extent;
    if (!CGRectIsInfinite(e)) {
        /* as far as the image reaches inside the sector that's repeated: its corners there, and where the
           sector's edges leave it */
        double far = 0;
        for (int i = 0; i < 4; i++) {
            double dx = (i & 1 ? CGRectGetMaxX(e) : CGRectGetMinX(e)) - c.x, dy = (i & 2 ? CGRectGetMaxY(e) : CGRectGetMinY(e)) - c.y;
            double a = remainder(atan2(dy, dx) - angle, 2 * M_PI);
            if (fabs(a) <= sector / 2)
                far = fmax(far, hypot(dx, dy));
        }
        for (int i = 0; i < 2 && sector < 2 * M_PI; i++) {
            double a = angle + (i ? sector : -sector) / 2, dx = cos(a), dy = sin(a);
            double sides[4] = {(CGRectGetMinX(e) - c.x) / dx, (CGRectGetMaxX(e) - c.x) / dx, (CGRectGetMinY(e) - c.y) / dy, (CGRectGetMaxY(e) - c.y) / dy};
            for (int j = 0; j < 4; j++) {
                double px = c.x + dx * sides[j], py = c.y + dy * sides[j];
                if (sides[j] > 0 && px >= CGRectGetMinX(e) - 1e-6 && px <= CGRectGetMaxX(e) + 1e-6 && py >= CGRectGetMinY(e) - 1e-6 &&
                    py <= CGRectGetMaxY(e) + 1e-6)
                    far = fmax(far, sides[j]);
            }
        }
        e = CGRectIntegral(around(c, far));
    }
    return ci_warp(in, e, ^(double x, double y, double *sx, double *sy) {
      double d = hypot(x - c.x, y - c.y), a = atan2(y - c.y, x - c.x) - angle;
      a = fabs(remainder(a, 2 * M_PI));
      a = fabs(a - sector * floor(a / sector + 0.5)) + angle;
      *sx = c.x + d * cos(a);
      *sy = c.y + d * sin(a);
    });
}

CIImage *
out_CIOpTile(CIFilter *f)
{
    TILE_INPUTS
    double scale = num(f, kCIInputScaleKey), cs = cos(angle) / scale, sn = sin(angle) / scale;
    return ci_warp(ci_in_linear_light(in), CGRectInfinite, ^(double x, double y, double *sx, double *sy) {
      double tx = floor((x - c.x) / width) * width, ty = floor((y - c.y) / width) * width;
      *sx = x - tx + tx * cs + ty * sn;
      *sy = y - ty + ty * cs - tx * sn;
    });
}

/* An image repeated in every direction, its edges next to each other. */
static CIImage *
repeated(CIImage *in, CIWarp from)
{
    CGRect e = in.extent;
    CIWarp first = [[from copy] autorelease];
    return ci_warp([in imageByClampingToExtent], CGRectInfinite, ^(double x, double y, double *sx, double *sy) {
      first(x, y, &x, &y);
      *sx = e.origin.x + fract((x - e.origin.x) / e.size.width) * e.size.width;
      *sy = e.origin.y + fract((y - e.origin.y) / e.size.height) * e.size.height;
    });
}

CIImage *
out_CIAffineTile(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGAffineTransform t = transform(f, kCIInputTransformKey), back = CGAffineTransformInvert(t);
    if (CGRectIsInfinite(in.extent))
        return [in imageByApplyingTransform:t];
    return repeated(in, ^(double x, double y, double *sx, double *sy) {
      *sx = x * back.a + y * back.c + back.tx;
      *sy = x * back.b + y * back.d + back.ty;
    });
}

/* --- perspective --- */

typedef struct {
    double m[3][3];
} Matrix;

static Matrix
times(Matrix a, Matrix b)
{
    Matrix o = {{{0}}};
    for (int i = 0; i < 3; i++)
        for (int j = 0; j < 3; j++)
            for (int k = 0; k < 3; k++)
                o.m[i][j] += a.m[i][k] * b.m[k][j];
    return o;
}

static Matrix
inverse(Matrix a)
{
    Matrix o;
    double(*m)[3] = a.m;
    double det = 0;
    for (int i = 0; i < 3; i++)
        for (int j = 0; j < 3; j++) {
            int r0 = (j + 1) % 3, r1 = (j + 2) % 3, c0 = (i + 1) % 3, c1 = (i + 2) % 3;
            o.m[i][j] = m[r0][c0] * m[r1][c1] - m[r0][c1] * m[r1][c0];
        }
    for (int j = 0; j < 3; j++)
        det += m[0][j] * o.m[j][0];
    for (int i = 0; i < 3; i++)
        for (int j = 0; j < 3; j++)
            o.m[i][j] /= det;
    return o;
}

static CGPoint
through(const Matrix *m, double x, double y, double least)
{
    double w = m->m[2][0] * x + m->m[2][1] * y + m->m[2][2];
    if (least > 0)
        w = fmax(w, least);
    return CGPointMake((m->m[0][0] * x + m->m[0][1] * y + m->m[0][2]) / w, (m->m[1][0] * x + m->m[1][1] * y + m->m[1][2]) / w);
}

/* What takes the unit square to four points (0,0 to the bottom left). */
static Matrix
square_to(CGPoint bl, CGPoint br, CGPoint tr, CGPoint tl)
{
    double dx1 = br.x - tr.x, dx2 = tl.x - tr.x, dx3 = bl.x - br.x + tr.x - tl.x;
    double dy1 = br.y - tr.y, dy2 = tl.y - tr.y, dy3 = bl.y - br.y + tr.y - tl.y;
    double det = dx1 * dy2 - dx2 * dy1, g = (dx3 * dy2 - dx2 * dy3) / det, h = (dx1 * dy3 - dx3 * dy1) / det;
    return (Matrix){{{br.x - bl.x + g * br.x, tl.x - bl.x + h * tl.x, bl.x},
                     {br.y - bl.y + g * br.y, tl.y - bl.y + h * tl.y, bl.y},
                     {g, h, 1}}};
}

/* The four points; NO when one is missing. */
static BOOL
corners(CIFilter *f, CGPoint *bl, CGPoint *br, CGPoint *tr, CGPoint *tl)
{
    if (!vec(f, @"inputTopLeft") || !vec(f, @"inputTopRight") || !vec(f, @"inputBottomRight") || !vec(f, @"inputBottomLeft"))
        return NO;
    *bl = point(f, @"inputBottomLeft"), *br = point(f, @"inputBottomRight"), *tr = point(f, @"inputTopRight"), *tl = point(f, @"inputTopLeft");
    return YES;
}

static CGRect
box_of(const CGPoint *p, int n)
{
    double x0 = INFINITY, x1 = -INFINITY, y0 = INFINITY, y1 = -INFINITY;
    for (int i = 0; i < n; i++)
        x0 = fmin(x0, p[i].x), x1 = fmax(x1, p[i].x), y0 = fmin(y0, p[i].y), y1 = fmax(y1, p[i].y);
    return CGRectMake(x0, y0, x1 - x0, y1 - y0);
}

/* From the output back to the image, whose rectangle r is put on the four points. */
static BOOL
back_from_corners(CIFilter *f, CGRect r, Matrix *back, CGRect *box)
{
    CGPoint p[4];
    if (!corners(f, &p[0], &p[1], &p[2], &p[3]) || CGRectIsInfinite(r) || CGRectIsEmpty(r))
        return NO;
    Matrix place = {{{r.size.width, 0, r.origin.x}, {0, r.size.height, r.origin.y}, {0, 0, 1}}};
    *back = times(place, inverse(square_to(p[0], p[1], p[2], p[3])));
    *box = CGRectIntegral(box_of(p, 4));
    return YES;
}

static CIImage *
perspective(CIImage *in, Matrix m, CGRect extent)
{
    return ci_warp(in, extent, ^(double x, double y, double *sx, double *sy) {
      CGPoint p = through(&m, x, y, 1e-6);
      *sx = p.x, *sy = p.y;
    });
}

CIImage *
out_CIPerspectiveTransform(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    Matrix back;
    CGRect box;
    return back_from_corners(f, in.extent, &back, &box) ? perspective(in, back, box) : nil;
}

CIImage *
out_CIPerspectiveTransformWithExtent(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    Matrix back;
    CGRect box;
    return back_from_corners(f, rect_input(vec(f, kCIInputExtentKey)), &back, &box) ? perspective(in, back, box) : nil;
}

CIImage *
out_CIPerspectiveTile(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    Matrix back;
    CGRect box;
    if (!back_from_corners(f, in.extent, &back, &box))
        return nil;
    CIImage *tiles = repeated(in, ^(double x, double y, double *sx, double *sy) {
      CGPoint p = through(&back, x, y, 1e-6);
      *sx = p.x, *sy = p.y;
    });
    /* nothing beyond the horizon */
    return ci_combine(@[ tiles ], CGRectInfinite, ^(double x, double y, const float *const *p, float *o) {
      if (back.m[2][0] * x + back.m[2][1] * y + back.m[2][2] >= 1e-6)
          memcpy(o, p[0], 4 * sizeof(float));
    });
}

CIImage *
out_CIPerspectiveCorrection(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint bl, br, tr, tl;
    if (!corners(f, &bl, &br, &tr, &tl))
        return nil;
    double top = hypot(tr.x - tl.x, tr.y - tl.y), bottom = hypot(br.x - bl.x, br.y - bl.y);
    double left = hypot(tl.x - bl.x, tl.y - bl.y), right = hypot(tr.x - br.x, tr.y - br.y);
    /* the longer sides, made longer still by how much the other two differ: what's far looks short */
    double across = fmax(left / right, right / left), up = fmax(top / bottom, bottom / top), most = fmax(across, up);
    if (most > 2)
        across *= 2 / most, up *= 2 / most;
    double w = (float)(fmax(top, bottom) * across), h = (float)(fmax(left, right) * up);
    Matrix flat = times(square_to(bl, br, tr, tl), (Matrix){{{1 / w, 0, 0}, {0, 1 / h, 0}, {0, 0, 1}}}), there = inverse(flat);
    CGRect e = in.extent;
    if (!CGRectIsInfinite(e)) {
        CGPoint p[4];
        for (int i = 0; i < 4; i++) {
            double x = i & 1 ? CGRectGetMaxX(e) : CGRectGetMinX(e), y = i & 2 ? CGRectGetMaxY(e) : CGRectGetMinY(e);
            /* (so that a corner's distance is as macOS's matrix has it) */
            p[i] = through(&there, x, y, 1e-6);
        }
        e = box_of(p, 4);
    }
    CIImage *all = perspective(in, flat, CGRectIntegral(e));
    if (!num(f, @"inputCrop"))
        return all;
    return ci_warp(in, CGRectIntegral(CGRectIntersection(e, CGRectMake(0, 0, w, h))), ^(double x, double y, double *sx, double *sy) {
      CGPoint q = through(&flat, x, y, 1e-6);
      *sx = q.x, *sy = q.y;
    });
}

static Matrix
turn(double pitch, double yaw, double roll)
{
    double cp = cos(pitch), sp = sin(pitch), cy = cos(yaw), sy = sin(yaw), cr = cos(roll), sr = sin(roll);
    Matrix rx = {{{1, 0, 0}, {0, cp, -sp}, {0, sp, cp}}}, ry = {{{cy, 0, sy}, {0, 1, 0}, {-sy, 0, cy}}}, rz = {{{cr, -sr, 0}, {sr, cr, 0}, {0, 0, 1}}};
    return times(rx, times(ry, rz)); /* from the output to the input */
}

/* The camera an image was taken with: a point of the image from a ray's. The focal length is a 35 mm
   film camera's, by the diagonal. */
static Matrix
camera(CIFilter *f, CGRect e)
{
    double focal = num(f, @"inputFocalLength") / hypot(36, 24) * hypot(e.size.width, e.size.height);
    return (Matrix){{{focal, 0, CGRectGetMidX(e)}, {0, focal, CGRectGetMidY(e)}, {0, 0, 1}}};
}

/* The image seen from a camera turned about its middle, which stays where it is. */
static CIImage *
turned(CIFilter *f, CIImage *in, double pitch, double yaw, double roll)
{
    CGRect e = in.extent;
    if (CGRectIsInfinite(e))
        return nil;
    Matrix k = camera(f, e), back = turn(pitch, yaw, roll), out = inverse(back);
    Matrix recentred = {{{1, 0, out.m[0][2] / out.m[2][2]}, {0, 1, out.m[1][2] / out.m[2][2]}, {0, 0, 1}}};
    back = times(times(k, times(back, recentred)), inverse(k));
    Matrix there = inverse(back);
    CGPoint p[4];
    for (int i = 0; i < 4; i++)
        p[i] = through(&there, i & 1 ? CGRectGetMaxX(e) : CGRectGetMinX(e), i & 2 ? CGRectGetMaxY(e) : CGRectGetMinY(e), 0);
    return ci_warp(in, CGRectIntegral(box_of(p, 4)), ^(double x, double y, double *sx, double *sy) {
      CGPoint q = through(&back, x, y, 0);
      *sx = q.x, *sy = q.y;
    });
}

CIImage *
out_CIPerspectiveRotate(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return turned(f, in, num(f, @"inputPitch"), num(f, @"inputYaw"), num(f, @"inputRoll"));
}

static double
half_turn(double a)
{
    return a < -M_PI_2 ? a + M_PI : a > M_PI_2 ? a - M_PI : a;
}

/* How far the camera was tilted, by two lines (a to b, c to d) that should be parallel: upright ones for
   the pitch, level ones for the yaw. */
static double
tilt(CGPoint a, CGPoint b, CGPoint c, CGPoint d, BOOL upright)
{
    double ux = b.x - a.x, uy = b.y - a.y, vx = d.x - c.x, vy = d.y - c.y;
    double p = b.x * a.y - a.x * b.y, q = d.x * c.y - c.x * d.y, apart = ux * vy - vx * uy;
    return half_turn(-(upright ? atan2(apart, uy * q - vy * p) : atan2(-apart, ux * q - vx * p)));
}

/* The angles that set the four points' sides straight, in the camera's own terms. */
static BOOL
keystone(CIFilter *f, CIImage *in, BOOL upright, BOOL level, double *pitch, double *yaw, double *roll)
{
    CGPoint p[4]; /* bl, br, tr, tl */
    if (!corners(f, &p[0], &p[1], &p[2], &p[3]) || CGRectIsInfinite(in.extent))
        return NO;
    Matrix ray = inverse(camera(f, in.extent));
    for (int i = 0; i < 4; i++)
        p[i] = through(&ray, p[i].x, p[i].y, 0);
    *pitch = upright ? tilt(p[0], p[3], p[1], p[2], YES) : 0;
    *yaw = level ? tilt(p[3], p[2], p[0], p[1], NO) : 0;
    /* then what's left of the slope: of the line down the middle, or of the one across */
    Matrix m = inverse(turn(*pitch, *yaw, 0));
    for (int i = 0; i < 4; i++)
        p[i] = through(&m, p[i].x, p[i].y, 0);
    if (upright)
        *roll = half_turn(half_turn(atan2(p[0].y + p[1].y - p[3].y - p[2].y, p[0].x + p[1].x - p[3].x - p[2].x) - M_PI_2));
    else
        *roll = half_turn(atan2(p[3].y + p[0].y - p[2].y - p[1].y, p[3].x + p[0].x - p[2].x - p[1].x));
    return YES;
}

static BOOL
keystone_of(CIFilter *f, CIImage *in, double *pitch, double *yaw, double *roll)
{
    return keystone(f, in, ![f.name isEqualToString:@"CIKeystoneCorrectionHorizontal"], ![f.name isEqualToString:@"CIKeystoneCorrectionVertical"],
                    pitch, yaw, roll);
}

static CIImage *
keystoned(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    double pitch, yaw, roll;
    return keystone_of(f, in, &pitch, &yaw, &roll) ? turned(f, in, pitch, yaw, roll) : nil;
}

CIImage *out_CIKeystoneCorrectionCombined(CIFilter *f) { return keystoned(f); }
CIImage *out_CIKeystoneCorrectionHorizontal(CIFilter *f) { return keystoned(f); }
CIImage *out_CIKeystoneCorrectionVertical(CIFilter *f) { return keystoned(f); }

/* outputRotationFilter: the CIPerspectiveRotate that does the same. */
id
other_keystone(CIFilter *f, NSString *key)
{
    if (![key isEqualToString:@"outputRotationFilter"])
        return nil;
    CIImage *in = img(f, kCIInputImageKey);
    double pitch, yaw, roll;
    if (!in || !keystone_of(f, in, &pitch, &yaw, &roll))
        return nil;
    return [CIFilter filterWithName:@"CIPerspectiveRotate"
                withInputParameters:@{kCIInputImageKey : in, @"inputFocalLength" : [f valueForKey:@"inputFocalLength"],
                                      @"inputPitch" : @((float)pitch), @"inputYaw" : @((float)yaw), @"inputRoll" : @((float)roll)}];
}

/* --- scaling --- */

/* The image scaled along one axis: each pixel of the output (its middle at p in the input) is a weighted
   sum of the input's taps around it. */
static CIImage *
scaled_along(CIImage *in, BOOL vertical, double scale, CGRect extent, double support, double (^weight)(double distance), BOOL biggest)
{
    double (^wt)(double) = [[weight copy] autorelease];
    return ci_image(extent, ^CIBuf(CGRect r) {
      CIBuf out = ci_buf_alloc(r);
      CGRect need = out.r;
      double from = vertical ? need.origin.y : need.origin.x, length = vertical ? need.size.height : need.size.width;
      double a = floor(from / scale - support - 1), b = ceil((from + length) / scale + support + 1);
      if (vertical)
          need.origin.y = a, need.size.height = b - a;
      else
          need.origin.x = a, need.size.width = b - a;
      CIBuf src = ci_render(in, need);
      size_t n = (size_t)length, taps = (size_t)(2 * support) + 3;
      float *w = calloc(n * taps, sizeof *w);
      long *first = calloc(n ? n : 1, sizeof *first);
      for (size_t i = 0; i < n; i++) {
          double p = (from + i + 0.5) / scale, sum = 0;
          long start = (long)floor(p - support + 0.5);
          first[i] = start - (long)a;
          for (size_t t = 0; t < taps; t++) {
              double d = start + (double)t + 0.5 - p;
              float v = fabs(d) <= support ? (float)wt(d) : 0;
              w[i * taps + t] = v;
              sum += v;
          }
          if (!biggest)
              for (size_t t = 0; t < taps; t++)
                  w[i * taps + t] = sum != 0 ? (float)(w[i * taps + t] / sum) : 0;
      }
      ci_rows(out.h, ^(size_t y) {
        for (size_t x = 0; x < out.w; x++) {
            size_t i = vertical ? y : x;
            float *o = ci_buf_at(out, x, y);
            for (size_t t = 0; t < taps; t++) {
                float v = w[i * taps + t];
                long at = first[i] + (long)t;
                if (v == 0 || at < 0 || at >= (long)(vertical ? src.h : src.w))
                    continue;
                const float *p = vertical ? ci_buf_at(src, x, (size_t)at) : ci_buf_at(src, (size_t)at, y);
                for (int c = 0; c < 4; c++)
                    o[c] = biggest ? fmaxf(o[c], p[c]) : o[c] + p[c] * v;
            }
        }
      });
      free(w);
      free(first);
      ci_buf_free(src);
      return out;
    });
}

/* An extent scaled along one axis, and so much more on both sides, whole pixels there. */
static CGRect
stretched(CGRect e, BOOL vertical, double scale, double more)
{
    if (CGRectIsInfinite(e))
        return e;
    double a = vertical ? CGRectGetMinY(e) : CGRectGetMinX(e), b = vertical ? CGRectGetMaxY(e) : CGRectGetMaxX(e);
    a = floor(a * scale - more + 1e-5), b = ceil(b * scale + more - 1e-5);
    if (vertical)
        e.origin.y = a, e.size.height = b - a;
    else
        e.origin.x = a, e.size.width = b - a;
    return e;
}

/* Mitchell and Netravali's family of cubics. */
static double
cubic(double d, double b, double c)
{
    double x = fabs(d);
    if (x < 1)
        return ((12 - 9 * b - 6 * c) * x * x * x + (-18 + 12 * b + 6 * c) * x * x + 6 - 2 * b) / 6;
    if (x < 2)
        return ((-b - 6 * c) * x * x * x + (6 * b + 30 * c) * x * x + (-12 * b - 48 * c) * x + 8 * b + 24 * c) / 6;
    return 0;
}

static CIImage *
bicubic_along(CIImage *in, BOOL vertical, double scale, double b, double c)
{
    while (scale <= 0.5) { /* by halves, then the rest */
        in = scaled_along(in, vertical, 0.5, stretched(in.extent, vertical, 0.5, 2), 4, ^double(double d) { return cubic(d / 2, b, c); }, NO);
        scale *= 2;
    }
    if (scale < 1)
        return scaled_along(in, vertical, scale, stretched(in.extent, vertical, scale, 2), 2 / scale, ^double(double d) { return cubic(d * scale, b, c); }, NO);
    if (scale > 1)
        return scaled_along(in, vertical, scale, stretched(in.extent, vertical, scale, 2 * scale), 2, ^double(double d) { return cubic(d, b, c); }, NO);
    return in;
}

CIImage *
out_CIBicubicScaleTransform(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    double sy = num(f, kCIInputScaleKey), sx = sy * num(f, kCIInputAspectRatioKey), b = num(f, @"inputB"), c = num(f, @"inputC");
    if (sx <= 0 || sy <= 0)
        return [CIImage emptyImage];
    return bicubic_along(bicubic_along(in, NO, sx, b, c), YES, sy, b, c);
}

static CIImage *
maximum_along(CIImage *in, BOOL vertical, double scale)
{
    while (scale <= 0.5) {
        in = scaled_along(in, vertical, 0.5, stretched(in.extent, vertical, 0.5, 0), 1, ^double(double d) { return 1; }, YES);
        scale *= 2;
    }
    /* the brighter of the two pixels either side */
    if (scale != 1)
        return scaled_along(in, vertical, scale, stretched(in.extent, vertical, scale, scale > 1 ? scale : 0), 1, ^double(double d) { return 1; }, YES);
    return in;
}

CIImage *
out_CIMaximumScaleTransform(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    double sy = num(f, kCIInputScaleKey), sx = sy * num(f, kCIInputAspectRatioKey);
    if (sx <= 0 || sy <= 0)
        return [CIImage emptyImage];
    return maximum_along(maximum_along(in, NO, sx), YES, sy);
}

/* --- where an image is sampled --- */

CIImage *
out_CIClamp(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return [in imageByClampingToRect:rect_input(vec(f, kCIInputExtentKey))];
}

CIImage *
out_CISampleNearest(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return [in imageBySamplingNearest];
}
