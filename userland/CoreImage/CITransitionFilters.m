/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The filters that go from one image to another as inputTime goes from 0 to 1.
 */
#import "CIKernels.h"
#include <pthread.h>

#define TWO_IMAGES                                                                                              \
    IMAGE_OR_NIL(image, kCIInputImageKey)                                                                       \
    IMAGE_OR_NIL(target, kCIInputTargetImageKey)                                                                \
    CGRect both = CGRectUnion(image.extent, target.extent);                                                     \
    double time = num(f, kCIInputTimeKey);

static inline void
mix4(const float *a, const float *b, double t, float *out)
{
    for (int i = 0; i < 4; i++)
        out[i] = (float)(a[i] + (b[i] - a[i]) * t);
}

/* p over what's in out */
static inline void
over4(const float *p, float *out)
{
    float under = 1 - p[3];
    for (int i = 0; i < 4; i++)
        out[i] = p[i] + under * out[i];
}

static inline double
clamp01(double v)
{
    return v < 0 ? 0 : v > 1 ? 1 : v;
}

/* How far along a direction a rectangle's corners are. */
static void
span(CGRect r, double c, double s, double *from, double *to)
{
    double a[4] = {CGRectGetMinX(r) * c + CGRectGetMinY(r) * s, CGRectGetMaxX(r) * c + CGRectGetMinY(r) * s,
                   CGRectGetMinX(r) * c + CGRectGetMaxY(r) * s, CGRectGetMaxX(r) * c + CGRectGetMaxY(r) * s};
    *from = fmin(fmin(a[0], a[1]), fmin(a[2], a[3]));
    *to = fmax(fmax(a[0], a[1]), fmax(a[2], a[3]));
}

/* The farthest corner's distance. */
static double
farthest(CGRect r, CGPoint c)
{
    double dx = fmax(fabs(CGRectGetMinX(r) - c.x), fabs(CGRectGetMaxX(r) - c.x));
    double dy = fmax(fabs(CGRectGetMinY(r) - c.y), fabs(CGRectGetMaxY(r) - c.y));
    return hypot(dx, dy);
}

CIImage *
out_CIDissolveTransition(CIFilter *f)
{
    TWO_IMAGES
    return ci_combine(@[ image, target ], both, ^(double x, double y, const float *const *in, float *out) { mix4(in[0], in[1], time, out); });
}

CIImage *
out_CISwipeTransition(CIFilter *f)
{
    TWO_IMAGES
    double angle = num(f, kCIInputAngleKey), width = num(f, kCIInputWidthKey), opacity = num(f, @"inputOpacity");
    double c = cos(angle), s = sin(angle), from, to;
    span(rect_input(vec(f, kCIInputExtentKey)), c, s, &from, &to);
    width = fmax(width, 0.1);
    double offset = 1 - from / width - time * (1 + (to - from) / width);
    float color[4];
    col(f, kCIInputColorKey, color);
    float cr = color[0], cg = color[1], cb = color[2], ca = color[3];
    return ci_combine(@[ image, target ], both, ^(double x, double y, const float *const *in, float *out) {
      double k = clamp01((x * c + y * s) / width + offset);
      mix4(in[1], in[0], k, out);
      mix4(out, (float[]){cr, cg, cb, ca}, fmin(1 - k, k) * 2 * opacity, out);
    });
}

