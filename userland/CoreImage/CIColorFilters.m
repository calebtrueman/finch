/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The filters that change a pixel's colour by itself: more blend modes, Lab, curves,
 * colour maps, the photo effects, tone mapping, depth and disparity, dithering.
 */
#import "CIKernels.h"

/* --- blending --- */

CIImage *
out_CILinearLightBlendMode(CIFilter *f)
{
    return blend(f, ^float(float cb, float cs) { return clampf(cb + 2 * cs - 1, 0, 1); });
}

CIImage *
out_CIPinLightBlendMode(CIFilter *f)
{
    return blend(f, ^float(float cb, float cs) { return clampf(cb, clampf(2 * cs - 1, 0, 1), clampf(2 * cs, 0, 1)); });
}

CIImage *
out_CIVividLightBlendMode(CIFilter *f)
{
    return blend(f, ^float(float cb, float cs) {
      return clampf(cs > 0.5f ? cb / fmaxf(2 * (1 - cs), 1e-7f) : 1 - (1 - cb) / fmaxf(2 * cs, 1e-7f), 0, 1);
    });
}

CIImage *
out_CIMix(CIFilter *f)
{
    CIImage *over = img(f, kCIInputImageKey), *under = img(f, kCIInputBackgroundImageKey);
    float k = (float)num(f, kCIInputAmountKey);
    if (k == 1)
        return over;
    if (k == 0)
        return under;
    if (!over && !under)
        return nil;
    CIImage *a = over ?: [CIImage emptyImage], *b = under ?: [CIImage emptyImage];
    CGRect e = over && under ? CGRectUnion(over.extent, under.extent) : (over ?: under).extent;
    return ci_combine(@[ a, b ], e, ^(double x, double y, const float *const *p, float *o) {
      for (int c = 0; c < 4; c++)
          o[c] = mixf(p[1][c], p[0][c], k);
    });
}

/* --- Lab --- */

/* CIE Lab from linear sRGB, relative to its white. */
static void
lab_from_rgb(const float *rgb, float *lab)
{
    static const float m[3][3] = {{0.45235f, 0.39953f, 0.148409f}, {0.222488f, 0.716873f, 0.060608f}, {0.016868f, 0.117668f, 0.865571f}};
    float t[3];
    for (int i = 0; i < 3; i++) {
        float v = fmaxf(rgb[0] * m[i][0] + rgb[1] * m[i][1] + rgb[2] * m[i][2], 0);
        t[i] = v < 0.008856f ? 7.787f * v + 16 / 116.0f : cbrtf(v);
    }
    lab[0] = 116 * t[1] - 16;
    lab[1] = 500 * (t[0] - t[1]);
    lab[2] = 200 * (t[1] - t[2]);
}

static void
rgb_from_lab(const float *lab, float *rgb)
{
    static const float m[3][3] = {{3.02128f, -1.61739f, -0.404772f}, {-0.94355f, 1.91628f, 0.0275996f}, {0.0693907f, -0.228985f, 1.15944f}};
    float l = (lab[0] + 16) / 116, t[3] = {l + lab[1] / 500, l, l - lab[2] / 200};
    for (int i = 0; i < 3; i++)
        t[i] = t[i] < 6 / 29.0f ? 0.1284185f * (t[i] - 16 / 116.0f) : t[i] * t[i] * t[i];
    for (int i = 0; i < 3; i++)
        rgb[i] = t[0] * m[i][0] + t[1] * m[i][1] + t[2] * m[i][2];
}

CIImage *
out_CIConvertRGBtoLab(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    BOOL normalize = [[f valueForKey:@"inputNormalize"] boolValue];
    return ci_map_premultiplied(in, in.extent, ^(float *p) {
      float lab[3];
      lab_from_rgb(p, lab);
      p[0] = normalize ? lab[0] / 100 : lab[0];
      for (int c = 1; c < 3; c++)
          p[c] = normalize ? lab[c] / 128 + 0.5f : lab[c];
    });
}

