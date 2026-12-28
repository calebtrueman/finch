/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The filters that reduce an image to a few pixels: extremes, averages, histograms and
 * clusters of colours; and those that put such results to use.
 */
#import "CIKernels.h"

/* The part of the image a reduction looks at. */
static CGRect
area_of(CIFilter *f, CIImage *in)
{
    CGRect e = CGRectIntersection([vec(f, kCIInputExtentKey) CGRectValue], in.extent);
    return CGRectIsNull(e) || CGRectIsInfinite(e) ? CGRectNull : CGRectIntegral(e);
}

/* n pixels in a row from the origin, each worked out from all of the area. */
static CIImage *
reduced(CIFilter *f, size_t n, void (^reduce)(CIBuf area, float *out))
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGRect e = area_of(f, in);
    if (CGRectIsEmpty(e))
        return [CIImage emptyImage];
    return ci_image(CGRectMake(0, 0, n, 1), ^CIBuf(CGRect r) {
      CIBuf out = ci_buf_alloc(r), area = ci_render(in, e);
      float *v = calloc(n, 4 * sizeof(float));
      reduce(area, v);
      ci_buf_free(area);
      for (size_t y = 0; y < out.h; y++)
          for (size_t x = 0; x < out.w; x++) {
              double at = r.origin.x + (double)x;
              if (at >= 0 && at < (double)n && r.origin.y + (double)y == 0)
                  memcpy(ci_buf_at(out, x, y), v + (size_t)at * 4, 4 * sizeof(float));
          }
      free(v);
      return out;
    });
}

/* --- extremes --- */

CIImage *
out_CIAreaMinMax(CIFilter *f)
{
    return reduced(f, 2, ^(CIBuf a, float *out) {
      memcpy(out, a.px, 4 * sizeof(float));
      memcpy(out + 4, a.px, 4 * sizeof(float));
      for (size_t i = 0; i < a.w * a.h * 4; i++)
          out[i % 4] = fminf(out[i % 4], a.px[i]), out[4 + i % 4] = fmaxf(out[4 + i % 4], a.px[i]);
    });
}

/* The least red in red, the most in green. */
CIImage *
out_CIAreaMinMaxRed(CIFilter *f)
{
    return reduced(f, 1, ^(CIBuf a, float *out) {
      out[0] = out[1] = a.px[0];
      for (size_t i = 0; i < a.w * a.h; i++)
          out[0] = fminf(out[0], a.px[i * 4]), out[1] = fmaxf(out[1], a.px[i * 4]);
      out[3] = 1;
    });
}

/* The mean red in red, the most in green. */
CIImage *
out_CIAreaAverageMaximumRed(CIFilter *f)
{
    return reduced(f, 1, ^(CIBuf a, float *out) {
      double sum = 0;
      out[1] = a.px[0];
      for (size_t i = 0; i < a.w * a.h; i++)
          sum += a.px[i * 4], out[1] = fmaxf(out[1], a.px[i * 4]);
      out[0] = (float)(sum / (double)(a.w * a.h));
      out[3] = 1;
    });
}

/* The pixel whose alpha is the most, or the least. */
static CIImage *
by_alpha(CIFilter *f, float sign)
{
    return reduced(f, 1, ^(CIBuf a, float *out) {
      const float *best = a.px;
      for (size_t i = 0; i < a.w * a.h; i++)
          if (a.px[i * 4 + 3] * sign > best[3] * sign)
              best = a.px + i * 4;
      memcpy(out, best, 4 * sizeof(float));
    });
}

CIImage *out_CIAreaMaximumAlpha(CIFilter *f) { return by_alpha(f, 1); }
CIImage *out_CIAreaMinimumAlpha(CIFilter *f) { return by_alpha(f, -1); }

/* Where the pixels with any red are: the rectangle's x, y, width and height as shares of the
   area, an eighth of a pixel larger all around. */
