/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The filters that draw: rounded and blurred rectangles, gradients, suns and halos, meshes,
 * noise and text; and distances from a mask's shape.
 */
#import "CIKernels.h"
#import <CoreText/CoreText.h>

typedef struct {
    float v[4];
} Pixel;

static Pixel
color_input(CIFilter *f, NSString *key)
{
    Pixel p;
    col(f, key, p.v);
    return p;
}

static inline double
clamp01(double v)
{
    return v < 0 ? 0 : v > 1 ? 1 : v;
}

/* --- rectangles --- */

/* A rectangle with round corners. Smoothness makes the sides bend into them earlier. */
typedef struct {
    double lo[2], hi[2], radius, smooth[2];
} Rounded;

static Rounded
rounded(CGRect r, double radius, double smoothness)
{
    double w = r.size.width, h = r.size.height;
    double R = fmin(fmin(fmax(radius, 0), w / 2), h / 2), s = clamp01(smoothness) * M_SQRT1_2;
    return (Rounded){{CGRectGetMinX(r), CGRectGetMinY(r)}, {CGRectGetMaxX(r), CGRectGetMaxY(r)}, fmax(R, 0.5),
                     {fmin(s, w / (2 * R) - 1), fmin(s, h / (2 * R) - 1)}};
}

/* How far outside the round part of its corner a point is, along an axis: nothing between them. */
static inline double
corner(const Rounded *r, int axis, double p)
{
    double R = r->radius, bend = R * r->smooth[axis], lo = r->lo[axis] + R, hi = r->hi[axis] - R;
    double k = fmax(4 * bend, 1e-6);
    if (p < lo + bend - k / 2)
        return p - lo;
    if (p < lo + bend)
        return -(p - lo - bend) * (p - lo - bend) / k;
    if (p < hi - bend)
        return 0;
    if (p < hi - bend + k / 2)
        return (p - hi + bend) * (p - hi + bend) / k;
    return p - hi;
}

static inline double
coverage(const Rounded *r, double x, double y)
{
    return clamp01(r->radius - hypot(corner(r, 0, x), corner(r, 1, y)) + 0.5);
}

static inline void
tint(Pixel c, double amount, float *out)
{
    for (int i = 0; i < 4; i++)
        out[i] = (float)(c.v[i] * amount);
}

static CIImage *
filled(CIFilter *f, CGRect r)
{
    return [[CIImage imageWithColor:[f valueForKey:kCIInputColorKey]] imageByCroppingToRect:r];
}

CIImage *
out_CIRoundedRectangleGenerator(CIFilter *f)
{
    CGRect r = rect_input(vec(f, kCIInputExtentKey));
    Pixel c = color_input(f, kCIInputColorKey);
    if (CGRectIsEmpty(r) || c.v[3] == 0)
        return [CIImage emptyImage];
    double radius = num(f, kCIInputRadiusKey);
    if (CGRectIsInfinite(r) || fmin(fmin(radius, r.size.width / 2), r.size.height / 2) < 0.01)
        return filled(f, r);
    Rounded shape = rounded(r, radius, num(f, @"inputSmoothness"));
    return ci_generate(r, ^(double x, double y, float *out) { tint(c, coverage(&shape, x, y), out); });
}

CIImage *
out_CIRoundedRectangleStrokeGenerator(CIFilter *f)
{
    CGRect r = rect_input(vec(f, kCIInputExtentKey));
    Pixel c = color_input(f, kCIInputColorKey);
    double radius = fmax(num(f, kCIInputRadiusKey), 0), width = num(f, kCIInputWidthKey), smoothness = num(f, @"inputSmoothness");
    if (CGRectIsEmpty(r) || CGRectIsInfinite(r) || c.v[3] == 0 || width <= 0)
        return [CIImage emptyImage];
    CGRect hole = CGRectInset(r, width, width);
    if (CGRectIsEmpty(hole))
        return out_CIRoundedRectangleGenerator(f);
    Rounded shape = rounded(r, radius, smoothness), inner = rounded(hole, fmax(0.5, shape.radius - width), smoothness);
    return ci_generate(r, ^(double x, double y, float *out) { tint(c, coverage(&shape, x, y) * (1 - coverage(&inner, x, y)), out); });
}