CIImage *
out_CIConvertLabToRGB(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    BOOL normalize = [[f valueForKey:@"inputNormalize"] boolValue];
    return ci_map_premultiplied(in, in.extent, ^(float *p) {
      float lab[3] = {p[0], p[1], p[2]};
      if (normalize)
          lab[0] *= 100, lab[1] = (lab[1] - 0.5f) * 128, lab[2] = (lab[2] - 0.5f) * 128;
      rgb_from_lab(lab, p);
    });
}

/* The CIE 1994 difference, with the chroma taken between the two. */
static float
delta_e(const float *p, const float *q)
{
    float a[3], b[3];
    lab_from_rgb(p, a);
    lab_from_rgb(q, b);
    float c1 = hypotf(a[1], a[2]), c2 = hypotf(b[1], b[2]), mean = sqrtf(c1 * c2);
    float dl = a[0] - b[0], da = a[1] - b[1], db = a[2] - b[2], dc = c1 - c2;
    float dh2 = fmaxf(da * da + db * db - dc * dc, 0), sc = 1 + 0.045f * mean, sh = 1 + 0.015f * mean;
    return sqrtf(dl * dl + dc * dc / (sc * sc) + dh2 / (sh * sh));
}

/* The larger of the differences over white and over black. */
CIImage *
out_CILabDeltaE(CIFilter *f)
{
    IMAGE_OR_NIL(a, kCIInputImageKey);
    IMAGE_OR_NIL(b, @"inputImage2");
    return ci_combine(@[ a, b ], CGRectUnion(a.extent, b.extent), ^(double x, double y, const float *const *p, float *o) {
      float white[2][3];
      for (int i = 0; i < 2; i++)
          for (int c = 0; c < 3; c++)
              white[i][c] = p[i][c] + 1 - p[i][3];
      float d = fmaxf(delta_e(white[0], white[1]), delta_e(p[0], p[1]));
      for (int c = 0; c < 4; c++)
          o[c] = d;
    });
}

/* --- curves and maps --- */

CIImage *
out_CIColorCurves(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    NSData *data = [f valueForKey:@"inputCurvesData"];
    CIVector *domain = vec(f, @"inputCurvesDomain");
    size_t n = [data isKindOfClass:[NSData class]] ? data.length / (3 * sizeof(float)) : 0;
    if (!n || !domain)
        return nil;
    float lo = (float)domain.X, span = (float)(domain.Y - domain.X);
    id space = [f valueForKey:@"inputColorSpace"];
    /* the table's own space; the working space when none is given */
    BOOL encoded = space && !ci_space_is_linear((CGColorSpaceRef)space);
    data = [[data copy] autorelease];
    return ci_map(in, in.extent, ^(float *p) {
      const float *t = data.bytes;
      for (int c = 0; c < 3; c++) {
          float v = ((encoded ? ci_srgb_from_linear(p[c]) : p[c]) - lo) / span;
          float at = clampf(v, 0, 1) * (float)(n - 1);
          size_t i = (size_t)at, j = i + 1 < n ? i + 1 : i;
          v = mixf(t[i * 3 + (size_t)c], t[j * 3 + (size_t)c], at - (float)i);
          p[c] = encoded ? ci_linear_from_srgb(v) : v;
      }
    });
}

/* Colours along the luminance, from black to white: where, and the sRGB colour there. */
typedef struct {
    uint8_t at, rgb[3];
} Stop;

static CIImage *
luma_map(CIFilter *f, const Stop *stops, int n)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return ci_map_premultiplied(in, in.extent, ^(float *p) {
      float v = clampf(p[0] * 0.299f + p[1] * 0.587f + p[2] * 0.114f, 0, 1) * 255;
      int i = 1;
      while (i < n - 1 && v > stops[i].at)
          i++;
      const Stop *a = &stops[i - 1], *b = &stops[i];
      float t = clampf((v - a->at) / (float)(b->at - a->at), 0, 1);
      for (int c = 0; c < 3; c++)
          p[c] = ci_linear_from_srgb(mixf(a->rgb[c], b->rgb[c], t) / 255) * (p[3] > 0 ? 1 : 0);
    });
}