CIImage *
out_CIAreaBoundsRed(CIFilter *f)
{
    return reduced(f, 1, ^(CIBuf a, float *out) {
      size_t x0 = a.w, y0 = a.h, x1 = 0, y1 = 0;
      for (size_t y = 0; y < a.h; y++)
          for (size_t x = 0; x < a.w; x++)
              if (ci_buf_at(a, x, y)[0] > 1e-5f) {
                  x0 = MIN(x0, x), y0 = MIN(y0, y);
                  x1 = MAX(x1, x + 1), y1 = MAX(y1, y + 1);
              }
      if (x1 <= x0)
          return;
      out[0] = ((float)x0 - 0.125f) / (float)a.w, out[1] = ((float)y0 - 0.125f) / (float)a.h;
      out[2] = ((float)(x1 - x0) + 0.25f) / (float)a.w, out[3] = ((float)(y1 - y0) + 0.25f) / (float)a.h;
    });
}

/* --- averages of the columns and the rows, from the left and from the bottom --- */

static CIImage *
averages(CIFilter *f, BOOL rows)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGRect e = area_of(f, in);
    if (CGRectIsEmpty(e))
        return [CIImage emptyImage];
    return reduced(f, (size_t)(rows ? e.size.height : e.size.width), ^(CIBuf a, float *out) {
      for (size_t y = 0; y < a.h; y++)
          for (size_t x = 0; x < a.w; x++)
              for (int c = 0; c < 4; c++)
                  out[(rows ? y : x) * 4 + (size_t)c] += ci_buf_at(a, x, y)[c] / (float)(rows ? a.w : a.h);
    });
}

CIImage *out_CIColumnAverage(CIFilter *f) { return averages(f, NO); }
CIImage *out_CIRowAverage(CIFilter *f) { return averages(f, YES); }

/* --- histograms --- */

/* The bin of a value from 0 to 1, as macOS shares them out: 255/256 of the count to the whole. */
static inline size_t
bin_of(float v, size_t n, double round)
{
    double b = floor((double)v * (double)n * 255 / 256 + round);
    return b < 0 ? 0 : b >= (double)n ? n - 1 : (size_t)b;
}

static void
count_up(CIBuf a, size_t n, double round, uint32_t *bins)
{
    memset(bins, 0, n * 4 * sizeof *bins);
    for (size_t i = 0; i < a.w * a.h * 4; i++)
        if (!isnan(a.px[i]))
            bins[bin_of(a.px[i], n, round) * 4 + i % 4]++;
}

static size_t
bin_count(CIFilter *f)
{
    return (size_t)fmin(fmax(num(f, @"inputCount"), 1), 2048);
}

static CIImage *
histogram(CIFilter *f, void (^prepare)(float *p))
{
    size_t n = bin_count(f);
    double scale = num(f, kCIInputScaleKey);
    return reduced(f, n, ^(CIBuf a, float *out) {
      if (prepare)
          for (size_t i = 0; i < a.w * a.h; i++)
              prepare(a.px + i * 4);
      uint32_t *bins = malloc(n * 4 * sizeof *bins);
      count_up(a, n, 0, bins);
      for (size_t i = 0; i < n * 4; i++)
          out[i] = (float)(bins[i] * scale / (double)(a.w * a.h));
      free(bins);
    });
}

CIImage *out_CIAreaHistogram(CIFilter *f) { return histogram(f, nil); }

CIImage *
out_CIAreaLogarithmicHistogram(CIFilter *f)
{
    float lo = (float)num(f, @"inputMinimumStop"), hi = (float)num(f, @"inputMaximumStop");
    return histogram(f, ^(float *p) {
      for (int c = 0; c < 3; c++)
          p[c] = (log2f(p[c]) - lo) / (hi - lo);
    });
}