/* From 0 to 1, flat at both ends. */
static inline double
smoother(double t)
{
    t = clamp01(t);
    return t * t * t * ((6 * t - 15) * t + 10);
}

CIImage *
out_CIBlurredRectangleGenerator(CIFilter *f)
{
    CGRect r = rect_input(vec(f, kCIInputExtentKey));
    Pixel c = color_input(f, kCIInputColorKey);
    double sigma = num(f, @"inputSigma"), s = sigma * 2.4;
    if (CGRectIsEmpty(r) || c.v[3] == 0)
        return [CIImage emptyImage];
    if (CGRectIsInfinite(r) || sigma <= 0)
        return filled(f, r);
    return ci_generate(CGRectInset(r, -3 * sigma, -3 * sigma), ^(double x, double y, float *out) {
      double a = smoother((x - CGRectGetMinX(r) + s) / (2 * s)) * smoother((CGRectGetMaxX(r) + s - x) / (2 * s));
      double b = smoother((y - CGRectGetMinY(r) + s) / (2 * s)) * smoother((CGRectGetMaxY(r) + s - y) / (2 * s));
      tint(c, a * b, out);
    });
}

CIImage *
out_CIBlurredRoundedRectangleGenerator(CIFilter *f)
{
    CGRect r = rect_input(vec(f, kCIInputExtentKey));
    Pixel c = color_input(f, kCIInputColorKey);
    double sigma = num(f, @"inputSigma"), s = sigma * 2.4;
    if (sigma <= 0)
        return out_CIRoundedRectangleGenerator(f);
    if (CGRectIsEmpty(r) || c.v[3] == 0)
        return [CIImage emptyImage];
    if (CGRectIsInfinite(r))
        return filled(f, r);
    /* macOS doesn't use the smoothness here */
    Rounded shape = rounded(r, num(f, kCIInputRadiusKey), 0);
    shape.radius = fmax(shape.radius, s / 2);
    double R = shape.radius;
    CGRect inner = CGRectMake(r.origin.x + R, r.origin.y + R, r.size.width - 2 * R, r.size.height - 2 * R);
    return ci_generate(CGRectInset(r, -3 * sigma, -3 * sigma), ^(double x, double y, float *out) {
      double d = hypot(corner(&shape, 0, x), corner(&shape, 1, y)) - R;
      if (d < -0.99 * R)
          d = fmax(fmax(inner.origin.x - x, inner.origin.y - y),
                   fmax(x - inner.origin.x - inner.size.width, y - inner.origin.y - inner.size.height)) - R;
      tint(c, 1 - smoother((d + s) / (2 * s)), out);
    });
}

/* --- gradients --- */

CIImage *
out_CIGaussianGradient(CIFilter *f)
{
    CGPoint c = point(f, kCIInputCenterKey);
    double radius = num(f, kCIInputRadiusKey);
    Pixel a = color_input(f, @"inputColor0"), b = color_input(f, @"inputColor1");
    CGRect extent = b.v[3] == 0 ? around(c, radius) : CGRectInfinite; /* nothing past where it fades to clear */
    return ci_generate(extent, ^(double x, double y, float *out) {
      float t = (float)smooth01(hypot(x - c.x, y - c.y) / radius);
      for (int i = 0; i < 4; i++)
          out[i] = mixf(a.v[i], b.v[i], t);
    });
}

/* macOS's dither: a number from a place, by remainders. */
static double
dither_noise(double px, double py)
{
    double x = (13 * px + 1111) / 17, y = (11 * py + 7777) / 19, m = 37;
    double n = fmod(y * x + y, m);
    n = fmod(y * n + x, m);
    n = fmod(x * n, m);
    return fmod(x * n, m) / m;
}