CIImage *
out_CIThermal(CIFilter *f)
{
    static const Stop stops[] = {
#include "CIThermalStops.inc"
    };
    return luma_map(f, stops, sizeof stops / sizeof *stops);
}

CIImage *
out_CIXRay(CIFilter *f)
{
    static const Stop stops[] = {
#include "CIXRayStops.inc"
    };
    return luma_map(f, stops, sizeof stops / sizeof *stops);
}

/* --- photo effects --- */

#include "CIPhotoEffects.inc"

static float
polynomial(const float *k, const float *rgb)
{
    float r = rgb[0], g = rgb[1], b = rgb[2], v = k[0] + k[1] * r + k[2] * g + k[3] * b;
    float two[6] = {r * r, r * g, r * b, g * g, g * b, b * b};
    for (int i = 0; i < 6; i++)
        v += k[4 + i] * two[i];
    float three[10] = {two[0] * r, two[0] * g, two[0] * b, r * two[3], r * two[4], r * two[5], two[3] * g, two[3] * b, g * two[5], two[5] * b};
    for (int i = 0; i < 10; i++)
        v += k[10 + i] * three[i];
    float four[15] = {two[0] * two[0], two[0] * two[1], two[0] * two[2], two[0] * two[3], two[0] * two[4], two[0] * two[5], r * three[6], r * three[7],
                      r * three[8],    r * three[9],    three[6] * g,    three[6] * b,    two[3] * two[5], g * three[9],    b * three[9]};
    for (int i = 0; i < 15; i++)
        v += k[20 + i] * four[i];
    return clampf(v, 0, 1);
}

static void
look(const float (*k)[35], int channels, const float *rgb, float *out)
{
    for (int c = 0; c < 3; c++)
        out[c] = c < channels ? polynomial(k[c], rgb) : out[0];
}

static CIImage *
photo_effect(CIFilter *f, const float (*k)[35], int channels)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    BOOL extrapolate = [[f valueForKey:@"inputExtrapolate"] boolValue];
    return ci_map(in, in.extent, ^(float *p) {
      static const float mid[3] = {0.3f, 0.3f, 0.3f};
      float v[3], inside[3], o[3], far = 0, near = 0;
      for (int c = 0; c < 3; c++) {
          v[c] = ci_srgb_from_linear(p[c]);
          inside[c] = clampf(v[c], 0, 1);
          far += (v[c] - mid[c]) * (v[c] - mid[c]);
          near += (inside[c] - mid[c]) * (inside[c] - mid[c]);
      }
      look(k, channels, inside, o);
      if (extrapolate && far > near) { /* on along the line from a dark grey, as far as the colour is outside */
          float base[3];
          look(k, channels, mid, base);
          for (int c = 0; c < 3; c++)
              o[c] = base[c] + (o[c] - base[c]) * sqrtf(far / near);
      }
      for (int c = 0; c < 3; c++)
          p[c] = ci_linear_from_srgb(o[c]);
    });
}

CIImage *out_CIPhotoEffectChrome(CIFilter *f) { return photo_effect(f, kChrome, 3); }
CIImage *out_CIPhotoEffectFade(CIFilter *f) { return photo_effect(f, kFade, 3); }
CIImage *out_CIPhotoEffectInstant(CIFilter *f) { return photo_effect(f, kInstant, 3); }
CIImage *out_CIPhotoEffectMono(CIFilter *f) { return photo_effect(f, kMono, 1); }
CIImage *out_CIPhotoEffectNoir(CIFilter *f) { return photo_effect(f, kNoir, 1); }
CIImage *out_CIPhotoEffectProcess(CIFilter *f) { return photo_effect(f, kProcess, 3); }
CIImage *out_CIPhotoEffectTonal(CIFilter *f) { return photo_effect(f, kTonal, 1); }
CIImage *out_CIPhotoEffectTransfer(CIFilter *f) { return photo_effect(f, kTransfer, 3); }