/* Of the unpremultiplied colour, each pixel counting as much as it's opaque. */
CIImage *
out_CIAreaAlphaWeightedHistogram(CIFilter *f)
{
    size_t n = bin_count(f);
    double scale = num(f, kCIInputScaleKey);
    return reduced(f, n, ^(CIBuf a, float *out) {
      for (size_t i = 0; i < a.w * a.h; i++) {
          const float *p = a.px + i * 4;
          if (p[3] <= 0)
              continue;
          for (int c = 0; c < 3; c++)
              out[(size_t)(clampf(p[c] / p[3], 0, 0.99999f) * (float)n) * 4 + (size_t)c] += (float)(p[3] * scale / (double)(a.w * a.h));
      }
      for (size_t i = 0; i < n; i++)
          out[i * 4 + 3] = 1;
    });
}

/* The histograms' other outputs: the picture by either of macOS's ways, and the counts themselves. */
id
other_histogram(CIFilter *f, NSString *key)
{
    if (![key isEqualToString:@"outputData"])
        return f.outputImage;
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGRect e = area_of(f, in);
    if (CGRectIsEmpty(e))
        return nil;
    size_t n = bin_count(f);
    NSMutableData *data = [NSMutableData dataWithLength:n * 4 * sizeof(uint32_t)];
    CIBuf a = ci_render(in, e);
    count_up(a, n, 0.5, data.mutableBytes);
    ci_buf_free(a);
    return data;
}

/* A histogram drawn as red, green and blue bars behind one another. */
CIImage *
out_CIHistogramDisplayFilter(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    double height = num(f, @"inputHeight"), w = in.extent.size.width;
    double lo = num(f, @"inputLowLimit") * w, hi = num(f, @"inputHighLimit") * w;
    if (CGRectIsInfinite(in.extent))
        return nil;
    return ci_kernel(@[ in ], CGRectMake(0, 0, w, height), INFINITY, ^(double x, double y, const CISamples *s, float *o) {
      /* which bars cover the point: red 4, green 2, blue 1 */
      static const float colors[8][3] = {{0.25f, 0.25f, 0.25f}, {0.05f, 0.05f, 0.5f}, {0.05f, 0.5f, 0.05f}, {0.05f, 0.2f, 0.4f},
                                         {0.5f, 0.05f, 0.05f},  {0.2f, 0.05f, 0.4f},  {0.2f, 0.4f, 0.05f},  {0.05f, 0.1f, 0.3f}};
      float v[4];
      ci_sample(&s[0], floor(x) + 0.5, 0.5, v);
      int which = (height * v[0] >= y) * 4 + (height * v[1] >= y) * 2 + (height * v[2] >= y);
      for (int c = 0; c < 3; c++) {
          o[c] = colors[which][c];
          if (x < lo + 0.5)
              o[c] *= 0.4f;
          if (x >= hi + 0.5)
              o[c] = o[c] * 0.6f + 0.4f;
      }
      o[3] = 1;
    });
}

/* Black and white, divided where Otsu's method divides each channel's histogram: where the two
   parts differ the most from each other. */
CIImage *
out_CIColorThresholdOtsu(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGRect e = in.extent;
    if (CGRectIsInfinite(e) || CGRectIsEmpty(e))
        return in;
    enum { N = 256 };
    return ci_image(e, ^CIBuf(CGRect r) {
      uint32_t bins[N * 4];
      CIBuf all = ci_render(in, e);
      count_up(all, N, 0, bins);
      ci_buf_free(all);
      float level[3];
      for (int c = 0; c < 3; c++) {
          double total = 0, sum = 0, below = 0, below_sum = 0, most = 0;
          int at = 0;
          for (int i = 0; i < N; i++)
              total += bins[i * 4 + c], sum += (double)bins[i * 4 + c] * i;
          for (int i = 0; i < N; i++) {
              double parts = below * (total - below), d = total * below_sum - below * sum, v = parts > 0 ? d * d / parts : -1;
              if (v >= most)
                  most = v, at = i;
              below += bins[i * 4 + c], below_sum += (double)bins[i * 4 + c] * i;
          }
          level[c] = (float)at / (N - 1);
      }
      CIBuf out = ci_render(in, r);
      for (size_t i = 0; i < out.w * out.h * 4; i++)
          if (i % 4 < 3)
              out.px[i] = out.px[i] < level[i % 4] ? 0 : 1;
      return out;
    });
}

