/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the filters' kernels are written with: reading a filter's inputs, sampling images,
 * and making images from a function of where a pixel is. Positions are Core Image's: a
 * pixel's centre is at x + 0.5, y + 0.5, y going up.
 */
#import "CoreImage_Finch.h"

#pragma GCC visibility push(hidden)

/* --- reading inputs --- */

static inline double
num(CIFilter *f, NSString *key)
{
    return [[f valueForKey:key] doubleValue];
}

static inline CIImage *
img(CIFilter *f, NSString *key)
{
    id v = [f valueForKey:key];
    return [v isKindOfClass:[CIImage class]] ? v : nil;
}

static inline CIVector *
vec(CIFilter *f, NSString *key)
{
    id v = [f valueForKey:key];
    return [v isKindOfClass:[CIVector class]] ? v : nil;
}

static inline void
col(CIFilter *f, NSString *key, float *out)
{
    id v = [f valueForKey:key];
    if ([v isKindOfClass:[CIColor class]])
        [(CIColor *)v _finchWorkingComponents:out];
    else
        out[0] = out[1] = out[2] = out[3] = 0;
}

/* Unpremultiplied, in the working space. */
static inline void
col_straight(CIFilter *f, NSString *key, float *out)
{
    col(f, key, out);
    if (out[3] > 0)
        for (int i = 0; i < 3; i++)
            out[i] /= out[3];
}

static inline CGAffineTransform
transform(CIFilter *f, NSString *key)
{
    id v = [f valueForKey:key];
    CGAffineTransform t = CGAffineTransformIdentity;
    if ([v isKindOfClass:[NSAffineTransform class]]) {
        NSAffineTransformStruct s = [v transformStruct];
        t = CGAffineTransformMake(s.m11, s.m12, s.m21, s.m22, s.tX, s.tY);
    } else if ([v isKindOfClass:[NSValue class]]) {
        [v getValue:&t];
    }
    return t;
}

static inline CGRect
rect_input(CIVector *v)
{
    CGRect r = [v CGRectValue];
    /* Apple's "infinite" default, as its vector rounds it */
    if (r.size.width > 1e307 || r.size.height > 1e307)
        return CGRectInfinite;
    return r;
}

static const float kLuma[3] = {0.2125f, 0.7154f, 0.0721f};

static inline float
luma(const float *p)
{
    return p[0] * kLuma[0] + p[1] * kLuma[1] + p[2] * kLuma[2];
}

static inline float
mixf(float a, float b, float t)
{
    return a + (b - a) * t;
}

static inline float
clampf(float v, float lo, float hi)
{
    return v < lo ? lo : v > hi ? hi : v;
}

#define IMAGE_OR_NIL(var, key)                                                                                  \
    CIImage *var = img(f, key);                                                                                 \
    if (!var)                                                                                                   \
        return nil;

/* Sample a rendered buffer at CoreImage pixel coordinates, with transparent edges. */
static inline void
sample_buf(CIBuf b, double x, double y, float *out)
{
    double fx = x - b.r.origin.x - 0.5, fy = y - b.r.origin.y - 0.5;
    long x0 = (long)floor(fx), y0 = (long)floor(fy);
    float tx = (float)(fx - x0), ty = (float)(fy - y0);
    out[0] = out[1] = out[2] = out[3] = 0;
    for (int j = 0; j < 2; j++)
        for (int i = 0; i < 2; i++) {
            long sx = x0 + i, sy = y0 + j;
            if (sx < 0 || sy < 0 || sx >= (long)b.w || sy >= (long)b.h)
                continue;
            float weight = (i ? tx : 1 - tx) * (j ? ty : 1 - ty);
            const float *p = ci_buf_at(b, (size_t)sx, (size_t)sy);
            for (int c = 0; c < 4; c++)
                out[c] += p[c] * weight;
        }
}

/* --- sampling --- */

/* An image rendered to be sampled anywhere. A picture in its own encoding is sampled there (its sRGB
   values are mixed, not the light), as Apple's samplers do. */
typedef struct {
    CIBuf b;
    BOOL encoded, nearest;
} CISamples;

CISamples ci_samples(CIImage *image, CGRect need); /* what's inside its extent; free with ci_buf_free */
void ci_sample(const CISamples *s, double x, double y, float *out); /* bilinear, clear around it */
static inline float
ci_sample_red(const CISamples *s, double x, double y)
{
    float p[4];
    ci_sample(s, x, y, p);
    return p[0];
}

/* The same image, sampled in linear light whatever its source. */
CIImage *ci_in_linear_light(CIImage *image);

/* The rows 0..<h, shared among the processors. */
void ci_rows(size_t h, void (^row)(size_t y));

/* Where each pixel of the output comes from in the input. */
typedef void (^CIWarp)(double x, double y, double *sx, double *sy);
CIImage *ci_warp(CIImage *in, CGRect extent, CIWarp from);
/* Each pixel a function of its position. */
CIImage *ci_generate(CGRect extent, void (^pixel)(double x, double y, float *out));
/* Each pixel a function of the images' at the same place. */
CIImage *ci_combine(NSArray<CIImage *> *images, CGRect extent, void (^pixel)(double x, double y, const float *const *in, float *out));
/* Each pixel a function of samples of the images, no further than reach from it (INFINITY: anywhere). */
CIImage *ci_kernel(NSArray<CIImage *> *images, CGRect extent, double reach, void (^pixel)(double x, double y, const CISamples *s, float *out));

/* Noise as macOS's: CI_NOISE squared pixels, RGBA, the top row first (CITransitionFilters.m). */
enum { CI_NOISE = 256 };
const uint8_t *ci_noise(void);

/* --- shared kernels (CIFilterTable.m) --- */

CIImage *convolve(CIImage *in, int n, const float *k, CGRect extent);
/* A kernel given by a weight function over a square of radius n; the weights are made to add up to 1. */
CIImage *convolve2d(CIImage *in, int n, float (^weight)(int dx, int dy), CGRect extent);
CIImage *gaussian(CIImage *in, double sigma);
/* The mean over a disc: its edge spread over soft pixels, its rim (size of the radius) brighter by ring. */
CIImage *ci_disc(CIImage *in, float radius, float soft, float size, float ring);
/* What CINoiseReduction does, and the line drawings start with. */
CIImage *ci_without_noise(CIImage *in, CGRect extent, double level, double sharpness);
CIImage *generator(float (^weight)(double x, double y), const float *c0, const float *c1);
typedef float (^BlendFn)(float cb, float cs); /* the backdrop's, the source's */
CIImage *blend(CIFilter *f, BlendFn fn);
void rgb_to_hsv(const float *rgb, float *hsv);
void hsv_to_rgb(const float *hsv, float *rgb);

static inline CGPoint
point(CIFilter *f, NSString *key)
{
    return [vec(f, key) CGPointValue];
}

static inline CGRect
around(CGPoint c, double r)
{
    return CGRectMake(c.x - r, c.y - r, 2 * r, 2 * r);
}

static inline double
smooth01(double t)
{
    t = t < 0 ? 0 : t > 1 ? 1 : t;
    return t * t * (3 - 2 * t);
}

static inline double
fract(double v)
{
    return v - floor(v);
}

#include "CIFilterOutputs.inc"

#pragma GCC visibility pop