/* --- depth --- */

static CIImage *
reciprocal(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    return ci_map_premultiplied(in, in.extent, ^(float *p) {
      p[0] = 1 / fmaxf(p[0], 1e-6f);
    });
}

CIImage *out_CIDepthToDisparity(CIFilter *f) { return reciprocal(f); }
CIImage *out_CIDisparityToDepth(CIFilter *f) { return reciprocal(f); }

/* --- dithering --- */

CIImage *
out_CIDither(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    float amount = (float)num(f, kCIInputIntensityKey);
    return ci_combine(@[ in ], in.extent, ^(double x, double y, const float *const *p, float *o) {
      size_t nx = (size_t)(fract(x / CI_NOISE) * CI_NOISE), ny = CI_NOISE - 1 - (size_t)(fract(y / CI_NOISE) * CI_NOISE);
      const uint8_t *n = ci_noise() + (ny * CI_NOISE + nx) * 4;
      float v = (n[0] + n[1] + n[2] + n[3]) / 1020.0f - 0.5f, a = p[0][3];
      for (int c = 0; c < 3; c++)
          o[c] = p[0][c] + amount * v * a;
      o[3] = a;
    });
}

/* --- tone mapping --- */

/* linear sRGB <-> linear Rec. 2020 */
static const float kTo2020[3][3] = {{0.627404f, 0.329283f, 0.043313f}, {0.069097f, 0.919540f, 0.011362f}, {0.016391f, 0.088013f, 0.895595f}};
static const float kFrom2020[3][3] = {{1.660491f, -0.587641f, -0.072850f}, {-0.124550f, 1.132900f, -0.008349f}, {-0.018151f, -0.100579f, 1.118730f}};

static void
times(const float (*m)[3], const float *v, float *o)
{
    float r[3];
    for (int i = 0; i < 3; i++)
        r[i] = m[i][0] * v[0] + m[i][1] * v[1] + m[i][2] * v[2];
    memcpy(o, r, sizeof r);
}

/* A picture as bright as source times white, brought down to target times white: straight up to
   white, then a bend that ends flat at the target, with a little gamma. */
CIImage *
out_CIToneMapHeadroom(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    double source = num(f, @"inputSourceHeadroom"), target = num(f, @"inputTargetHeadroom");
    if (source <= 1 || target < 1)
        return in;
    target = fmin(target, source);
    double stops = fmin(log2(source), 3), past = fmax(stops - 1.8 * (target - 1), 0);
    double gamma = 1 - past / 30, white = pow((1 - past * 0.65 / 3) / target, 1 / gamma) * target;
    double bend = 1 + 0.65 * (target / white - 1), a = 1 - 2 * bend + source;
    return ci_map(in, in.extent, ^(float *p) {
      times(kTo2020, p, p);
      double most = fmax(fmax(fmax(p[0], p[1]), p[2]), 0.001), v = white * most;
      if (most >= source) {
          v = target;
      } else if (most > 1) { /* where the bend is at this brightness */
          double t = fabs(a) < 1e-9 ? (most - 1) / (2 * (bend - 1)) : (sqrt(fmax(a * most + bend * bend - source, 0)) + 1 - bend) / a;
          v = (1 - t) * (1 - t) * white + 2 * (1 - t) * t * bend * white + t * t * target;
      }
      float ratio = (float)fmin(pow(v / target, gamma) * target / most, 1);
      for (int c = 0; c < 3; c++)
          p[c] = fminf(p[c] * ratio, (float)target);
      times(kFrom2020, p, p);
    });
}

/* --- tones --- */