CIImage *
out_CICopyMachineTransition(CIFilter *f)
{
    TWO_IMAGES
    double angle = num(f, kCIInputAngleKey), width = fmax(num(f, kCIInputWidthKey), 0.1), opacity = num(f, @"inputOpacity");
    CGRect extent = rect_input(vec(f, kCIInputExtentKey));
    double c = cos(angle), s = sin(angle), from, to;
    /* macOS puts the light's rectangle as high as it is far to the right */
    span(CGRectMake(extent.origin.x, extent.origin.x, extent.size.width, extent.size.height), c, s, &from, &to);
    /* The light goes over the first image, then back over the second. */
    BOOL back = time >= 0.65;
    double t = back ? 1 - pow((time - 0.65) / 0.35, 2) : time / 0.65;
    double steep = 1 / (back ? 0.17 : 0.83), rise = 1 / (back ? 0.83 : 0.17);
    double along = ((to - from) / width + 1) * t + from / width;
    CIColor *light = [f valueForKey:kCIInputColorKey];
    if (![light isKindOfClass:[CIColor class]])
        light = [CIColor clearColor];
    float cr = (float)light.red, cg = (float)light.green, cb = (float)light.blue, ca = (float)light.alpha;
    return ci_combine(@[ image, target ], CGRectUnion(both, extent), ^(double x, double y, const float *const *in, float *out) {
      double k = clamp01(along - (x * c + y * s) / width);
      float j = (float)(clamp01(fmin((1 - k) * steep, k * rise)) * opacity);
      mix4(in[0], in[1], back ? 1 : k, out);
      out[0] += j * cr, out[1] += j * cg, out[2] += j * cb, out[3] += j * ca;
    });
}

/* The time by which every bar has left, in bars: they start one after the other and speed up. */
static float
bars_gone(float w, float h, float c, float s, float width, float push)
{
    int bars = (int)ceilf((c * h + w * s) / width);
    if (c < 1e-5)
        return sqrtf(h / push) + (float)(bars - 1);
    if (s < 1e-5)
        return sqrtf(w / push) + (float)(bars - 1);
    float whole = fminf(sqrtf(w / (c * push)), sqrtf(h / (s * push)));
    if (bars == 1)
        return whole + 1e-5f;
    float last = 0;
    BOOL before = YES;
    for (int i = 1; i < bars; i++) {
        /* where the edge between two bars enters the picture */
        float d = width * (float)i, a = -s * d / c, b = c * d / s - h / s;
        float v = -s * a < -s * b ? a : b;
        float px = v * c + d * s, py = d * c - v * s;
        if (before) {
            before = px <= 1e-5;
            if (!before)
                last = fmaxf(last, whole + (float)(i - 1));
        }
        last = fmaxf(last, fminf(sqrtf((w - px) / (c * push)), sqrtf(py / (s * push))) + (float)i);
    }
    return last;
}

CIImage *
out_CIBarsSwipeTransition(CIFilter *f)
{
    TWO_IMAGES
    float angle = (float)num(f, kCIInputAngleKey), width = (float)fmax(num(f, kCIInputWidthKey), 2), push = (float)num(f, @"inputBarOffset");
    float c = cosf(angle), s = sinf(angle), ac = fabsf(c), as = fabsf(s);
    float w = (float)both.size.width, h = (float)both.size.height;
    double turned = fmod(angle, 2 * M_PI);
    int quarter = (int)floor((float)((turned < 0 ? turned + 2 * M_PI : turned) / M_PI_2));
    BOOL swapped = quarter & 1;
    double shift = quarter == 1 ? ac * w : quarter == 2 ? ac * w + as * h : quarter == 3 ? as * h : 0;
    float progress = (float)clamp01(time) * (swapped ? bars_gone(h, w, ac, as, width, push) : bars_gone(w, h, as, ac, width, push));
    CIImage *bars = ci_warp(image, CGRectInfinite, ^(double x, double y, double *sx, double *sy) {
      double bar = fabs(floor((x * c + y * s + shift) / width)), gone = fmax(progress - bar, 0);
      *sx = x - gone * gone * s * push;
      *sy = y + gone * gone * c * push;
    });
    return [[bars imageByCompositingOverImage:target] imageByCroppingToRect:image.extent];
}