/* --- clusters and palettes --- */

static inline float
apart(const float *p, const float *q, int n)
{
    float d = 0;
    for (int c = 0; c < n; c++)
        d += (p[c] - q[c]) * (p[c] - q[c]);
    return d;
}

/* The colours themselves, without their alpha; perceptual: as sRGB's values, where what looks as
   different is as far apart. */
static void
straighten(CIBuf b, BOOL perceptual)
{
    for (size_t i = 0; i < b.w * b.h; i++)
        for (int c = 0; c < 3; c++) {
            float *p = b.px + i * 4;
            float v = p[3] > 0 ? p[c] / p[3] : 0;
            p[c] = perceptual ? ci_srgb_from_linear(v) : v;
        }
}

static size_t
width_of(CIImage *palette)
{
    CGRect e = palette ? CGRectIntersection(palette.extent, CGRectMake(0, 0, 4096, 1)) : CGRectNull;
    return CGRectIsEmpty(e) ? 0 : (size_t)CGRectGetMaxX(e);
}

/* Lloyd's algorithm from the given means, or from a line of colours between magenta and green. A
   mean too near a later one starts again from a random colour. */
CIImage *
out_CIKMeans(CIFilter *f)
{
    CIImage *start = img(f, @"inputMeans");
    size_t k = start ? width_of(start) : (size_t)fmin(fmax(num(f, @"inputCount"), 1), 128);
    int passes = (int)fmin(fmax(num(f, @"inputPasses"), 0), 20);
    BOOL encoded = [[f valueForKey:@"inputPerceptual"] boolValue];
    if (!k)
        return [CIImage emptyImage];
    return reduced(f, k, ^(CIBuf a, float *mean) {
      CIBuf m = start ? ci_render(start, CGRectMake(0, 0, k, 1)) : ci_buf_alloc(CGRectMake(0, 0, k, 1));
      if (!start)
          for (size_t i = 0; i < k; i++) {
              float *p = m.px + i * 4, t = k > 1 ? fminf(((float)i + 0.5f) / (float)(k - 1), 1) : 1;
              p[0] = p[2] = 1 - t, p[1] = t, p[3] = 1;
          }
      if (encoded && passes)
          straighten(a, YES), straighten(m, YES);
      if (encoded && passes)
          for (size_t i = 0; i < a.w * a.h * 4; i++)
              if (i % 4 < 3)
                  a.px[i] *= a.px[i | 3];
      double *sum = malloc(k * 4 * sizeof(double));
      float *from = malloc(k * 4 * sizeof(float));
      for (int pass = 0; pass < passes; pass++) {
          memcpy(from, m.px, k * 4 * sizeof(float));
          for (size_t i = 0; i < k; i++)
              for (size_t j = i + 1; j < k; j++)
                  if (apart(m.px + i * 4, m.px + j * 4, 3) < 0.001f) {
                      const uint8_t *n = ci_noise() + ((CI_NOISE - 1) * CI_NOISE + (i + CI_NOISE - (size_t)pass) % CI_NOISE) * 4;
                      for (int c = 0; c < 3; c++)
                          from[i * 4 + (size_t)c] = n[c] / 255.0f;
                      from[i * 4 + 3] = 1;
                      break;
                  }
          memset(sum, 0, k * 4 * sizeof(double));
          for (size_t i = 0; i < a.w * a.h; i++) {
              const float *p = a.px + i * 4;
              float least = INFINITY;
              for (size_t j = 0; j < k; j++)
                  least = fminf(least, apart(p, from + j * 4, 3));
              for (size_t j = 0; j < k; j++) /* a pixel as near to two belongs to both */
                  if (apart(p, from + j * 4, 3) <= least)
                      for (int c = 0; c < 4; c++)
                          sum[j * 4 + (size_t)c] += p[c];
          }
          for (size_t i = 0; i < k; i++) {
              double n = sum[i * 4 + 3];
              for (int c = 0; c < 4; c++)
                  m.px[i * 4 + (size_t)c] = n > 0 ? (float)(c < 3 ? sum[i * 4 + (size_t)c] / n : n / (double)(a.w * a.h)) : 0;
          }
      }
      memcpy(mean, m.px, k * 4 * sizeof(float));
      free(sum);
      free(from);
      ci_buf_free(m);
    });
}

