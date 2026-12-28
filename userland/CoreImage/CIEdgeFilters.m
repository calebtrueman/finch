/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The filters that look at a pixel's neighbours: glows, edges, line drawings, cells, depth of
 * field, light and shadow, and pictures enlarged along another's edges.
 */
#import "CIKernels.h"

/* --- glows --- */

static CIImage *
glow(CIFilter *f, BOOL bright)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CIImage *blurred = gaussian(in, num(f, kCIInputRadiusKey));
    float k = (float)num(f, kCIInputIntensityKey);
    return ci_combine(@[ in, blurred ], blurred.extent, ^(double x, double y, const float *const *p, float *o) {
      for (int c = 0; c < 4; c++)
          o[c] = mixf(p[0][c], bright ? fmaxf(p[0][c], p[1][c]) : fminf(p[0][c], p[1][c]), k);
    });
}

CIImage *out_CIBloom(CIFilter *f) { return glow(f, YES); }
CIImage *out_CIGloom(CIFilter *f) { return glow(f, NO); }

/* --- blurs through a lens --- */

/* A pixel of a disc: 5 x 5 points in it, as far apart as the disc is soft, each counted when it's inside.
   ring makes what's outside the inner radius brighter. */
static float
disc_weight(int dx, int dy, float radius, float soft, float inner, float ring)
{
    float w = 0;
    for (int j = -2; j <= 2; j++)
        for (int i = -2; i <= 2; i++) {
            float d = hypotf((float)dx + (float)i * soft / 5, (float)dy + (float)j * soft / 5);
            if (d < radius)
                w += d >= inner ? 1 + ring : 1;
        }
    return w;
}

CIImage *
ci_disc(CIImage *in, float radius, float soft, float size, float ring)
{
    int n = (int)ceilf(radius + 0.4f * soft);
    float inner = radius * (1 - size);
    float (^weight)(int, int) = ^float(int dx, int dy) { return disc_weight(dx, dy, radius, soft, inner, ring); };
    while (n > 0) { /* no wider than what counts */
        BOOL any = NO;
        for (int i = -n; i <= n && !any; i++)
            any = weight(n, i) > 0;
        if (any)
            break;
        n--;
    }
    if (n <= 0)
        return in;
    return convolve2d(in, n, weight, CGRectIsInfinite(in.extent) ? CGRectInfinite : CGRectInset(in.extent, -n, -n));
}

CIImage *
out_CIDiscBlur(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return ci_disc(in, (float)num(f, kCIInputRadiusKey), 1, 0, 0);
}

CIImage *
out_CIBokehBlur(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return ci_disc(in, clampf((float)num(f, kCIInputRadiusKey), 0, 500), clampf((float)num(f, @"inputSoftness"), 0, 10),
                   clampf((float)num(f, @"inputRingSize"), 0, 0.2f), clampf((float)num(f, @"inputRingAmount"), 0, 1));
}

/* Sharp along a line, and more and more out of focus away from it. */
CIImage *
out_CIDepthOfField(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGRect e = in.extent;
    if (CGRectIsInfinite(e))
        return in;
    CGPoint a = point(f, @"inputPoint0"), b = point(f, @"inputPoint1"); /* from the picture's corner */
    a.x += e.origin.x, a.y += e.origin.y, b.x += e.origin.x, b.y += e.origin.y;
    float saturation = (float)num(f, kCIInputSaturationKey), k = (float)num(f, @"inputUnsharpMaskIntensity"), radius = (float)num(f, kCIInputRadiusKey);
    CIImage *vivid = ci_map_premultiplied(in, e, ^(float *p) {
      float l = luma(p);
      for (int c = 0; c < 3; c++)
          p[c] = mixf(l, p[c], saturation);
    });
    CIImage *soft = gaussian(vivid, num(f, @"inputUnsharpMaskRadius"));
    double length = hypot(b.x - a.x, b.y - a.y), h = e.size.height;
    double nx = length > 0 ? -(b.y - a.y) / length : 0, ny = length > 0 ? (b.x - a.x) / length : 0;
    return ci_combine(@[ vivid, soft, ci_disc(in, radius, 1, 0, 0), ci_disc(in, radius * 3, 1, 0, 0) ], e, ^(double x, double y, const float *const *p, float *o) {
      double away = 2 * fabs((x - a.x) * nx + (y - a.y) * ny) / h;
      float sharp = (float)smooth01(1 - 2 * away), far = (float)smooth01(2 * away - 1), near = 1 - sharp - far;
      for (int c = 0; c < 4; c++) {
          float v = p[0][c];
          if (c < 3)
              v += (v - p[1][c] * p[0][3] / fmaxf(p[1][3], 1e-4f)) * k;
          o[c] = sharp * v + near * p[2][c] / fmaxf(p[2][3], 1e-6f) + far * p[3][c] / fmaxf(p[3][3], 1e-6f);
      }
    });
}

/* --- edges --- */

/* The picture, with its edge going on around it. */
static CIImage *
clamped(CIImage *in)
{
    return CGRectIsInfinite(in.extent) ? in : [in imageByClampingToExtent];
}

/* The 3 x 3 pixels around, from the bottom left. */
static void
around3(const CISamples *s, double x, double y, float p[9][4])
{
    for (int j = 0; j < 3; j++)
        for (int i = 0; i < 3; i++)
            ci_sample(s, x + i - 1, y + j - 1, p[j * 3 + i]);
}