CIImage *
out_CIDisintegrateWithMaskTransition(CIFilter *f)
{
    TWO_IMAGES
    IMAGE_OR_NIL(mask, kCIInputMaskImageKey)
    if (time <= 0 || time >= 1)
        return time <= 0 ? image : target;
    double radius = num(f, @"inputShadowRadius"), density = num(f, @"inputShadowDensity");
    CGPoint offset = point(f, @"inputShadowOffset");
    double lit = 0.25;
    return ci_kernel(@[ image, target, mask ], both, fmax(fabs(offset.x), fabs(offset.y)) + 1,
                     ^(double x, double y, const CISamples *in, float *out) {
                       float a[4], b[4];
                       ci_sample(&in[0], x, y, a);
                       ci_sample(&in[1], x, y, b);
                       double m = ci_sample_red(&in[2], x, y);
                       double slope = fmax(fabs(ci_sample_red(&in[2], x - 1, y) - m), fabs(ci_sample_red(&in[2], x, y - 1) - m));
                       double ramp = 1 / (slope + 0.001);
                       double shadow = clamp01((time - ci_sample_red(&in[2], x - offset.x, y - offset.y)) / radius * ramp + time);
                       shadow = density * (shadow - 1) + 1;
                       for (int i = 0; i < 3; i++) {
                           a[i] *= (float)(lit * time + 1);
                           b[i] *= (float)((lit * time + 1 - lit) * shadow);
                       }
                       mix4(a, b, clamp01((time - m) * ramp + time), out);
                     });
}

CIImage *
out_CIModTransition(CIFilter *f)
{
    TWO_IMAGES
    CGPoint center = point(f, kCIInputCenterKey);
    double radius = num(f, kCIInputRadiusKey), compression = num(f, @"inputCompression");
    double angle = M_PI_4 + time * (num(f, kCIInputAngleKey) - M_PI_4);
    double c = cos(angle) / radius, s = sin(angle) / radius;
    /* A row is squeezed along two hyperbolas that meet in its middle. */
    double e = 1 / sqrt(tan(0.627847314)), i = 1 / e, bend = 1 / (2 * (e - i));
    double low = 0.5 - bend / i;
    double grow = 17 / (time * 1.47303709178);
    return ci_combine(@[ image, target ], both, ^(double x, double y, const float *const *in, float *out) {
      double r = (x - center.x) / compression, dy = y - center.y;
      double v = r < 0.5 ? bend / (e - 2 * r * (e - i)) + low : -bend / (2 * i - e + 2 * r * (e - i)) + 1 - low;
      v *= e * compression;
      double u = fract(v * c + dy * s + center.x), w = fract(dy * c - v * s + center.y);
      u = 2 * fmin(u, 1 - u), w = 2 * fmin(w, 1 - w);
      double dot = hypot(u, w), len = dot == 0 ? 0 : clamp01(dot * grow - 16.5);
      mix4(in[1], in[0], len, out);
    });
}

CIImage *
out_CIAccordionFoldTransition(CIFilter *f)
{
    TWO_IMAGES
    (void)both;
    if (CGRectIsInfinite(image.extent) || CGRectIsInfinite(target.extent))
        return nil;
    if (time <= 0 || time >= 1)
        return time <= 0 ? image : target;
    double bottom = fmax(num(f, @"inputBottomHeight"), 0), folds = fmin(fmax(round(num(f, @"inputNumberOfFolds")), 0), 50);
    double shade = clamp01(num(f, @"inputFoldShadowAmount"));
    /* The taller one unfolds, or folds away. */
    BOOL away = image.extent.size.height > target.extent.size.height;
    CIImage *shorter = away ? target : image, *taller = away ? image : target;
    double t = away ? 1 - time : time;
    CGRect se = shorter.extent, te = taller.extent;
    double grown = te.size.height - se.size.height, gap = t * grown, left = (1 - t) * grown;
    double narrow = left / (folds * (se.size.width + te.size.width)), dark = shade * (1 - t);
    CIImage *a = [shorter imageByApplyingTransform:CGAffineTransformMakeTranslation(-CGRectGetMidX(se), -se.origin.y)];
    CIImage *b = [taller imageByApplyingTransform:CGAffineTransformMakeTranslation(-CGRectGetMidX(te), -te.origin.y)];
    CGRect area = CGRectMake(fmin(a.extent.origin.x, b.extent.origin.x), 0, fmax(se.size.width, te.size.width), se.size.height + gap);
    double dx = CGRectGetMidX(se) + t * (CGRectGetMidX(te) - CGRectGetMidX(se)), dy = se.origin.y + t * (te.origin.y - se.origin.y);
    area = CGRectIntegral(CGRectOffset(area, dx, dy));
    double (^fold)(double) = ^double(double y) { /* folds from the bottom of the gap */
      return gap > 0 ? 2 * folds * clamp01((y - bottom) / gap) : y > bottom ? 2 * folds : 0;
    };
    double (^widen)(double) = ^double(double y) { return 1 + narrow * (1 - fabs(fmod(fold(y), 2) - 1)); };
    a = ci_warp(a, area, ^(double x, double y, double *sx, double *sy) {
      x -= dx, y -= dy;
      *sx = x * widen(y);
      *sy = fmin(y, fmax(y - gap, bottom));
    });
    b = ci_warp(b, area, ^(double x, double y, double *sx, double *sy) {
      x -= dx, y -= dy;
      *sx = x * widen(y);
      *sy = fmax(y, fmin((y - bottom) / t + bottom, y + left));
    });
    return ci_combine(@[ a, b ], area, ^(double x, double y, const float *const *in, float *out) {
      mix4(in[0], in[1], t, out);
      float light = (float)(1 - dark * fmod(fold(y - dy), 1));
      for (int i = 0; i < 3; i++)
          out[i] *= light;
    });
}