CIImage *
out_CIHueSaturationValueGradient(CIFilter *f)
{
    double value = num(f, @"inputValue"), radius = num(f, kCIInputRadiusKey), soft = num(f, @"inputSoftness"), dither = num(f, @"inputDither") / 256;
    CGColorSpaceRef space = (__bridge CGColorSpaceRef)[f valueForKey:@"inputColorSpace"];
    if (radius <= 0)
        return [CIImage emptyImage];
    BOOL linear = space && CFGetTypeID(space) == CGColorSpaceGetTypeID() && ci_space_is_linear(space);
    return ci_generate(CGRectMake(0, 0, 2 * radius, 2 * radius), ^(double x, double y, float *out) {
      double dx = x - radius, dy = y - radius, len = hypot(dx, dy), h = atan2(dy, dx) * 3 / M_PI;
      double turn[3] = {h, h - 2, h + 2}, grain = dither > 0 ? (dither_noise(floor(x), floor(y)) - 0.5) * dither : 0;
      double edge = clamp01(radius - len);
      for (int i = 0; i < 3; i++) {
          double c = clamp01(fabs(3 - fabs(turn[i])) - 1);
          c += (smooth01(c) - c) * soft;
          c = (1 + (c - 1) * clamp01(len / radius)) * value + grain;
          out[i] = (float)edge * (linear ? (float)c : ci_linear_from_srgb((float)c));
      }
      out[3] = (float)edge;
    });
}

/* --- light --- */

/* How bright the striation is in a direction: the red of the noise along a circle in it. As the time goes
   from 0 to 1, the circle goes once around another. */
static double
striation(const uint8_t *noise, double dx, double dy, double d, double time)
{
    double u = 128 + 30 * cos(2 * M_PI * time) + (d > 0 ? dx / d * 50 : 0) - 0.5;
    double v = 256 - (128 + 30 * sin(2 * M_PI * time) + (d > 0 ? dy / d * 50 : 0)) - 0.5;
    int x = (int)floor(u), y = (int)floor(v);
    double red = 0;
    for (int k = 0; k < 4; k++)
        red += (k & 1 ? u - x : 1 - u + x) * (k & 2 ? v - y : 1 - v + y) * noise[((y + (k >> 1)) * CI_NOISE + x + (k & 1)) * 4] / 255;
    return red;
}

CIImage *
out_CISunbeamsGenerator(CIFilter *f)
{
    CGPoint c = point(f, kCIInputCenterKey);
    Pixel color = color_input(f, kCIInputColorKey);
    double radius = num(f, @"inputSunRadius"), reach = radius * num(f, @"inputMaxStriationRadius"), time = num(f, kCIInputTimeKey);
    double strength = num(f, @"inputStriationStrength"), contrast = num(f, @"inputStriationContrast");
    const uint8_t *noise = ci_noise();
    return ci_generate(around(c, reach), ^(double x, double y, float *out) {
      double dx = x - c.x, dy = y - c.y, d = hypot(dx, dy);
      double ray = striation(noise, dx, dy, d, time) * strength * contrast + (1 - contrast) * strength / 2;
      double sun = radius * radius / (d * d + 1e-4), fade = clamp01(1 - d / reach);
      for (int i = 0; i < 4; i++)
          out[i] = (float)((sun * color.v[i] + ray) * fade);
      out[3] = clampf(out[3], 0, 1);
    });
}