static void
sobel(float p[9][4], float *gx, float *gy)
{
    for (int c = 0; c < 4; c++) {
        gx[c] = p[2][c] + 2 * p[5][c] + p[8][c] - p[0][c] - 2 * p[3][c] - p[6][c];
        gy[c] = p[6][c] + 2 * p[7][c] + p[8][c] - p[0][c] - 2 * p[1][c] - p[2][c];
    }
}

/* Of the channels' gradients the longest, and the square of its length. */
static void
steepest(const float *gx, const float *gy, float *o)
{
    o[2] = -1;
    for (int c = 0; c < 4; c++) {
        float m = gx[c] * gx[c] + gy[c] * gy[c];
        if (m > o[2])
            o[0] = gx[c], o[1] = gy[c], o[2] = m;
    }
    o[3] = 1;
}

CIImage *
out_CISobelGradients(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return ci_kernel(@[ clamped(in) ], in.extent, 1, ^(double x, double y, const CISamples *s, float *o) {
      float p[9][4], gx[4], gy[4];
      around3(s, x, y, p);
      sobel(p, gx, gy);
      steepest(gx, gy, o);
      o[2] = 0;
    });
}

/* A wider derivative: a wave under a bell, across and along. */
CIImage *
out_CIGaborGradients(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return ci_kernel(@[ clamped(in) ], in.extent, 3, ^(double x, double y, const CISamples *s, float *o) {
      /* how much a step of (across, along) counts: to the right for x, up for y; the other side takes away */
      static const struct {
          int across, along;
          float weight;
      } steps[] = {{1, 0, 0.5447f}, {1, 1, 0.1764f}, {1, -1, 0.1764f}, {1, 2, 0.009f}, {1, -2, 0.009f}, {2, 0, 0.0445f}, {2, 1, 0.018f}, {2, -1, 0.018f}};
      static const struct {
          int across, along;
          float weight;
      } rises[] = {{0, 1, 0.5447f}, {-1, 1, 0.1764f}, {1, 1, 0.1764f}, {-2, 1, 0.009f}, {2, 1, 0.009f}, {-1, 3, 0.0445f}, {-1, 2, 0.018f}, {1, 2, 0.018f}};
      float gx[4] = {0}, gy[4] = {0}, p[4], q[4];
      for (int i = 0; i < 8; i++) {
          ci_sample(s, x + steps[i].across, y + steps[i].along, p);
          ci_sample(s, x - steps[i].across, y - steps[i].along, q);
          for (int c = 0; c < 4; c++)
              gx[c] += steps[i].weight * (p[c] - q[c]);
          ci_sample(s, x + rises[i].across, y + rises[i].along, p);
          /* the farthest is taken straight down, not through the middle, as macOS does */
          ci_sample(s, x + (i == 5 ? rises[i].across : -rises[i].across), y - rises[i].along, q);
          for (int c = 0; c < 4; c++)
              gy[c] += rises[i].weight * (p[c] - q[c]);
      }
      steepest(gx, gy, o);
      o[2] = 0;
    });
}

CIImage *
out_CICannyEdgeDetector(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGRect e = in.extent;
    BOOL perceptual = [[f valueForKey:@"inputPerceptual"] boolValue];
    float high = (float)num(f, @"inputThresholdHigh"), low = (float)num(f, @"inputThresholdLow");
    int passes = (int)fmin(fmax(num(f, @"inputHysteresisPasses"), 0), 20);
    CIImage *from = clamped(in);
    from = gaussian(from, num(f, @"inputGaussianSigma"));
    if (perceptual)
        from = [from imageByApplyingFilter:@"CILinearToSRGBToneCurve"];
    CIImage *gradient = ci_kernel(@[ from ], CGRectInfinite, 1, ^(double x, double y, const CISamples *s, float *o) {
      float p[9][4], gx[4], gy[4];
      around3(s, x, y, p);
      sobel(p, gx, gy);
      steepest(gx, gy, o);
    });
    /* only the crests: 1 where they're strong, 0.5 where weak */
    CIImage *edges = ci_kernel(@[ gradient ], CGRectInfinite, 2, ^(double x, double y, const CISamples *s, float *o) {
      float g[4], a[4], b[4];
      ci_sample(s, x, y, g);
      o[3] = 1;
      if (g[2] < 1e-4f)
          return;
      double l = hypot(g[0], g[1]);
      ci_sample(s, x + g[0] / l, y + g[1] / l, a);
      ci_sample(s, x - g[0] / l, y - g[1] / l, b);
      if (g[2] > a[2] && g[2] > b[2])
          o[0] = g[2] >= high * high ? 1 : g[2] >= low * low ? 0.5f : 0;
    });
    for (int i = 0; i < passes; i++) /* a weak one next to a strong one is strong */
        edges = ci_kernel(@[ edges ], CGRectInfinite, 1, ^(double x, double y, const CISamples *s, float *o) {
          static const int8_t next[6][2] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {-1, -1}, {1, -1}};
          o[0] = ci_sample_red(s, x, y), o[3] = 1;
          for (int k = 0; k < 6 && o[0] > 0.4f && o[0] < 0.9f; k++)
              if (ci_sample_red(s, x + next[k][0], y + next[k][1]) >= 0.9f)
                  o[0] = 1;
        });
    return ci_map_premultiplied(edges, e, ^(float *p) { p[0] = p[1] = p[2] = p[0] >= 0.9f ? 1 : 0; });
}

/* --- line drawings --- */

