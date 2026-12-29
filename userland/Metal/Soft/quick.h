// SPDX-License-Identifier: MIT OR Apache-2.0
// Functions of a wave's threads at once: right to a double's last bits but a few, so nearly always the float next to the true value, as libm's
// are. Each is for the numbers its test lets through; when any thread has another, all go the way of libm.
#pragma once
#include <math.h>
#include <stdint.h>
#include <string.h>

namespace quick {

inline double bits(int64_t x) { double d; memcpy(&d, &x, 8); return d; }

inline bool angle(float a) { return fabsf(a) < 1e6f; }
// The sine a quarter of a turn's multiple away.
inline float
turned(float a, int64_t quarters)
{
    const double x = a, n = rint(x * 0x1.45f306dc9c883p-1);
    const double r = fma(-n, 0x1.1a62633145c07p-54, fma(-n, 0x1.921fb54442d18p+0, x)), z = r * r;
    const int64_t q = (int64_t)n + quarters;
    const double s = r + r * z * (-1 / 6. + z * (1 / 120. + z * (-1 / 5040. + z * (1 / 362880. + z * (-1 / 39916800. + z / 6227020800.)))));
    const double c = 1 + z * (-1 / 2. + z * (1 / 24. + z * (-1 / 720. + z * (1 / 40320. + z * (-1 / 3628800. + z * (1 / 479001600. - z / 87178291200.))))));
    const double v = q & 1 ? c : s;
    return (float)(q & 2 ? -v : v);
}
inline float sine(float a) { const float s = turned(a, 0); return a == 0 ? a : s; }
inline float cosine(float a) { return turned(a, 1); }

inline double
log2Of(float a)                      // above 0, with all its digits
{
    int32_t i;
    memcpy(&i, &a, 4);
    const int32_t e = (i - 0x3f3504f3) >> 23, m = i - (int32_t)((uint32_t)e << 23);      // (from the root of a half to that of two)
    float f;
    memcpy(&f, &m, 4);
    const double x = ((double)f - 1) / ((double)f + 1), z = x * x;
    return e + 0x1.71547652b82fep+1 * x * (1 + z * (1 / 3. + z * (1 / 5. + z * (1 / 7. + z * (1 / 9. + z * (1 / 11. + z * (1 / 13. + z / 15.)))))));
}
inline double
exp2Of(double t)                     // between -1000 and 1000
{
    const double n = rint(t), r = (t - n) * 0x1.62e42fefa39efp-1;
    const double p = 1 + r * (1 + r * (1 / 2. + r * (1 / 6. + r * (1 / 24. + r * (1 / 120. + r * (1 / 720. + r * (1 / 5040. + r * (1 / 40320. + r * (1 / 362880. + r / 3628800.)))))))));
    return p * bits(((int64_t)n + 1023) << 52);
}
inline bool positive(float a) { return (a >= 0x1p-126f) && (a < INFINITY); }
inline bool small(float a) { return fabsf(a) < 80; }            // (e to that has all its digits)
inline float log2f(float a) { return (float)log2Of(a); }
inline float logf(float a) { return (float)(log2Of(a) * 0x1.62e42fefa39efp-1); }
inline float exp2f(float a) { return (float)exp2Of(a); }
inline float expf(float a) { return (float)exp2Of(a * 0x1.71547652b82fep+0); }
inline bool power(float a, float b) { return positive(a) && (fabs(b * log2Of(a)) < 125); }
inline float powf(float a, float b) { return (float)exp2Of(b * log2Of(a)); }

}