CIImage *
out_CILenticularHaloGenerator(CIFilter *f)
{
    CGPoint c = point(f, kCIInputCenterKey);
    Pixel color = color_input(f, kCIInputColorKey);
    double radius = num(f, @"inputHaloRadius"), width = num(f, @"inputHaloWidth"), time = num(f, kCIInputTimeKey);
    double apart = width * (1 - num(f, @"inputHaloOverlap"));
    double strength = num(f, @"inputStriationStrength"), contrast = num(f, @"inputStriationContrast");
    const uint8_t *noise = ci_noise();
    return ci_generate(around(c, radius + 2 * apart + width), ^(double x, double y, float *out) {
      double dx = x - c.x, dy = y - c.y, d = hypot(dx, dy);
      double ray = striation(noise, dx, dy, d, time) * strength * contrast + (1 - contrast) * strength / 2;
      for (int i = 0; i < 3; i++) { /* red outside, blue inside */
          double ring = clamp01((d - radius - (2 - i) * apart) / width);
          out[i] = (float)(ray * smooth01(2 * fmin(ring, 1 - ring))) * color.v[i];
      }
      out[3] = fminf(fmaxf(fmaxf(out[0], out[1]), out[2]), 1);
    });
}

CIImage *
out_CIStarShineGenerator(CIFilter *f)
{
    CGPoint center = point(f, kCIInputCenterKey);
    Pixel color = color_input(f, kCIInputColorKey);
    double radius = num(f, kCIInputRadiusKey), reach = radius * num(f, @"inputCrossScale"), width = num(f, @"inputCrossWidth");
    double angle = num(f, @"inputCrossAngle"), c = cos(angle), s = sin(angle);
    double opacity = pow(10, num(f, @"inputCrossOpacity")), epsilon = pow(10, num(f, @"inputEpsilon"));
    return ci_generate(CGRectInfinite, ^(double x, double y, float *out) {
      double dx = x - center.x, dy = y - center.y, d = hypot(dx, dy);
      double a = radius / fmax(fabs(dx * c + dy * s) / width + epsilon, 1e-7), b = radius / fmax(fabs(dy * c - dx * s) / width + epsilon, 1e-7);
      double cross = a * a * a * b * b * b * opacity, fade = clamp01(1 - d / reach), star = radius * radius / (d * d);
      for (int i = 0; i < 4; i++)
          out[i] = (float)fmin(star * color.v[i] + fade * fade * cross, 1e30);
      out[3] = fminf(out[3], 1);
    });
}

/* --- lines --- */

static double
from_segment(const double *s, double x, double y)
{
    double vx = x - s[0], vy = y - s[1], dx = s[2] - s[0], dy = s[3] - s[1];
    if (vx * dx + vy * dy < 0)
        return hypot(vx, vy);
    if ((x - s[2]) * dx + (y - s[3]) * dy >= 0)
        return hypot(x - s[2], y - s[3]);
    return fabs(vx * dy - vy * dx) / fmax(hypot(dx, dy), 0.01);
}

CIImage *
out_CIMeshGenerator(CIFilter *f)
{
    NSArray *mesh = [f valueForKey:@"inputMesh"];
    double half = num(f, kCIInputWidthKey) / 2;
    Pixel color = color_input(f, kCIInputColorKey);
    if (![mesh isKindOfClass:[NSArray class]] || !mesh.count || half < 0.001 || color.v[3] < 1e-5)
        return [CIImage emptyImage];
    double opacity = fmin(half, 1), h = fmax(half, 1); /* a line thinner than two pixels is fainter */
    CIImage *all = nil;
    /* In lots of at most 32, each over the ones before; within one, lines join. */
    for (NSUInteger at = 0, n; at < mesh.count; at += n) {
        for (n = 32; n > mesh.count - at;)
            n /= 2;
        NSMutableData *lines = [NSMutableData dataWithLength:n * 4 * sizeof(double)];
        double *s = lines.mutableBytes, x0 = INFINITY, y0 = INFINITY, x1 = -INFINITY, y1 = -INFINITY;
        for (NSUInteger i = 0; i < n; i++) {
            CIVector *v = mesh[at + i];
            double *l = s + i * 4;
            l[0] = v.X, l[1] = v.Y, l[2] = v.Z, l[3] = v.W;
            x0 = fmin(x0, fmin(l[0], l[2])), x1 = fmax(x1, fmax(l[0], l[2]));
            y0 = fmin(y0, fmin(l[1], l[3])), y1 = fmax(y1, fmax(l[1], l[3]));
        }
        CIImage *some = ci_generate(CGRectMake(x0 - h, y0 - h, x1 - x0 + 2 * h, y1 - y0 + 2 * h), ^(double x, double y, float *out) {
          const double *l = lines.bytes;
          double d = INFINITY;
          for (NSUInteger i = 0; i < n; i++)
              d = fmin(d, from_segment(l + i * 4, x, y));
          tint(color, smooth01(h - d) * opacity, out);
        });
        all = all ? [some imageByCompositingOverImage:all] : some;
    }
    return all;
}