/* Each pixel towards the mean of those around it where they're alike, and away from it at edges. */
CIImage *
ci_without_noise(CIImage *in, CGRect extent, double level, double sharpness)
{
    float base = (float)(50 * level + 50 * (level - 0.02) * sharpness), slope = (float)(-(1 + sharpness) / 0.06), least = (float)-sharpness;
    if (level == 0 && sharpness == 0)
        slope = 0;
    return ci_kernel(@[ in ], extent, 3, ^(double x, double y, const CISamples *s, float *o) {
      static const double d = 1.2912, k = 1.2921;
      static const double at[8][2] = {{0, -d}, {0, d}, {-d, 0}, {d, 0}, {k, k}, {k, -k}, {-k, -k}, {-k, k}};
      float me[4], mean[4], p[4], apart = 0;
      ci_sample(s, x, y, me);
      for (int c = 0; c < 4; c++)
          mean[c] = me[c] * 0.103905f;
      for (int i = 0; i < 8; i++) {
          ci_sample(s, x + at[i][0], y + at[i][1], p);
          for (int c = 0; c < 4; c++)
              mean[c] += p[c] * (i < 4 ? 0.109089f : 0.114935f);
      }
      for (int c = 0; c < 3; c++)
          apart += fabsf(mean[c] - me[c]);
      float t = clampf(base + slope * apart, least, 1);
      for (int c = 0; c < 4; c++)
          o[c] = mixf(me[c], mean[c], t);
    });
}

CIImage *
out_CINoiseReduction(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return ci_without_noise(clamped(in), in.extent, num(f, @"inputNoiseLevel"), num(f, kCIInputSharpnessKey));
}

/* Black where the picture has an edge, clear elsewhere. */
static CIImage *
lines(CIImage *in, double level, double sharpness, float scale, float threshold, float contrast)
{
    CIImage *smooth = ci_without_noise(in, in.extent, level, sharpness);
    return ci_kernel(@[ smooth ], CGRectInset(in.extent, -1, -1), 1, ^(double x, double y, const CISamples *s, float *o) {
      float p[9][4], gx[4], gy[4], rgb[3];
      around3(s, x, y, p);
      sobel(p, gx, gy);
      for (int c = 0; c < 3; c++)
          rgb[c] = p[4][3] > 0 ? sqrtf(gx[c] * gx[c] + gy[c] * gy[c]) * scale : 0; /* none beside the picture */
      o[3] = clampf((luma(rgb) - threshold) * contrast + 0.5f, 0, 1);
    });
}

CIImage *
out_CILineOverlay(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return lines(in, num(f, @"inputNRNoiseLevel"), num(f, @"inputNRSharpness"), (float)num(f, @"inputEdgeIntensity"), (float)num(f, @"inputThreshold"),
                 (float)num(f, kCIInputContrastKey));
}

/* The lines over a halftone of the picture in fewer colours. */
CIImage *
out_CIComicEffect(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CIFilter *spots = [CIFilter filterWithName:@"CISpotColor"];
    [spots setValue:in forKey:kCIInputImageKey];
    CIFilter *print = [CIFilter filterWithName:@"CICMYKHalftone"];
    [print setValue:spots.outputImage forKey:kCIInputImageKey];
    [print setValue:[CIVector vectorWithX:150 Y:150] forKey:kCIInputCenterKey];
    [print setValue:@7 forKey:kCIInputWidthKey];
    [print setValue:@0.9 forKey:kCIInputSharpnessKey];
    [print setValue:@1 forKey:@"inputGCR"];
    [print setValue:@0.5 forKey:@"inputUCR"];
    return [lines(in, 0.07, 0.71, 1, 0.1f, 50) imageByCompositingOverImage:print.outputImage];
}

/* --- cells --- */

/* Where the middle of a cell of a grid is moved to, and the noise there. */
static const uint8_t *
jittered(double cx, double cy, double nx, double ny, double size, double *x, double *y)
{
    size_t i = (size_t)(nx - floor(nx / CI_NOISE) * CI_NOISE), j = (size_t)(ny - floor(ny / CI_NOISE) * CI_NOISE);
    const uint8_t *n = ci_noise() + ((CI_NOISE - 1 - j) * CI_NOISE + i) * 4;
    *x = cx + (n[0] / 255.0 - 0.5) * size * 0.65;
    *y = cy + (n[1] / 255.0 - 0.5) * size * 0.65;
    return n;
}

static double
cell_size(CIFilter *f)
{
    return 2 * floor(fmax(num(f, kCIInputRadiusKey), 1) / 2 + 0.5);
}

/* Each cell in the colour of its middle. */
CIImage *
out_CICrystallize(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    double size = cell_size(f);
    CGPoint c = point(f, kCIInputCenterKey);
    double ox = floor(c.x + 0.5), oy = floor(c.y + 0.5);
    return ci_kernel(@[ in ], CGRectInset(in.extent, -1.5 * size, -1.5 * size), 2 * size, ^(double x, double y, const CISamples *s, float *o) {
      double gx = floor(x / size - 0.5) + 0.5, gy = floor(y / size - 0.5) + 0.5, best[2] = {INFINITY, INFINITY}, at[2][2] = {{0}};
      for (int k = 0; k < 4; k++) {
          int i = k & 1, j = k >> 1;
          double px, py;
          jittered((gx + i) * size + 0.5, (gy + j) * size + 0.5, floor(gx + 0.5 / size + ox - 0.5 + i), floor(gy + 0.5 / size + oy - 0.5 + j), size, &px, &py);
          double d = hypot(x - px, y - py);
          int to = d < best[0] ? 0 : d < best[1] ? 1 : 2;
          if (to == 0)
              best[1] = best[0], at[1][0] = at[0][0], at[1][1] = at[0][1];
          if (to < 2)
              best[to] = d, at[to][0] = px, at[to][1] = py;
      }
      float a[4], b[4], t = clampf((float)(best[1] - best[0]) * 0.5f + 0.5f, 0, 1);
      ci_sample(s, at[0][0], at[0][1], a);
      ci_sample(s, at[1][0], at[1][1], b);
      for (int k = 0; k < 4; k++)
          o[k] = mixf(b[k], a[k], t);
    });
}

