/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The filters that draw an image another way: as halftones, cells, glows and edges.
 */
#import "CIKernels.h"

/* --- halftones --- */

typedef enum { SCREEN_DOTS, SCREEN_HATCHES, SCREEN_LINES } Screen;

static inline double
dots(double u, double v, double contrast)
{
    return (sin(fract(u) * 2 * M_PI) + sin(fract(v) * 2 * M_PI)) / 4 * (0.995 - 1 / contrast) + 0.5;
}

static inline float
inked(double value, double pattern, double contrast)
{
    return clampf((float)((value - pattern) * contrast + 0.5), 0, 1);
}

/* How steeply the pattern goes from black to white. */
static double
contrast_of(CIFilter *f)
{
    return 1 / fmax(1 - num(f, kCIInputSharpnessKey), 1e-5);
}

static CIImage *
screened(CIFilter *f, Screen kind)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double angle = num(f, kCIInputAngleKey), w = num(f, kCIInputWidthKey), k = contrast_of(f), cs = cos(angle) / w, sn = sin(angle) / w;
    return ci_combine(@[ in ], in.extent, ^(double x, double y, const float *const *p, float *o) {
      double u = (x - c.x) * cs + (y - c.y) * sn + c.x, v = (y - c.y) * cs - (x - c.x) * sn + c.y, pattern;
      double fu = fract(u), fv = fract(v);
      fu = 2 * fmin(fu, 1 - fu), fv = 2 * fmin(fv, 1 - fv);
      if (kind == SCREEN_DOTS)
          pattern = dots(u, v, k);
      else if (kind == SCREEN_HATCHES)
          pattern = fmin(fu, fv / 2 + 0.5);
      else
          pattern = fu;
      o[3] = p[0][3];
      o[0] = o[1] = o[2] = inked(luma(p[0]), pattern, k) * o[3];
    });
}

CIImage *out_CIDotScreen(CIFilter *f) { return screened(f, SCREEN_DOTS); }
CIImage *out_CIHatchedScreen(CIFilter *f) { return screened(f, SCREEN_HATCHES); }
CIImage *out_CILineScreen(CIFilter *f) { return screened(f, SCREEN_LINES); }

CIImage *
out_CICircularScreen(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double w = num(f, kCIInputWidthKey), k = contrast_of(f);
    return ci_combine(@[ in ], in.extent, ^(double x, double y, const float *const *p, float *o) {
      double d = fract(hypot(x - c.x, y - c.y) / w);
      o[3] = p[0][3];
      o[0] = o[1] = o[2] = inked(luma(p[0]), 2 * fmin(d, 1 - d), k) * o[3];
    });
}

/* Four inks, each a screen of dots at the angle it's printed at. */
CIImage *
out_CICMYKHalftone(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint c = point(f, kCIInputCenterKey);
    double angle = num(f, kCIInputAngleKey), w = num(f, kCIInputWidthKey), k = contrast_of(f);
    float gcr = (float)num(f, @"inputGCR"), ucr = (float)num(f, @"inputUCR");
    static const double turns[4] = {75, 15, 0, 45}; /* cyan, magenta, yellow, black */
    struct {
        double cs[4], sn[4];
    } t;
    for (int i = 0; i < 4; i++)
        t.cs[i] = cos(angle + turns[i] * M_PI / 180) / w, t.sn[i] = sin(angle + turns[i] * M_PI / 180) / w;
    return ci_combine(@[ in ], in.extent, ^(double x, double y, const float *const *p, float *o) {
      float ink[4], a = p[0][3], least = 1;
      for (int i = 0; i < 3; i++)
          ink[i] = 1 - clampf(p[0][i], 0, a), least = fminf(least, ink[i]);
      ink[3] = least * gcr * least * gcr;
      for (int i = 0; i < 3; i++)
          ink[i] -= ink[3] * ucr;
      o[0] = o[1] = o[2] = o[3] = a;
      for (int i = 0; i < 4; i++) {
          double dx = x - c.x, dy = y - c.y;
          float covered = inked(ink[i], dots(dx * t.cs[i] + dy * t.sn[i] + c.x, dy * t.cs[i] - dx * t.sn[i] + c.y, k), k);
          for (int j = 0; j < 3; j++)
              if (i == 3 || i == j) /* an ink takes its own colour's light, black takes all */
                  o[j] = clampf(o[j] * (1 - covered), 0, 1);
          o[3] = clampf(o[3], 0, 1);
      }
    });
}