/* --- noise --- */

CIImage *
out_CIRandomGenerator(CIFilter *f)
{
    (void)f;
    const uint8_t *noise = ci_noise();
    return ci_generate(CGRectInfinite, ^(double x, double y, float *out) {
      size_t ix = (size_t)(fract(x / CI_NOISE) * CI_NOISE), iy = CI_NOISE - 1 - (size_t)(fract(y / CI_NOISE) * CI_NOISE);
      const uint8_t *p = noise + (iy * CI_NOISE + ix) * 4;
      for (int i = 0; i < 4; i++)
          out[i] = p[i] / 255.0f;
    });
}

/* --- text --- */

static CIImage *
text_image(NSAttributedString *text, double scale, double padding)
{
    if (!text.length || scale <= 0)
        return nil;
    CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)text);
    CGSize size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRangeMake(0, (CFIndex)text.length), NULL, CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX), NULL);
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)text);
    CGRect ink = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
    CFRelease(line);
    /* room for what sticks out of the advances */
    double before = ink.origin.x < 0 ? ceil(-ink.origin.x - 0.001) : 0, width = fmax(size.width, CGRectGetMaxX(ink)) + before;
    CGPathRef path = CGPathCreateWithRect(CGRectMake(0, 0, width, size.height), NULL);
    CTFrameRef frame = CTFramesetterCreateFrame(setter, CFRangeMake(0, (CFIndex)text.length), path, NULL);
    CGPathRelease(path);
    CFRelease(setter);
    int pad = (int)fmin(fmax(ceil(padding), 0), 200);
    size_t w = (size_t)(ceil(width * scale - 0.001) + 2 * pad), h = (size_t)(ceil(size.height * scale - 0.001) + 2 * pad);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, w * 4, srgb, (uint32_t)kCGImageAlphaPremultipliedLast | (uint32_t)kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(srgb);
    CIImage *image = nil;
    if (c) {
        CGContextSetShouldSmoothFonts(c, false);
        CGContextTranslateCTM(c, before, 0);
        CGContextTranslateCTM(c, pad, pad);
        CGContextScaleCTM(c, scale, scale);
        CTFrameDraw(frame, c);
        CGImageRef made = CGBitmapContextCreateImage(c);
        image = [CIImage imageWithCGImage:made];
        CGImageRelease(made);
        CGContextRelease(c);
    }
    CFRelease(frame);
    return image;
}

CIImage *
out_CIAttributedTextImageGenerator(CIFilter *f)
{
    id text = [f valueForKey:@"inputText"];
    return [text isKindOfClass:[NSAttributedString class]] ? text_image(text, num(f, @"inputScaleFactor"), num(f, @"inputPadding")) : nil;
}

CIImage *
out_CITextImageGenerator(CIFilter *f)
{
    NSString *text = [f valueForKey:@"inputText"], *name = [f valueForKey:@"inputFontName"];
    if (![text isKindOfClass:[NSString class]] || ![name isKindOfClass:[NSString class]])
        return nil;
    CTFontRef font = CTFontCreateWithName((__bridge CFStringRef)name, num(f, @"inputFontSize"), NULL);
    NSAttributedString *styled = [[[NSAttributedString alloc] initWithString:text attributes:@{(__bridge id)kCTFontAttributeName: (__bridge id)font}] autorelease];
    CFRelease(font);
    return text_image(styled, num(f, @"inputScaleFactor"), num(f, @"inputPadding"));
}

/* --- distances --- */