/* Dots of the picture's colours on white. */
CIImage *
out_CIPointillize(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    double size = cell_size(f);
    CGPoint c = point(f, kCIInputCenterKey);
    double ox = floor(c.x + 0.5), oy = floor(c.y + 0.5);
    return ci_kernel(@[ in ], CGRectInset(in.extent, -1.5 * size, -1.5 * size), 2 * size, ^(double x, double y, const CISamples *s, float *o) {
      float p[4];
      ci_sample(s, x, y, p);
      o[0] = o[1] = o[2] = o[3] = p[3];
      double gx = floor(x / size - 0.5) + 0.5, gy = floor(y / size - 0.5) + 0.5;
      for (int k = 3; k >= 0; k--) {
          int i = k == 3 || k == 1, j = k >= 2;
          double px, py;
          const uint8_t *n = jittered((gx + i) * size + 0.5, (gy + j) * size + 0.5, floor(gx + 0.5 + ox + i - 0.5), floor(gy + 0.5 + oy + j - 0.5), size, &px, &py);
          float t = (float)smooth01((1 - hypot(x - px, y - py) / size / 0.71) * 3);
          ci_sample(s, px, py, p);
          for (int m = 0; m < 4; m++)
              o[m] = mixf(o[m], m < 3 ? p[m] + (n[2] / 255.0f - 0.5f) * 0.1f * p[3] : p[3], t);
      }
    });
}

/* Hexagons in the colour of their middles, blended over a pixel where they meet. */
CIImage *
out_CIHexagonalPixellate(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    double size = fmax(num(f, kCIInputScaleKey), 1), rise = size * sqrt(3) / 2;
    CGPoint c = point(f, kCIInputCenterKey);
    return ci_kernel(@[ in ], CGRectInset(in.extent, -size, -size), 2 * size, ^(double x, double y, const CISamples *s, float *o) {
      double row = floor((y - c.y) / rise), best[2] = {INFINITY, INFINITY}, at[2][2] = {{0}};
      for (int j = 0; j < 2; j++) { /* the middles are at rows, every other one half a cell along */
          double shift = (row + j) * size / 2, first = floor((x - c.x - shift) / size);
          for (int i = 0; i < 2; i++) {
              double px = c.x + shift + (first + i) * size, py = c.y + (row + j) * rise, d = hypot(x - px, y - py);
              int to = d < best[0] ? 0 : d < best[1] ? 1 : 2;
              if (to == 0)
                  best[1] = best[0], at[1][0] = at[0][0], at[1][1] = at[0][1];
              if (to < 2)
                  best[to] = d, at[to][0] = px, at[to][1] = py;
          }
      }
      float a[4], b[4], t = clampf((float)(best[1] - best[0]) * 0.5f + 0.5f, 0, 1);
      ci_sample(s, at[0][0], at[0][1], a);
      ci_sample(s, at[1][0], at[1][1], b);
      for (int k = 0; k < 4; k++)
          o[k] = mixf(b[k], a[k], t);
    });
}

/* --- light, shadow and height --- */

static inline float
signed_pow(float v, float e)
{
    return v < 0 ? -powf(-v, e) : powf(v, e);
}

/* How much the middle tones are to be bent away from grey, for a luminance. */
static float
middle(float y)
{
    return fmaxf(fmaxf(-2.6f * y * y - 2.6f * y + 0.98f, -6.25f * y * y - 6.25f * y + 0.5965f), 1);
}