CIImage *
out_CIRippleTransition(CIFilter *f)
{
    TWO_IMAGES
    CIImage *shading = img(f, kCIInputShadingImageKey);
    CGPoint center = point(f, kCIInputCenterKey);
    CGRect extent = rect_input(vec(f, kCIInputExtentKey));
    double width = num(f, kCIInputWidthKey), scale = num(f, kCIInputScaleKey);
    double before = 2.25 * width, front = time * (farthest(extent, center) + before) - before;
    CGRect lit = shading ? shading.extent : CGRectZero;
    NSArray *images = shading ? @[ image, target, [shading imageByClampingToExtent] ] : @[ image, target ];
    return ci_kernel(images, CGRectUnion(both, extent), INFINITY, ^(double x, double y, const CISamples *in, float *out) {
      double dx = x - center.x, dy = y - center.y, d = hypot(dx, dy);
      double n = (d - front) * 4 / width / 3;
      double s0 = smooth01(n), s1 = smooth01(n - 1), s2 = smooth01(n - 2);
      double wave = n < 0 ? 0 : n < 1 ? s0 : n < 2 ? 1 - 2 * s1 : n < 3 ? s2 - 1 : 0;
      dx = d > 0 ? dx / d * wave : 0, dy = d > 0 ? dy / d * wave : 0;
      float a[4], b[4];
      ci_sample(&in[0], x + dx * scale, y + dy * scale, a);
      ci_sample(&in[1], x + dx * scale, y + dy * scale, b);
      mix4(b, a, s1, out);
      if (shading) {
          float e[4], alpha = out[3];
          ci_sample(&in[2], (dx * 0.5 + 0.5) * lit.size.width, (dy * 0.5 + 0.5) * lit.size.height, e);
          for (int i = 0; i < 4; i++)
              e[i] *= alpha;
          over4(e, out);
      }
    });
}

/* 256 x 256 pixels of noise, always the same: the C library's random numbers from the seed 42, alpha
   first and blue last, the top row first, as macOS's. */
const uint8_t *
ci_noise(void)
{
    static uint8_t noise[CI_NOISE * CI_NOISE * 4];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      static char state[128];
      char *was = initstate(42, state, sizeof state);
      for (size_t i = 0; i < CI_NOISE * CI_NOISE; i++)
          for (int c = 0; c < 4; c++)
              noise[i * 4 + (size_t)((c + 3) % 4)] = (uint8_t)random();
      setstate(was);
    });
    return noise;
}