/* The nearest pixel that is inside the mask (or outside it) to each pixel, found by looking at ones farther
   and then nearer, as macOS does (a jump flood: now and then it's not quite the nearest). */
typedef struct {
    float x, y; /* INFINITY: none found */
} Seed;

static void
flood(Seed **seeds, size_t w, size_t h, int stride)
{
    Seed *from = *seeds, *to = malloc(w * h * sizeof *to);
    ci_rows(h, ^(size_t y) {
      for (size_t x = 0; x < w; x++) {
          Seed best = {INFINITY, INFINITY};
          double least = 1e9;
          for (int i = -1; i <= 1; i++)
              for (int j = -1; j <= 1; j++) {
                  long sx = (long)x + i * stride, sy = (long)y + j * stride;
                  if (sx < 0 || sy < 0 || sx >= (long)w || sy >= (long)h)
                      continue;
                  Seed s = from[(size_t)sy * w + (size_t)sx];
                  double d = isinf(s.x) ? INFINITY : hypot(s.x - (double)x, s.y - (double)y);
                  if (d < least)
                      least = d, best = s;
              }
          to[y * w + x] = best;
      }
    });
    free(from);
    *seeds = to;
}

static CIImage *
distances(CIFilter *f, BOOL within)
{
    IMAGE_OR_NIL(in, kCIInputImageKey)
    double farthest = num(f, @"inputMaximumDistance");
    if (farthest <= 0 || CGRectIsInfinite(in.extent) || CGRectIsEmpty(in.extent))
        return nil;
    CGRect area = CGRectIntegral(CGRectInset(in.extent, -farthest, -farthest));
    CIImage *image = ci_image(area, ^CIBuf(CGRect r) {
      CIBuf mask = ci_render(in, area), out = ci_buf_alloc(r);
      size_t w = mask.w, h = mask.h;
      CGRect e = CGRectOffset(CGRectIntegral(in.extent), -area.origin.x, -area.origin.y);
      Seed *inside = malloc(w * h * sizeof *inside), *outside = malloc(w * h * sizeof *outside);
      for (size_t y = 0; y < h; y++)
          for (size_t x = 0; x < w; x++) {
              Seed here = {(float)x, (float)y}, none = {INFINITY, INFINITY};
              BOOL is = mask.px[(y * w + x) * 4] > 0.5f;
              inside[y * w + x] = is ? here : none;
              outside[y * w + x] = is || !CGRectContainsPoint(e, CGPointMake(x + 0.5, y + 0.5)) ? none : here;
          }
      int first = 1;
      while (first * 2 <= farthest)
          first *= 2;
      for (int stride = first; stride; stride /= 2) {
          flood(&inside, w, h, stride);
          if (within)
              flood(&outside, w, h, stride);
      }
      for (size_t y = 0; y < out.h; y++)
          for (size_t x = 0; x < out.w; x++) {
              size_t mx = x + (size_t)(r.origin.x - area.origin.x), my = y + (size_t)(r.origin.y - area.origin.y), i = my * w + mx;
              Seed a = inside[i], b = outside[i];
              BOOL is = mask.px[i * 4] > 0.5f;
              double d = isinf(a.x) ? 1 : is ? 0 : clamp01(hypot(a.x - (double)mx, a.y - (double)my) / farthest);
              if (within && !isinf(a.x)) {
                  if (isinf(b.x))
                      d = -1;
                  else if (is)
                      d = -clamp01(hypot(b.x - (double)mx, b.y - (double)my) / farthest);
              }
              float *o = ci_buf_at(out, x, y);
              o[0] = (float)d, o[3] = 1;
          }
      free(inside);
      free(outside);
      ci_buf_free(mask);
      return out;
    });
    return [image imageByClampingToExtent];
}

CIImage *out_CIDistanceGradientFromRedMask(CIFilter *f) { return distances(f, NO); }
CIImage *out_CISignedDistanceGradientFromRedMask(CIFilter *f) { return distances(f, YES); }