CIImage *
out_CIHighlightShadowAdjust(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    float shadow = clampf((float)num(f, @"inputShadowAmount"), -1, 1), highlight = clampf((float)num(f, @"inputHighlightAmount"), 0, 1);
    double radius = fmax(num(f, kCIInputRadiusKey), 0);
    if (fabsf(shadow) < 0.05f && highlight > 0.95f)
        return in;
    /* with little to do to the shadows, their curve is let straighten */
    float straight = clampf(1 - powf(fabsf(shadow) / 0.3f, 1.6f), 0, 1);
    float dim = 1 / fmaxf(1.997f - 1 / (1 + expf(-6 * highlight)), 1);
    return ci_combine(@[ in, gaussian(in, radius) ], in.extent, ^(double x, double y, const float *const *q, float *o) {
      float a = q[0][3], p[3], b[3], sum = 0, weighted = 0, most = 0;
      if (a <= 0)
          return;
      for (int c = 0; c < 3; c++) {
          static const float w[3] = {1, 0.8f, 1.1f};
          p[c] = q[0][c] / a, b[c] = q[1][3] > 0 ? q[1][c] / q[1][3] : 0;
          sum += p[c], weighted += w[c] * fmaxf(p[c], 0), most = fmaxf(most, b[c]);
      }
      float amount = shadow * powf(fminf(weighted / fmaxf(sum, 0.001f), 1), 1 - shadow), light = sqrtf(most);
      float gain = 0.5f + 0.5f * (float)smooth01((shadow - 0.5) / 0.5), e[3], shade[3], high[3];
      for (int c = 0; c < 3; c++) {
          e[c] = mixf(powf(2, -amount - b[c]), 1, straight);
          shade[c] = 2 * (1 + amount) * powf(fmaxf(p[c], 0) * gain, e[c]);
      }
      /* the same on the luma alone, keeping the colour (Y, I and Q) */
      float luma601 = 0.299f * p[0] + 0.587f * p[1] + 0.114f * p[2];
      float i = 0.596f * p[0] - 0.2755f * p[1] - 0.321f * p[2], v = 0.212f * p[0] - 0.523f * p[1] + 0.311f * p[2];
      float lifted = 2 * signed_pow(luma601 * gain, e[0]);
      float kept[3] = {1.00048f * lifted + 0.955558f * i + 0.619549f * v, 0.999864f * lifted - 0.271545f * i - 0.646786f * v,
                       0.999446f * lifted - 1.10803f * i + 1.70542f * v};
      float in_dark = 0.1f + amount > 0 ? (float)smooth01(sqrtf(light) / (0.1f + amount)) : 0;
      for (int c = 0; c < 3; c++) {
          shade[c] = mixf(p[c], mixf(shade[c], kept[c], 0.35f), in_dark);
          shade[c] = mixf(shade[c], p[c], light);
          high[c] = signed_pow(p[c] * dim, 2 - highlight);
      }
      float bend = fminf(middle(0.299f * high[0] + 0.587f * high[1] + 0.114f * high[2]), 30 * most) * (1 - highlight);
      float away = 1 + (1 - fminf(1, highlight + 0.3f)) * 0.4f, in_light = (float)smooth01((light - 0.2) / 0.6), r[3];
      for (int c = 0; c < 3; c++) {
          high[c] = mixf(high[c], mixf(0.25f, high[c], away), bend);
          high[c] = mixf(p[c], mixf(p[c], high[c], in_light), most);
          r[c] = mixf(shade[c], high[c], fminf(light, 1));
      }
      bend = fminf(middle(0.299f * r[0] + 0.587f * r[1] + 0.114f * r[2]), 30 * most);
      for (int c = 0; c < 3; c++) {
          r[c] = mixf(r[c], mixf(0.5f, r[c], 1 + fabsf(amount) * 0.1f * (1 - straight)), bend);
          o[c] = (fmaxf(r[c], 0) + fminf(p[c], 0)) * a;
      }
      o[3] = a;
    });
}

/* A mask's inside, rising from its edge: it's blurred less and less, each time kept to the mask. */
CIImage *
out_CIHeightFieldFromMask(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CIImage *height = in;
    for (double r = num(f, kCIInputRadiusKey); r >= 1; r /= 2)
        height = ci_combine(@[ in, gaussian(height, r) ], in.extent, ^(double x, double y, const float *const *p, float *o) {
          for (int c = 0; c < 4; c++)
              o[c] = p[0][c] * p[1][c];
        });
    return ci_combine(@[ height, in ], in.extent, ^(double x, double y, const float *const *p, float *o) {
      memcpy(o, p[0], 3 * sizeof(float));
      o[3] = p[1][3];
    });
}

/* A height field lit by a picture of what's around: where its surface faces is where the colour is
   taken from. */
CIImage *
out_CIShadedMaterial(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    IMAGE_OR_NIL(shading, @"inputShadingImage");
    CGRect e = shading.extent;
    double flat = 1 / fmax(num(f, kCIInputScaleKey), 1e-6);
    if (CGRectIsInfinite(e))
        return nil;
    return ci_kernel(@[ in, clamped(shading) ], in.extent, INFINITY, ^(double x, double y, const CISamples *s, float *o) {
      double dx = ci_sample_red(&s[0], x - 1, y) - ci_sample_red(&s[0], x + 1, y);
      double dy = ci_sample_red(&s[0], x, y - 1) - ci_sample_red(&s[0], x, y + 1), l = sqrt(dx * dx + dy * dy + flat * flat);
      float p[4];
      ci_sample(&s[0], x, y, p);
      float a = p[3];
      ci_sample(&s[1], (dx / l * 0.495 + 0.5) * e.size.width, (dy / l * 0.495 + 0.5) * e.size.height, o);
      for (int c = 0; c < 4; c++)
          o[c] *= a;
    });
}

/* --- enlarging along another picture's edges --- */

CIImage *
out_CIEdgePreserveUpsampleFilter(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    IMAGE_OR_NIL(small, @"inputSmallImage");
    CGRect e = in.extent, se = small.extent;
    if (CGRectIsInfinite(e) || CGRectIsInfinite(se) || CGRectIsEmpty(e) || CGRectIsEmpty(se))
        return nil;
    double space = 1 / (2 * pow(fmax(num(f, @"inputSpatialSigma"), 1e-3), 2)), tone = 1 / (2 * pow(fmax(num(f, @"inputLumaSigma"), 1e-3), 2));
    double kx = se.size.width / e.size.width, ky = se.size.height / e.size.height, step = 2 / (3 * fmin(kx, ky));
    CIImage *grey = ci_map_premultiplied(clamped(in), CGRectInfinite, ^(float *p) {
      float v = 0;
      for (int c = 0; c < 3; c++)
          v += (p[3] > 0 ? ci_srgb_from_linear(p[c] / p[3]) * p[3] : 0) * 0.3333f;
      p[0] = clampf(v, 0, 1), p[1] = p[2] = 0, p[3] = 1;
    });
    return ci_kernel(@[ clamped(small), grey, gaussian(grey, 0.4) ], e, INFINITY, ^(double x, double y, const CISamples *s, float *o) {
      double sx = se.origin.x + (x - e.origin.x) * kx, sy = se.origin.y + (y - e.origin.y) * ky, sum = 0, all[4] = {0};
      float me = ci_sample_red(&s[1], x, y), p[4];
      for (int j = -2; j <= 2; j++)
          for (int i = -2; i <= 2; i++) {
              double d = ci_sample_red(&s[2], x + i * step, y + j * step) - me, w = exp(-(i * i + j * j) * space - d * d * tone);
              ci_sample(&s[0], sx + i * step * kx, sy + j * step * ky, p);
              sum += w;
              for (int c = 0; c < 4; c++)
                  all[c] += w * p[c];
          }
      if (sum < 0.001)
          ci_sample(&s[0], sx, sy, o);
      else
          for (int c = 0; c < 4; c++)
              o[c] = (float)(all[c] / sum);
    });
}