CIImage *
out_CIFlashTransition(CIFilter *f)
{
    TWO_IMAGES
    CGPoint center = point(f, kCIInputCenterKey);
    CGRect extent = rect_input(vec(f, kCIInputExtentKey));
    double strength = num(f, @"inputStriationStrength"), contrast = num(f, @"inputStriationContrast");
    double fade = num(f, @"inputFadeThreshold"), rays = num(f, @"inputMaxStriationRadius");
    double gone = time < fade ? 0 : time >= 1 ? 1 : (time - fade) / (1 - fade);
    /* as high as it is far to the right, as macOS has it */
    double far = farthest(CGRectMake(extent.origin.x, extent.origin.x, extent.size.width, extent.size.height), center);
    double size = pow(10, time / (fade == 0 ? 1e-6 : fade) * (log10(far) + 1) - 1);
    float color[4];
    col(f, kCIInputColorKey, color);
    float cr = color[0], cg = color[1], cb = color[2], ca = color[3];
    const uint8_t *noise = ci_noise();
    CGRect area = CGRectUnion(both, extent);
    CGRect o = CGRectIntersection(CGRectUnion(both, around(center, rays * size)), area);
    return ci_combine(@[ target, image ], o, ^(double x, double y, const float *const *in, float *out) {
      double dx = x - center.x, dy = y - center.y, d2 = dx * dx + dy * dy, d = sqrt(d2);
      double u = (d > 0 ? dx * 100 / d : 0) + 127.5, v = 255 - ((d > 0 ? dy * 100 / d : 0) + 127.5);
      int ix = (int)floor(u), iy = (int)floor(v);
      double red = 0, alpha = 0;
      for (int k = 0; k < 4; k++) {
          double weight = (k & 1 ? u - ix : 1 - u + ix) * (k & 2 ? v - iy : 1 - v + iy);
          const uint8_t *p = noise + ((iy + (k >> 1)) * CI_NOISE + ix + (k & 1)) * 4;
          red += weight * p[0] / 255, alpha += weight * p[3] / 255;
      }
      double mask = clamp01(1 - d / (rays * size)), n = fmin(fmax(red, 0), alpha) * strength * contrast + (1 - contrast) * strength / 2;
      double glow = size * size / d2;
      const double c[4] = {cr, cg, cb, ca};
      for (int i = 0; i < 4; i++) {
          double lit = clamp01(in[1][i] + clamp01((c[i] * glow + n) * mask));
          out[i] = (float)(lit + (in[0][i] - lit) * gone);
      }
    });
}

/* --- a page turning over --- */

/* The page lies flat ahead of a line that moves along the direction; behind it, it goes up and around a
   cylinder. Distances across the line are in radii. */
typedef struct {
    double c, s, radius;
    double front, across; /* the line, and the middle's place along it */
    double topx, topy;    /* what's added when the turned page lies flat */
} Curl;

static Curl
curl(CIFilter *f, CGRect extent)
{
    double angle = num(f, kCIInputAngleKey), time = fmax(num(f, kCIInputTimeKey), 0), from, to;
    Curl k = {.c = cos(angle), .s = sin(angle), .radius = fmax(num(f, kCIInputRadiusKey), 0.01)};
    span(extent, k.c, k.s, &from, &to);
    k.front = from + time * (to - from + k.radius);
    k.across = k.s * CGRectGetMidX(extent) - k.c * CGRectGetMidY(extent);
    /* over the line half way around, mirrored */
    double top = 2 * (k.front - k.radius * M_PI_2);
    k.topx = k.c * top, k.topy = k.s * top;
    return k;
}

static inline double
curl_depth(const Curl *k, double x, double y)
{
    return (k->front - x * k->c - y * k->s) / k->radius;
}

/* A point of the paper, from the one it's over: depth is how far around from the line. */
static inline CGPoint
curl_paper(const Curl *k, double depth, double x, double y)
{
    double along = k->front - depth * k->radius, across = k->c * y - k->s * x;
    return CGPointMake(k->c * along - k->s * across, k->s * along + k->c * across);
}

static inline CGPoint
curl_top(const Curl *k, double x, double y)
{
    double along = x * k->c + y * k->s;
    return CGPointMake(k->topx + x - 2 * along * k->c, k->topy + y - 2 * along * k->s);
}