/* A curve through five points in sRGB's values: a natural cubic spline. */
CIImage *
out_CIToneCurve(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    struct {
        double x[5], y[5], slope[5], bend[5], rate[5];
    } s;
    for (int i = 0; i < 5; i++) {
        CIVector *v = vec(f, [NSString stringWithFormat:@"inputPoint%d", i]);
        s.x[i] = v ? v.X : i / 4.0, s.y[i] = v ? v.Y : i / 4.0;
        if (i && s.x[i] <= s.x[i - 1])
            return in;
    }
    /* the second derivatives, nothing at the ends */
    double h[4], rise[4], diagonal[5] = {1, 0, 0, 0, 1}, m[5] = {0};
    for (int i = 0; i < 4; i++)
        h[i] = s.x[i + 1] - s.x[i], rise[i] = (s.y[i + 1] - s.y[i]) / h[i];
    for (int i = 1; i < 4; i++) {
        double k = i > 1 ? h[i - 1] / diagonal[i - 1] : 0;
        diagonal[i] = 2 * (h[i - 1] + h[i]) - k * (i > 1 ? h[i - 1] : 0);
        m[i] = 6 * (rise[i] - rise[i - 1]) - k * m[i - 1];
    }
    for (int i = 3; i > 0; i--)
        m[i] = (m[i] - h[i] * m[i + 1]) / diagonal[i];
    for (int i = 0; i < 4; i++) {
        s.slope[i] = rise[i] - h[i] * (2 * m[i] + m[i + 1]) / 6;
        s.bend[i] = m[i] / 2, s.rate[i] = (m[i + 1] - m[i]) / (6 * h[i]);
    }
    s.slope[4] = rise[3] + h[3] * (2 * m[4] + m[3]) / 6;
    BOOL extrapolate = [[f valueForKey:@"inputExtrapolate"] boolValue];
    return ci_map(in, in.extent, ^(float *p) {
      for (int c = 0; c < 3; c++) {
          double v = ci_srgb_from_linear(p[c]), y;
          if (v < s.x[0]) {
              y = s.y[0];
          } else if (v >= s.x[4]) {
              y = s.y[4] + (extrapolate ? s.slope[4] * (v - s.x[4]) : 0);
          } else {
              int i = 3;
              while (i && v < s.x[i])
                  i--;
              double t = v - s.x[i];
              y = s.y[i] + t * (s.slope[i] + t * (s.bend[i] + t * s.rate[i]));
          }
          p[c] = ci_linear_from_srgb((float)(extrapolate ? fmax(y, 0) : fmin(fmax(y, 0), 1)));
      }
    });
}

/* More colour where there's little, less change to skin; or less colour. */
CIImage *
out_CIVibrance(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    float a = clampf((float)num(f, kCIInputAmountKey), -1, 1);
    if (a == 0)
        return in;
    return ci_map(in, in.extent, ^(float *p) {
      float v[3], grey = 0, sat = 0, most = 0;
      for (int c = 0; c < 3; c++)
          v[c] = clampf(p[c], 1e-4f, 0.9999f), grey += v[c] / 3;
      for (int c = 0; c < 3; c++) {
          float s = fmaxf((v[c] - grey) / (1 - grey), (grey - v[c]) / grey);
          sat = fmaxf(sat, s);
          if (c == 0)
              most = s;
      }
      float skin = 0.15f + 0.7f * clampf(fminf(v[0] - v[1], 2 * v[1] - v[2]) * 4 * (1 - most) / grey, 0, 1);
      float boost = a > 0 ? a * (3 + sat * (-1.5f - 4.5f * a + sat * (4.5f * a * a - 0.5f + sat * (0.125f - 4.5f * (a - 0.5f) * (a - 0.5f)))))
                          : a * (sat * (sat - 1) + 1);
      for (int c = 0; c < 3; c++)
          p[c] += clampf(v[c] + (v[c] - grey) * boost * (1 - skin), 0, 1) - v[c];
    });
}

/* The chromaticity of a white: given as such, or as a correlated colour temperature and a tint across
   the isotherm. By Robertson's method, with his table (Wyszecki and Stiles, Color Science). */