/* The mean of 3 x 3 pixels, or of n x n. */
static CIImage *
mean_of(CIImage *in, CGRect extent, int n)
{
    return ci_image(extent, ^CIBuf(CGRect r) {
      CIBuf a = ci_render(clamped(in), CGRectInset(r, -n, -n)), out = ci_buf_alloc(r);
      ci_rows(out.h, ^(size_t y) {
        for (size_t x = 0; x < out.w; x++)
            for (int j = 0; j <= 2 * n; j++)
                for (int i = 0; i <= 2 * n; i++)
                    for (int c = 0; c < 4; c++)
                        ci_buf_at(out, x, y)[c] += ci_buf_at(a, x + (size_t)i, y + (size_t)j)[c] / (float)((2 * n + 1) * (2 * n + 1));
      });
      ci_buf_free(a);
      return out;
    });
}

/* He, Sun and Tang's guided filter, by the guide's three channels: the small picture's red as a line
   through the guide's colours, found around each small pixel and evened out, drawn at full size. */
CIImage *
out_CIGuidedFilter(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    IMAGE_OR_NIL(guide, @"inputGuideImage");
    CGRect e = guide.extent, se = in.extent;
    if (CGRectIsInfinite(e) || CGRectIsInfinite(se) || CGRectIsEmpty(e) || CGRectIsEmpty(se))
        return nil;
    if (se.size.width >= e.size.width && se.size.height >= e.size.height)
        return in;
    int radius = (int)fmax(num(f, kCIInputRadiusKey), 1);
    float eps = (float)num(f, @"inputEpsilon");
    double kx = e.size.width / se.size.width, ky = e.size.height / se.size.height;
    CIImage *reduced = [guide imageByApplyingTransform:CGAffineTransformMakeScale(1 / kx, 1 / ky) highQualityDownsample:YES];
    /* the guide's colour, and in alpha the red it's to give */
    CIImage *both = ci_combine(@[ reduced, in ], se, ^(double x, double y, const float *const *p, float *o) {
      memcpy(o, p[0], 3 * sizeof(float));
      o[3] = p[1][0];
    });
    CIImage *mean = mean_of(both, se, 1);
    CIImage * (^products)(int) = ^(int with) { /* each value times one of them */
      return mean_of(ci_map_premultiplied(both, se, ^(float *p) {
                         float v = p[with];
                         for (int c = 0; c < 4; c++)
                             p[c] *= v;
                     }), se, 1);
    };
    CIImage *line = ci_combine(@[ mean, products(0), products(1), products(2) ], se, ^(double x, double y, const float *const *p, float *o) {
      double m[3][4]; /* the covariances, and with the red */
      for (int i = 0; i < 3; i++) {
          for (int j = 0; j < 4; j++)
              m[i][j] = p[i + 1][j] - p[0][i] * p[0][j];
          m[i][i] += eps;
      }
      for (int i = 0; i < 3; i++)
          for (int k = i + 1; k < 3; k++) {
              double t = m[k][i] / m[i][i];
              for (int j = i; j < 4; j++)
                  m[k][j] -= t * m[i][j];
          }
      double a[3];
      for (int i = 2; i >= 0; i--) {
          a[i] = m[i][3];
          for (int j = i + 1; j < 3; j++)
              a[i] -= m[i][j] * a[j];
          a[i] /= m[i][i];
      }
      o[3] = p[0][3];
      for (int i = 0; i < 3; i++)
          o[i] = (float)a[i], o[3] -= o[i] * p[0][i];
    });
    CGRect full = CGRectMake(se.origin.x * kx, se.origin.y * ky, e.size.width, e.size.height);
    return ci_kernel(@[ clamped(mean_of(line, se, radius)), guide ], full, INFINITY, ^(double x, double y, const CISamples *s, float *o) {
      float ab[4], p[4];
      ci_sample(&s[0], x / kx, y / ky, ab);
      ci_sample(&s[1], x, y, p);
      o[0] = o[1] = o[2] = ab[0] * p[0] + ab[1] * p[1] + ab[2] * p[2] + ab[3];
      o[3] = 1;
    });
}

/* --- blurs that aren't the same everywhere, or every way --- */

/* Along a line at the angle, by a normal curve. */
CIImage *
out_CIMotionBlur(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    double sigma = num(f, kCIInputRadiusKey), angle = num(f, kCIInputAngleKey), dx = cos(angle), dy = sin(angle);
    int n = (int)nearbyint(3 * sigma);
    if (n < 1)
        return in;
    CGRect e = CGRectIsInfinite(in.extent) ? CGRectInfinite : CGRectIntegral(CGRectInset(in.extent, -n * fabs(dx), -n * fabs(dy)));
    return ci_kernel(@[ in ], e, n + 1, ^(double x, double y, const CISamples *s, float *o) {
      double sum = 0;
      for (int i = -n; i <= n; i++) {
          double w = exp(-i * i / (2 * sigma * sigma));
          float p[4];
          ci_sample(s, x + i * dx, y + i * dy, p);
          sum += w;
          for (int c = 0; c < 4; c++)
              o[c] += (float)w * p[c];
      }
      for (int c = 0; c < 4; c++)
          o[c] /= (float)sum;
    });
}