/* What the turned page may cover: where its corners go, and where its sides are at their highest. */
static CGRect
curl_extent(const Curl *k, CGRect r)
{
    __block double x0 = INFINITY, y0 = INFINITY, x1 = -INFINITY, y1 = -INFINITY;
    void (^add)(double, double) = ^(double x, double y) {
      x0 = fmin(x0, x), y0 = fmin(y0, y), x1 = fmax(x1, x), y1 = fmax(y1, y);
    };
    double xs[2] = {CGRectGetMinX(r), CGRectGetMaxX(r)}, ys[2] = {CGRectGetMinY(r), CGRectGetMaxY(r)};
    for (int i = 0; i < 4; i++) {
        double x = xs[i & 1], y = ys[i >> 1], d = curl_depth(k, x, y);
        CGPoint p = d <= 0 ? CGPointMake(x, y) : curl_paper(k, d < M_PI ? sin(d) : M_PI - d, x, y);
        add(p.x, p.y);
    }
    double high = k->front - k->radius * M_PI_2;
    for (int i = 0; i < 2; i++) {
        double y = (high - xs[i] * k->c) / k->s, x = (high - ys[i] * k->s) / k->c;
        if (y >= ys[0] && y <= ys[1])
            add(xs[i], y);
        if (x >= xs[0] && x <= xs[1])
            add(x, ys[i]);
    }
    return CGRectMake(x0, y0, x1 - x0, y1 - y0);
}

/* How far around the cylinder what's seen at a depth is (a curve near the arc sine). */
static inline double
around_curl(double depth)
{
    double a = sqrt(fmax(1 - pow(depth, 1.5), 0)) - 1;
    return depth + a * a * 0.5625;
}

CIImage *
out_CIPageCurlTransition(CIFilter *f)
{
    TWO_IMAGES
    (void)both, (void)time;
    CIImage *reverse = [img(f, kCIInputBacksideImageKey) imageByCroppingToRect:image.extent] ?: image, *shading = img(f, kCIInputShadingImageKey);
    CGRect extent = rect_input(vec(f, kCIInputExtentKey)), lit = shading ? shading.extent : CGRectZero;
    Curl curled = curl(f, CGRectIsEmpty(extent) ? image.extent : extent);
    CGRect page = CGRectIntegral(curl_extent(&curled, image.extent));
    BOOL shaded = !CGRectIsEmpty(lit);
    NSArray *images = shaded ? @[ image, reverse, shading ] : @[ image, reverse ];
    CIImage *turning = ci_kernel(images, page, INFINITY, ^(double x, double y, const CISamples *in, float *out) {
      const Curl *k = &curled;
      double depth = curl_depth(k, x, y), v = depth <= 0 ? 0 : around_curl(depth);
      CGPoint front = depth <= 0 ? CGPointMake(x, y) : curl_paper(k, v, x, y);
      CGPoint back = depth <= 0 ? curl_top(k, x, y) : curl_paper(k, M_PI - v, x, y);
      float b[4];
      ci_sample(&in[0], front.x, front.y, out);
      ci_sample(&in[1], back.x, back.y, b);
      if (shaded) {
          /* the shading picture shows how light falls by the way the paper faces */
          double nx = depth < 0 ? 0 : fmax(fmin(-depth * k->c, 1), -1), ny = depth < 0 ? 0 : fmax(fmin(-depth * k->s, 1), -1);
          float e[4];
          ci_sample(&in[2], (nx * 0.5 + 0.5) * lit.size.width + lit.origin.x, (ny * 0.5 + 0.5) * lit.size.height + lit.origin.y, e);
          for (int i = 0; i < 4; i++)
              e[i] *= b[3];
          over4(e, b);
      }
      over4(b, out);
      float edge = (float)clamp01((1 - depth) * k->radius);
      for (int i = 0; i < 4; i++)
          out[i] *= edge;
    });
    return [turning imageByCompositingOverImage:target];
}

/* A soft edge from 0 at -1 to 1 at 1. */
static inline double
soft(double v)
{
    return v < -1 ? 0 : v >= 1 ? 1 : 0.5 + 0.64 * v - 0.14 * v * v * v;
}

/* How much of a rectangle's shadow is at a point, its edges soft over a distance. */
static inline double
soft_rect(CGRect r, CGPoint p, double over)
{
    return soft((p.x - CGRectGetMinX(r)) / over) * soft((p.y - CGRectGetMinY(r)) / over) * soft((CGRectGetMaxX(r) - p.x) / over) *
           soft((CGRectGetMaxY(r) - p.y) / over);
}

