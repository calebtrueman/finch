/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Sampling images, and images made pixel by pixel from a function of their position: what
 * the filters that bend, tile, mix and draw are made with (CIKernels.h).
 */
#import "CIKernels.h"
#include <dispatch/dispatch.h>

void
ci_rows(size_t h, void (^row)(size_t y))
{
    enum { CHUNK = 8 };
    if (h <= CHUNK) {
        for (size_t y = 0; y < h; y++)
            row(y);
        return;
    }
    dispatch_apply((h + CHUNK - 1) / CHUNK, DISPATCH_APPLY_AUTO, ^(size_t i) {
      for (size_t y = i * CHUNK; y < h && y < (i + 1) * CHUNK; y++)
          row(y);
    });
}

static CISamples
samples(CIImage *image, CGRect need, BOOL encoded)
{
    CISamples s = {.encoded = encoded && [image _finchIsEncodedSource], .nearest = [image _finchIsNearest]};
    CGRect r = image ? CGRectIntersection(need, image.extent) : CGRectNull;
    s.b = ci_render(image, CGRectIsEmpty(r) ? CGRectZero : r);
    if (s.encoded)
        for (size_t i = 0; i < s.b.w * s.b.h; i++) {
            float *p = s.b.px + i * 4;
            for (int c = 0; c < 3; c++)
                p[c] = p[3] > 0 ? ci_srgb_from_linear(p[c] / p[3]) * p[3] : 0;
        }
    return s;
}

CISamples ci_samples(CIImage *image, CGRect need) { return samples(image, need, YES); }

void
ci_sample(const CISamples *s, double x, double y, float *out)
{
    if (!(fabs(x) < 1e9 && fabs(y) < 1e9)) {
        out[0] = out[1] = out[2] = out[3] = 0;
        return;
    }
    if (s->nearest)
        x = floor(x) + 0.5, y = floor(y) + 0.5;
    sample_buf(s->b, x, y, out);
    if (s->encoded)
        for (int c = 0; c < 3; c++)
            out[c] = out[3] > 0 ? ci_linear_from_srgb(out[c] / out[3]) * out[3] : 0;
}

CIImage *
ci_in_linear_light(CIImage *image)
{
    return ci_image(image.extent, ^CIBuf(CGRect r) { return ci_render(image, r); });
}

CIImage *
ci_generate(CGRect extent, void (^pixel)(double x, double y, float *out))
{
    void (^fn)(double, double, float *) = [[pixel copy] autorelease];
    return ci_image(extent, ^CIBuf(CGRect r) {
      CIBuf out = ci_buf_alloc(r);
      ci_rows(out.h, ^(size_t y) {
        for (size_t x = 0; x < out.w; x++)
            fn(out.r.origin.x + x + 0.5, out.r.origin.y + y + 0.5, ci_buf_at(out, x, y));
      });
      return out;
    });
}

/* What of an image a rectangle needs: near it, or all there is (as far as is reasonable, when it's infinite). */
static CGRect
needed(CIImage *image, CGRect r, double reach)
{
    if (isinf(reach))
        return CGRectIsInfinite(image.extent) ? CGRectInset(r, -1024, -1024) : image.extent;
    return CGRectInset(r, -ceil(reach) - 1, -ceil(reach) - 1);
}

CIImage *
ci_warp(CIImage *in, CGRect extent, CIWarp from)
{
    CIWarp map = [[from copy] autorelease];
    return ci_image(extent, ^CIBuf(CGRect r) {
      CIBuf out = ci_buf_alloc(r);
      size_t n = out.w * out.h;
      double *at = malloc((n ? n : 1) * 2 * sizeof(double));
      ci_rows(out.h, ^(size_t y) {
        for (size_t x = 0; x < out.w; x++) {
            double *p = at + (y * out.w + x) * 2;
            map(out.r.origin.x + x + 0.5, out.r.origin.y + y + 0.5, &p[0], &p[1]);
        }
      });
      double x0 = INFINITY, y0 = INFINITY, x1 = -INFINITY, y1 = -INFINITY;
      for (size_t i = 0; i < n; i++) {
          double x = at[i * 2], y = at[i * 2 + 1];
          if (!(fabs(x) < 1e6 && fabs(y) < 1e6))
              continue;
          x0 = fmin(x0, x), x1 = fmax(x1, x), y0 = fmin(y0, y), y1 = fmax(y1, y);
      }
      if (x0 <= x1) {
          CGRect need = CGRectMake(x0 - 1, y0 - 1, x1 - x0 + 2, y1 - y0 + 2);
          if (CGRectIsInfinite(in.extent) && (need.size.width > 8192 || need.size.height > 8192))
              need = CGRectIntersection(need, needed(in, r, INFINITY));
          CISamples s = ci_samples(in, CGRectIntegral(need));
          const CISamples *sp = &s;
          ci_rows(out.h, ^(size_t y) {
            for (size_t x = 0; x < out.w; x++) {
                const double *p = at + (y * out.w + x) * 2;
                ci_sample(sp, p[0], p[1], ci_buf_at(out, x, y));
            }
          });
          ci_buf_free(s.b);
      }
      free(at);
      return out;
    });
}

CIImage *
ci_combine(NSArray<CIImage *> *images, CGRect extent, void (^pixel)(double x, double y, const float *const *in, float *out))
{
    void (^fn)(double, double, const float *const *, float *) = [[pixel copy] autorelease];
    NSUInteger n = MIN(images.count, 8);
    return ci_image(extent, ^CIBuf(CGRect r) {
      CIBuf out = ci_buf_alloc(r);
      CIBuf *in = calloc(n + 1, sizeof *in);
      for (NSUInteger i = 0; i < n; i++)
          in[i] = ci_render(images[i], r);
      ci_rows(out.h, ^(size_t y) {
        const float *p[8];
        for (size_t x = 0; x < out.w; x++) {
            for (NSUInteger i = 0; i < n; i++)
                p[i] = ci_buf_at(in[i], x, y);
            fn(out.r.origin.x + x + 0.5, out.r.origin.y + y + 0.5, p, ci_buf_at(out, x, y));
        }
      });
      for (NSUInteger i = 0; i < n; i++)
          ci_buf_free(in[i]);
      free(in);
      return out;
    });
}

CIImage *
ci_kernel(NSArray<CIImage *> *images, CGRect extent, double reach, void (^pixel)(double x, double y, const CISamples *s, float *out))
{
    void (^fn)(double, double, const CISamples *, float *) = [[pixel copy] autorelease];
    return ci_image(extent, ^CIBuf(CGRect r) {
      CIBuf out = ci_buf_alloc(r);
      NSUInteger n = images.count;
      CISamples *in = calloc(n + 1, sizeof *in);
      for (NSUInteger i = 0; i < n; i++)
          in[i] = samples(images[i], needed(images[i], r, reach), NO); /* in linear light, not as ci_warp */
      ci_rows(out.h, ^(size_t y) {
        for (size_t x = 0; x < out.w; x++)
            fn(out.r.origin.x + x + 0.5, out.r.origin.y + y + 0.5, in, ci_buf_at(out, x, y));
      });
      for (NSUInteger i = 0; i < n; i++)
          ci_buf_free(in[i].b);
      free(in);
      return out;
    });
}