/* Each pixel in the palette's nearest colour. */
CIImage *
out_CIPalettize(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CIImage *palette = img(f, @"inputPaletteImage");
    size_t k = width_of(palette);
    BOOL encoded = [[f valueForKey:@"inputPerceptual"] boolValue];
    if (!k)
        return [CIImage emptyImage];
    return ci_image(in.extent, ^CIBuf(CGRect r) {
      CIBuf out = ci_render(in, r), colors = ci_render(palette, CGRectMake(0, 0, k, 1));
      straighten(out, encoded), straighten(colors, encoded);
      ci_rows(out.h, ^(size_t y) {
        for (size_t x = 0; x < out.w; x++) {
            float *p = ci_buf_at(out, x, y), least = INFINITY;
            const float *best = colors.px;
            for (size_t i = 0; i < k; i++) {
                float d = apart(p, colors.px + i * 4, 4);
                if (d < least)
                    least = d, best = colors.px + i * 4;
            }
            for (int c = 0; c < 3; c++)
                p[c] = (encoded ? ci_linear_from_srgb(best[c]) : best[c]) * p[3];
        }
      });
      ci_buf_free(colors);
      return out;
    });
}

/* The middle of the pixels nearest each of the palette's colours: x in red, y in green. */
CIImage *
out_CIPaletteCentroid(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CIImage *palette = img(f, @"inputPaletteImage");
    size_t k = width_of(palette);
    BOOL encoded = [[f valueForKey:@"inputPerceptual"] boolValue];
    CGRect e = in.extent;
    if (!k || CGRectIsInfinite(e))
        return [CIImage emptyImage];
    return ci_image(CGRectMake(0, 0, k, 1), ^CIBuf(CGRect r) {
      CIBuf a = ci_render(in, e), colors = ci_render(palette, CGRectMake(0, 0, k, 1)), out = ci_buf_alloc(r);
      straighten(a, encoded), straighten(colors, encoded);
      double *sum = calloc(k * 3, sizeof(double));
      for (size_t y = 0; y < a.h; y++)
          for (size_t x = 0; x < a.w; x++) {
              const float *p = ci_buf_at(a, x, y);
              float least = INFINITY;
              for (size_t i = 0; i < k; i++)
                  least = fminf(least, apart(p, colors.px + i * 4, 3));
              for (size_t i = 0; i < k; i++)
                  if (apart(p, colors.px + i * 4, 3) <= least)
                      sum[i * 3] += (double)x + 0.5, sum[i * 3 + 1] += (double)y + 0.5, sum[i * 3 + 2] += 1;
          }
      for (size_t y = 0; y < out.h; y++)
          for (size_t x = 0; x < out.w; x++) {
              double at = r.origin.x + (double)x;
              if (at < 0 || at >= (double)k || r.origin.y + (double)y != 0)
                  continue;
              const double *s = sum + (size_t)at * 3;
              float *o = ci_buf_at(out, x, y);
              o[0] = (float)(e.origin.x + (s[2] > 0 ? s[0] / s[2] : 0));
              o[1] = (float)(e.origin.y + (s[2] > 0 ? s[1] / s[2] : 0));
              o[3] = 1;
          }
      free(sum);
      ci_buf_free(a);
      ci_buf_free(colors);
      return out;
    });
}