/* The picture at sizes from its own to a smaller one, on top of each other. */
CIImage *
out_CIZoomBlur(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint center = point(f, kCIInputCenterKey);
    double amount = num(f, kCIInputAmountKey), k = exp(-amount * 2 / 99);
    if (amount == 0)
        return in;
    CGRect e = in.extent;
    if (k < 1 && !CGRectIsInfinite(e))
        e = CGRectIntegral(CGRectUnion(e, CGRectMake((e.origin.x - center.x) / k + center.x, (e.origin.y - center.y) / k + center.y, e.size.width / k, e.size.height / k)));
    return ci_kernel(@[ in ], e, INFINITY, ^(double x, double y, const CISamples *s, float *o) {
      for (int i = 0; i < 100; i++) {
          double t = i / 99.0 - 0.5, at = k + (1 - k) * ((t + t * t * t) * 0.8 + 0.5);
          float p[4];
          ci_sample(s, center.x + (x - center.x) * at, center.y + (y - center.y) * at, p);
          for (int c = 0; c < 4; c++)
              o[c] += p[c] / 100;
      }
    });
}

/* A quarter of the picture's pixels, each the mean of four samples around it. */
static CIImage *
halved(CIImage *in)
{
    CGRect e = in.extent;
    if (!CGRectIsInfinite(e)) {
        double x0 = floor((CGRectGetMinX(e) - 1) / 2), y0 = floor((CGRectGetMinY(e) - 1) / 2);
        e = CGRectMake(x0, y0, ceil((CGRectGetMaxX(e) + 1) / 2) - x0, ceil((CGRectGetMaxY(e) + 1) / 2) - y0);
    }
    return ci_kernel(@[ in ], e, INFINITY, ^(double x, double y, const CISamples *s, float *o) {
      static const int8_t at[4][2] = {{0, 1}, {0, -1}, {1, 0}, {-1, 0}};
      for (int i = 0; i < 4; i++) {
          float p[4];
          ci_sample(s, 2 * x + at[i][0], 2 * y + at[i][1], p);
          for (int c = 0; c < 4; c++)
              o[c] += p[c] / 4;
      }
    });
}

/* A smaller picture drawn 1/scale times as large, through a cubic B-spline. */
static void
enlarged(const CISamples *s, double x, double y, double scale, float *o)
{
    double at[2] = {x * scale - 0.5, y * scale - 0.5}, w[2][4];
    for (int i = 0; i < 2; i++) {
        double t = at[i] - floor(at[i]), u = 1 - t;
        at[i] = floor(at[i]);
        w[i][0] = u * u * u / 6, w[i][3] = t * t * t / 6;
        w[i][1] = (4 - 6 * t * t + 3 * t * t * t) / 6, w[i][2] = 1 - w[i][0] - w[i][1] - w[i][3];
    }
    o[0] = o[1] = o[2] = o[3] = 0;
    for (int j = 0; j < 4; j++)
        for (int i = 0; i < 4; i++) {
            float p[4];
            ci_sample(s, at[0] + i - 0.5, at[1] + j - 0.5, p);
            for (int c = 0; c < 4; c++)
                o[c] += (float)(w[0][i] * w[1][j]) * p[c];
        }
}

/* As much as the mask says, between pictures each half the size of the one before. */
CIImage *
out_CIMaskedVariableBlur(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    IMAGE_OR_NIL(mask, @"inputMask");
    enum { LEVELS = 6 };
    double radius = num(f, kCIInputRadiusKey);
    NSMutableArray *images = [NSMutableArray arrayWithObjects:mask, in, nil];
    for (int i = 0; i < LEVELS; i++)
        [images addObject:halved(images.lastObject)];
    CGRect e = [images.lastObject extent];
    if (!CGRectIsInfinite(e))
        e = CGRectApplyAffineTransform(CGRectInset(e, -2, -2), CGAffineTransformMakeScale(1 << LEVELS, 1 << LEVELS));
    return ci_kernel(images, e, INFINITY, ^(double x, double y, const CISamples *s, float *o) {
      float m[4], a[4], b[4];
      ci_sample(&s[0], x, y, m);
      double level = fmin(fmax(log2(clampf(m[1], 0, 1) * radius * 4 / 3), 0), LEVELS);
      int i = (int)level;
      if (i == 0)
          ci_sample(&s[1], x, y, a);
      else
          enlarged(&s[1 + i], x, y, 1.0 / (1 << i), a);
      if (level == i) {
          memcpy(o, a, sizeof a);
          return;
      }
      enlarged(&s[2 + i], x, y, 1.0 / (2 << i), b);
      for (int c = 0; c < 4; c++)
          o[c] = mixf(a[c], b[c], (float)(level - i));
    });
}

/* --- sharpening and tracing --- */