static void
white_xy(CIVector *v, double *x, double *y)
{
    static const float line[31][4] = {/* reciprocal megakelvins, u, v, the isotherm's slope */
                                      {0, 0.18006f, 0.26352f, -0.24341f},    {10, 0.18066f, 0.26589f, -0.25479f},  {20, 0.18133f, 0.26846f, -0.26876f},
                                      {30, 0.18208f, 0.27119f, -0.28539f},   {40, 0.18293f, 0.27407f, -0.30470f},  {50, 0.18388f, 0.27709f, -0.32675f},
                                      {60, 0.18494f, 0.28021f, -0.35156f},   {70, 0.18611f, 0.28342f, -0.37915f},  {80, 0.18740f, 0.28668f, -0.40955f},
                                      {90, 0.18880f, 0.28997f, -0.44278f},   {100, 0.19032f, 0.29326f, -0.47888f}, {125, 0.19462f, 0.30141f, -0.58204f},
                                      {150, 0.19962f, 0.30921f, -0.70471f},  {175, 0.20525f, 0.31647f, -0.84901f}, {200, 0.21142f, 0.32312f, -1.0182f},
                                      {225, 0.21807f, 0.32909f, -1.2168f},   {250, 0.22511f, 0.33439f, -1.4512f},  {275, 0.23247f, 0.33904f, -1.7298f},
                                      {300, 0.24010f, 0.34308f, -2.0637f},   {325, 0.24702f, 0.34655f, -2.4681f},  {350, 0.25591f, 0.34951f, -2.9641f},
                                      {375, 0.26400f, 0.35200f, -3.5814f},   {400, 0.27218f, 0.35407f, -4.3633f},  {425, 0.28039f, 0.35577f, -5.3762f},
                                      {450, 0.28863f, 0.35714f, -6.7262f},   {475, 0.29685f, 0.35823f, -8.5955f},  {500, 0.30505f, 0.35907f, -11.324f},
                                      {525, 0.31320f, 0.35968f, -15.628f},   {550, 0.32129f, 0.36011f, -23.325f},  {575, 0.32931f, 0.36038f, -40.770f},
                                      {600, 0.33724f, 0.36051f, -116.45f}};
    double a = v ? v.X : 6500, b = v ? v.Y : 0;
    if (a > 0 && a < 1) { /* already x and y */
        *x = a, *y = b;
        return;
    }
    double r = 1e6 / fmax(a, 1);
    int i = 1;
    while (i < 30 && r > line[i][0])
        i++;
    const float *p = line[i - 1], *q = line[i];
    double t = (r - p[0]) / (q[0] - p[0]), lp = hypot(1, p[3]), lq = hypot(1, q[3]);
    double du = (1 - t) / lp + t / lq, dv = (1 - t) * p[3] / lp + t * q[3] / lq, l = hypot(du, dv);
    double u = p[1] + (q[1] - p[1]) * t - b / 3000 * du / l, w = p[2] + (q[2] - p[2]) * t - b / 3000 * dv / l;
    *x = 1.5 * u / (u - 4 * w + 2), *y = w / (u - 4 * w + 2);
}

static void
multiply3(const double (*a)[3], const double (*b)[3], double (*o)[3])
{
    for (int i = 0; i < 3; i++)
        for (int j = 0; j < 3; j++)
            o[i][j] = a[i][0] * b[0][j] + a[i][1] * b[1][j] + a[i][2] * b[2][j];
}

static void
inverse3(const double (*m)[3], double (*o)[3])
{
    double d = 0;
    for (int i = 0; i < 3; i++)
        for (int j = 0; j < 3; j++) {
            int a = (j + 1) % 3, b = (j + 2) % 3, c = (i + 1) % 3, e = (i + 2) % 3;
            o[i][j] = m[a][c] * m[b][e] - m[a][e] * m[b][c];
        }
    for (int j = 0; j < 3; j++)
        d += m[0][j] * o[j][0];
    for (int i = 0; i < 9; i++)
        o[i / 3][i % 3] /= d;
}