static inline CGPoint
toward(CGPoint a, double x, double y, double t)
{
    return CGPointMake(a.x + (x - a.x) * t, a.y + (y - a.y) * t);
}

static inline double
step_between(double from, double to, double v)
{
    return smooth01((v - from) / (to - from));
}

CIImage *
out_CIPageCurlWithShadowTransition(CIFilter *f)
{
    TWO_IMAGES
    (void)both, (void)time;
    CIImage *reverse = [img(f, kCIInputBacksideImageKey) imageByCroppingToRect:image.extent] ?: image;
    CGRect extent = rect_input(vec(f, kCIInputExtentKey)), paper = image.extent;
    Curl curled = curl(f, CGRectIsEmpty(extent) ? paper : extent);
    double size = fmin(fmax(num(f, @"inputShadowSize"), 0.01), 1) * 0.3045, amount = clamp01(num(f, @"inputShadowAmount")) * fmin(curled.radius / 16, 1);
    /* the front seen through the page, when there's no other back */
    float white = img(f, kCIInputBacksideImageKey) ? 0 : 0.764706f, veil = img(f, kCIInputBacksideImageKey) ? 0 : 0.8f;
    CGRect limits = rect_input(vec(f, @"inputShadowExtent")), casts = CGRectIsEmpty(limits) ? paper : limits;
    CGRect page = CGRectIntegral(CGRectInset(curl_extent(&curled, paper), -2 * curled.radius * size, -2 * curled.radius * size));
    CIImage *turning = ci_kernel(@[ image, reverse ], page, INFINITY, ^(double x, double y, const CISamples *in, float *out) {
      const Curl *k = &curled;
      double depth = curl_depth(k, x, y), v = depth <= 0 ? depth : depth >= 1 ? 9999 * depth : around_curl(depth);
      CGPoint front = depth < 0 ? CGPointMake(x, y) : curl_paper(k, v, x, y), top = curl_top(k, x, y);
      CGPoint back = depth < 0 ? top : curl_paper(k, M_PI - v, x, y);
      float b[4], edge = (float)clamp01((1 - depth) * k->radius);
      ci_sample(&in[0], front.x, front.y, out);
      ci_sample(&in[1], back.x, back.y, b);
      /* the back gets darker toward the fold, with a glint */
      double sl = clamp01(2.5 * (fmax(depth, 0) - 0.6));
      sl = sl > 0.75 ? 0.4 + 15 * (sl - 0.82) * (sl - 0.82) : 0.35 * sl + 0.375 * sl * sl;
      float sheen = (float)sl;
      for (int i = 0; i < 4; i++)
          out[i] *= edge, b[i] *= edge;
      float back_alpha = b[3], grey = mixf(white, 0.701960784f, sheen) * back_alpha;
      over4((float[]){grey, grey, grey, mixf(veil, 1, sheen) * back_alpha}, b);
      {
          /* the page's shadow on what it has uncovered, and on itself */
          double alt = depth <= 0 ? depth : depth >= 0.9 ? depth + 0.5707963 * step_between(0.607, 1.3, depth) : around_curl(depth);
          CGPoint falls_back = toward(curl_paper(k, M_PI - alt, x, y), top.x, top.y, 2 * size);
          CGPoint falls_front = toward(curl_paper(k, alt, x, y), x, y, 2 * size);
          double height = 2 + (1.25 - 2) * step_between(0.5, 1, depth);
          height = 2.3 + (height - 2.3) * out[3];
          double shade = clamp01(soft_rect(casts, falls_back, height * size * k->radius) * soft((1 - depth) / (height * size)));
          if (depth >= 0) {
              double low = fmin(depth * depth, 1.5) * 0.65;
              double under = soft_rect(casts, falls_front, low * size * 2.5 * k->radius) * soft((1 - depth) / (size * 2.5));
              shade = fmax(shade, clamp01(under * (1 - out[3]) * clamp01(depth)));
          }
          over4((float[]){0, 0, 0, (float)(fmin(shade, 0.5) * amount)}, out);
      }
      over4(b, out);
    });
    return [turning imageByCompositingOverImage:target];
}