/* The luma away from its blur; the colour's difference from it with it. */
CIImage *
out_CISharpenLuminance(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    float k = 1 + (float)num(f, kCIInputSharpnessKey);
    return ci_combine(@[ in, gaussian(clamped(in), num(f, kCIInputRadiusKey)) ], in.extent, ^(double x, double y, const float *const *p, float *o) {
      float l[2], v[3];
      for (int i = 0; i < 2; i++)
          l[i] = 0.299f * p[i][0] + 0.587f * p[i][1] + 0.114f * p[i][2];
      v[0] = mixf(l[1], l[0], k);
      v[1] = mixf(p[1][0] - l[1], p[0][0] - l[0], k), v[2] = mixf(p[1][2] - l[1], p[0][2] - l[0], k);
      o[0] = v[0] + v[1], o[2] = v[0] + v[2];
      o[1] = v[0] - (0.299f * v[1] + 0.114f * v[2]) / 0.587f;
      o[3] = p[0][3];
    });
}

/* The square of how much each colour changes across the two diagonals of 2 x 2 pixels. */
CIImage *
out_CIEdges(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    float k = (float)num(f, kCIInputIntensityKey);
    return ci_kernel(@[ in ], in.extent, 1, ^(double x, double y, const CISamples *s, float *o) {
      float p[4][4];
      ci_sample(s, x, y, p[0]);
      ci_sample(s, x + 1, y - 1, p[1]);
      ci_sample(s, x, y - 1, p[2]);
      ci_sample(s, x + 1, y, p[3]);
      for (int c = 0; c < 3; c++)
          o[c] = ((p[0][c] - p[1][c]) * (p[0][c] - p[1][c]) + (p[2][c] - p[3][c]) * (p[2][c] - p[3][c])) * k;
      o[3] = p[0][3];
    });
}

/* A woodcut: white where the picture is lighter than its blur, smoothed and hardened again. */
CIImage *
out_CIEdgeWork(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    double radius = num(f, kCIInputRadiusKey);
    float contrast = (float)(radius * (3.3894 + 0.1106 * radius));
    CIImage *grey = ci_map_premultiplied(in, in.extent, ^(float *p) { p[0] = p[1] = p[2] = 0.299f * p[0] + 0.587f * p[1] + 0.114f * p[2]; });
    CIImage *lighter = ci_combine(@[ grey, gaussian(grey, radius) ], in.extent, ^(double x, double y, const float *const *p, float *o) {
      o[0] = o[1] = o[2] = o[3] = clampf((p[0][0] - p[1][0]) * 1000, 0, 1);
    });
    CIImage *soft = gaussian(lighter, radius);
    return ci_map_premultiplied(soft, soft.extent, ^(float *p) {
      for (int c = 0; c < 4; c++)
          p[c] = clampf((p[c] - 0.5f) * contrast + 0.5f, 0, 1);
    });
}

/* --- the most and the least around --- */

/* Over a disc; a large one is put together from rings of eight points, each three times the one before. */
static CIImage *
extreme(CIImage *in, double radius, BOOL most)
{
    BOOL disc = radius <= 4;
    double left = radius;
    CIImage *out = in;
    for (double step = 1; left > 0; step *= 3) {
        double d = disc || left <= step ? left : step;
        int n = (int)ceil(d);
        CGRect e = CGRectIsInfinite(out.extent) ? CGRectInfinite : CGRectInset(out.extent, -n, -n);
        CIImage *from = out;
        out = ci_image(e, ^CIBuf(CGRect r) {
          CIBuf a = ci_render(from, CGRectInset(r, -n, -n)), b = ci_buf_alloc(r);
          int at[256][2], count = 0;
          if (disc) {
              for (int j = -n; j <= n; j++)
                  for (int i = -n; i <= n; i++)
                      if (i * i + j * j <= d * d)
                          at[count][0] = i, at[count++][1] = j;
          } else {
              int s[3] = {(int)floor(0.5 - d), 0, (int)floor(0.5 + d)}, k[2] = {(int)floor(0.5 - d * M_SQRT1_2), (int)floor(0.5 + d * M_SQRT1_2)};
              for (int i = 0; i < 3; i++) {
                  at[count][0] = s[i], at[count++][1] = 0;
                  at[count][0] = 0, at[count++][1] = s[i];
              }
              for (int i = 0; i < 4; i++)
                  at[count][0] = k[i & 1], at[count++][1] = k[i >> 1];
          }
          const int(*points)[2] = (const int(*)[2])at;
          int points_count = count;
          ci_rows(b.h, ^(size_t y) {
            for (size_t x = 0; x < b.w; x++) {
                float *o = ci_buf_at(b, x, y);
                memcpy(o, ci_buf_at(a, x + (size_t)n, y + (size_t)n), 4 * sizeof(float));
                for (int i = 0; i < points_count; i++) {
                    const float *p = ci_buf_at(a, x + (size_t)(n + points[i][0]), y + (size_t)(n + points[i][1]));
                    for (int c = 0; c < 4; c++)
                        o[c] = most ? fmaxf(o[c], p[c]) : fminf(o[c], p[c]);
                }
            }
          });
          ci_buf_free(a);
          return b;
        });
        left -= d;
    }
    return out;
}

static CIImage *
morphology(CIFilter *f, BOOL most)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return extreme(in, fmax(num(f, kCIInputRadiusKey), 0), most);
}

CIImage *out_CIMorphologyMaximum(CIFilter *f) { return morphology(f, YES); }
CIImage *out_CIMorphologyMinimum(CIFilter *f) { return morphology(f, NO); }

/* Half the difference between them. */
CIImage *
out_CIMorphologyGradient(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return ci_combine(@[ morphology(f, YES), morphology(f, NO) ], in.extent, ^(double x, double y, const float *const *p, float *o) {
      for (int c = 0; c < 3; c++)
          o[c] = (p[0][c] - p[1][c]) / 2;
      o[3] = p[0][3];
    });
}