/* What's white under one light made white under another: Bradford's adaptation. */
CIImage *
out_CITemperatureAndTint(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    /* the working space's colours as macOS's filter takes them, for D50 */
    static const double xyz[3][3] = {{0.454268, 0.353316, 0.1566167}, {0.2418987, 0.6736519, 0.0844487}, {0.0148908, 0.0906232, 0.7193861}};
    static const double cones[3][3] = {{0.8951, 0.2664, -0.1614}, {-0.7502, 1.7135, 0.0367}, {0.0389, -0.0685, 1.0296}};
    double x[2], y[2];
    white_xy(vec(f, @"inputNeutral"), &x[0], &y[0]);
    white_xy(vec(f, @"inputTargetNeutral"), &x[1], &y[1]);
    if ((fabs(x[0] - x[1]) < 0.0005 && fabs(y[0] - y[1]) < 0.0005) || y[0] <= 0 || y[1] <= 0)
        return in;
    double to[3][3], back[3][3], scaled[3][3], all[3][3];
    multiply3(cones, xyz, to);
    inverse3(to, back);
    for (int i = 0; i < 3; i++) {
        double k[2];
        for (int w = 0; w < 2; w++)
            k[w] = (cones[i][0] * x[w] + cones[i][1] * y[w] + cones[i][2] * (1 - x[w] - y[w])) / y[w];
        for (int j = 0; j < 3; j++)
            scaled[i][j] = to[i][j] * k[1] / k[0];
    }
    multiply3(back, scaled, all);
    struct {
        float m[3][3];
    } s;
    for (int i = 0; i < 9; i++)
        s.m[i / 3][i % 3] = (float)all[i / 3][i % 3];
    return ci_map_premultiplied(in, in.extent, ^(float *p) { times(s.m, p, p); });
}

/* --- maps from a picture, and colours looked for --- */

CIImage *
out_CIColorMap(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    IMAGE_OR_NIL(gradient, @"inputGradientImage");
    CGRect e = gradient.extent;
    if (CGRectIsInfinite(e) || CGRectIsEmpty(e))
        return nil;
    return ci_kernel(@[ in, gradient ], in.extent, INFINITY, ^(double x, double y, const CISamples *s, float *o) {
      float p[4];
      ci_sample(&s[0], x, y, p);
      float l = p[3] > 0 ? clampf(luma(p) / p[3], 0, 1) : 0;
      ci_sample(&s[1], e.origin.x + l * (e.size.width - 1) + 0.5, e.origin.y + 0.5, o);
      for (int c = 0; c < 4; c++)
          o[c] *= p[3];
    });
}

CIImage *
out_CIColorAbsoluteDifference(CIFilter *f)
{
    IMAGE_OR_NIL(a, kCIInputImageKey);
    IMAGE_OR_NIL(b, @"inputImage2");
    return ci_combine(@[ a, b ], CGRectIntersection(a.extent, b.extent), ^(double x, double y, const float *const *p, float *o) {
      float pa = p[0][3], qa = p[1][3];
      o[3] = pa * qa;
      for (int c = 0; c < 3 && o[3] > 0; c++)
          o[c] = fabsf(p[0][c] / pa - p[1][c] / qa) * qa * o[3];
    });
}

/* Three colours, each replaced where the picture is close to it; white elsewhere. */
CIImage *
out_CISpotColor(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    struct {
        float from[3][4], to[3][4], near[3], contrast[3];
    } s;
    for (int i = 0; i < 3; i++) {
        col_straight(f, [NSString stringWithFormat:@"inputCenterColor%d", i + 1], s.from[i]);
        col(f, [NSString stringWithFormat:@"inputReplacementColor%d", i + 1], s.to[i]);
        s.near[i] = (float)num(f, [NSString stringWithFormat:@"inputCloseness%d", i + 1]);
        s.contrast[i] = 1 / fmaxf(1 - (float)num(f, [NSString stringWithFormat:@"inputContrast%d", i + 1]), 1e-5f);
    }
    return ci_map_premultiplied(in, in.extent, ^(float *p) {
      float a = fmaxf(p[3], 1e-5f), o[4] = {1, 1, 1, 1};
      for (int i = 0; i < 3; i++) {
          float d = 0;
          for (int c = 0; c < 3; c++)
              d += (p[c] / a - s.from[i][c]) * (p[c] / a - s.from[i][c]);
          float t = clampf((s.near[i] - sqrtf(d)) * s.contrast[i] + 0.5f, 0, 1);
          for (int c = 0; c < 4; c++)
              o[c] = s.to[i][c] * t + (1 - s.to[i][3] * t) * o[c];
      }
      memcpy(p, o, sizeof o);
    });
}

/* --- light on the picture --- */

CIImage *
out_CIVignette(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGRect e = in.extent;
    double intensity = num(f, kCIInputIntensityKey), radius = fmin(fmax(num(f, kCIInputRadiusKey), 0), 2);
    if (fabs(intensity) < 0.01 || CGRectIsInfinite(e))
        return in;
    double cx = CGRectGetMidX(e), cy = CGRectGetMidY(e), far = fmin(e.size.width, e.size.height) / 2 * (4 - radius);
    return ci_combine(@[ in ], e, ^(double x, double y, const float *const *p, float *o) {
      double d2 = (x - cx) * (x - cx) + (y - cy) * (y - cy);
      float v = (float)pow(fmax(1 - d2 / (far * far), 0), 2 * intensity);
      for (int c = 0; c < 4; c++)
          o[c] = p[0][c] * (c < 3 ? v : 1);
    });
}

CIImage *
out_CIVignetteEffect(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CGPoint center = point(f, kCIInputCenterKey);
    double radius = fmax(num(f, kCIInputRadiusKey), 1e-6), falloff = num(f, @"inputFalloff"), k = num(f, kCIInputIntensityKey);
    return ci_combine(@[ in ], in.extent, ^(double x, double y, const float *const *p, float *o) {
      double t = fmin(fmax((hypot(x - center.x, y - center.y) / radius - 0.5 + falloff) / (1 + 2 * falloff), 0), 1);
      t = t * t * t * (t * (6 * t - 15) + 10);
      double v = 1 - t * k;
      /* less light goes down a curve of its own, more goes straight up */
      v = k >= 0 ? (((-0.1206385 * v + 0.5438787) * v + 0.5387726) * v + 0.0376010) * v : 1 - 16 * t * k;
      for (int c = 0; c < 4; c++)
          o[c] = p[0][c] * (c < 3 ? (float)v : 1);
    });
}

CIImage *
out_CISpotLight(CIFilter *f)
{
    IMAGE_OR_NIL(in, kCIInputImageKey);
    CIVector *from = vec(f, @"inputLightPosition"), *to = vec(f, @"inputLightPointsAt");
    double lx = from.X, ly = from.Y, lz = from.Z, dx = lx - to.X, dy = ly - to.Y, dz = lz - to.Z, l = sqrt(dx * dx + dy * dy + dz * dz);
    double narrow = 1 / num(f, @"inputConcentration"), bright = num(f, kCIInputBrightnessKey);
    if (!from || !to || l == 0)
        return nil;
    CIColor *color = [f valueForKey:kCIInputColorKey]; /* its components as they are, in whichever space */
    struct {
        double c[4];
    } light = {{color.red * bright, color.green * bright, color.blue * bright, color.alpha}};
    return ci_combine(@[ in ], in.extent, ^(double x, double y, const float *const *p, float *o) {
      double rx = lx - x, ry = ly - y, r = sqrt(rx * rx + ry * ry + lz * lz);
      double k = r > 0 ? pow(fmin(fmax((rx * dx + ry * dy + lz * dz) / (r * l), 0), 1), narrow) * lz / r : 0;
      for (int c = 0; c < 4; c++)
          o[c] = (float)(k * light.c[c]) * p[0][c];
    });
}
