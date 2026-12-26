/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* LAPACK routines that OpenBLAS's C sources lack or get wrong: machine constants (theirs are
   probed at run time into unguarded statics), LSAMEN (theirs always answers no), ?LARFP, which
   LAPACK dropped after 3.2.1 but Apple keeps, and ILAVER. Compiled once per integer size, with
   names.h giving the symbol names. */
#include <complex.h>
#include <float.h>
#include <math.h>
#include <stddef.h>

#ifdef LAPACK_ILP64
typedef long integer;
#else
typedef int integer;
#endif
typedef integer logical;

static char upper(char c)
{
    return c >= 'a' && c <= 'z' ? (char)(c - 'a' + 'A') : c;
}

logical lsame_(const char *a, const char *b)
{
    return upper(*a) == upper(*b);
}

logical lsamen_(const integer *n, const char *a, const char *b)
{
    for (integer i = 0; i < *n; ++i) {
        if (!a[i] || !b[i] || upper(a[i]) != upper(b[i])) return 0;
    }
    return 1;
}

void ilaver_(integer *major, integer *minor, integer *patch)
{
    *major = 3;
    *minor = 12;
    *patch = 0;
}

/* A work space size as a real, never rounded below itself. */
float sroundup_lwork_(const integer *lwork)
{
    float size = (float)*lwork;
    return (double)size < (double)*lwork ? nextafterf(size, INFINITY) : size;
}

double droundup_lwork_(const integer *lwork)
{
    double size = (double)*lwork;
    return size < 0x1p63 && (long)size < *lwork ? nextafter(size, INFINITY) : size;
}

/* ?LAMCH, and the ?LAMC1-5 it was once made of: IEEE arithmetic, rounding to nearest. */
#define MACHINE(real, t, EPS, DIG, MINEXP, MAXEXP, TINY, HUGEST)                                        \
    real t##lamch_(const char *which)                                                                  \
    {                                                                                                  \
        switch (upper(*which)) {                                                                       \
        case 'E': return EPS / 2;                                                                      \
        case 'S': case 'U': return TINY;                                                               \
        case 'B': return FLT_RADIX;                                                                    \
        case 'P': return EPS;                                                                          \
        case 'N': return DIG;                                                                          \
        case 'R': return 1;                                                                            \
        case 'M': return MINEXP;                                                                       \
        case 'L': return MAXEXP;                                                                       \
        case 'O': return HUGEST;                                                                       \
        default: return 0;                                                                             \
        }                                                                                              \
    }                                                                                                  \
    void t##lamc1_(integer *beta, integer *digits, logical *rounds, logical *ieee1)                    \
    {                                                                                                  \
        *beta = FLT_RADIX;                                                                             \
        *digits = DIG;                                                                                 \
        *rounds = 1;                                                                                   \
        *ieee1 = 1;                                                                                    \
    }                                                                                                  \
    void t##lamc2_(integer *beta, integer *digits, logical *rounds, real *eps, integer *emin,          \
                   real *rmin, integer *emax, real *rmax)                                              \
    {                                                                                                  \
        *beta = FLT_RADIX;                                                                             \
        *digits = DIG;                                                                                 \
        *rounds = 1;                                                                                   \
        *eps = EPS / 2;                                                                                \
        *emin = MINEXP;                                                                                \
        *rmin = TINY;                                                                                  \
        *emax = MAXEXP;                                                                                \
        *rmax = HUGEST;                                                                                \
    }                                                                                                  \
    real t##lamc3_(const real *a, const real *b)                                                       \
    {                                                                                                  \
        volatile real sum = *a + *b;                                                                   \
        return sum;                                                                                    \
    }                                                                                                  \
    /* How far start can be divided by base and stay a normal number. */                                \
    void t##lamc4_(integer *emin, const real *start, const integer *base)                              \
    {                                                                                                  \
        const real b = (real)*base;                                                                    \
        volatile real a = *start, next, back, sum;                                                     \
        *emin = 1;                                                                                     \
        for (;;) {                                                                                     \
            next = a / b;                                                                              \
            back = next * b;                                                                           \
            sum = 0;                                                                                   \
            for (integer i = 0; i < *base; ++i) sum += next;                                           \
            if (back != a || sum != a || next < TINY) return;                                            \
            a = next;                                                                                  \
            --*emin;                                                                                   \
        }                                                                                              \
    }                                                                                                  \
    /* The largest exponent and number, from the smallest exponent. */                                 \
    void t##lamc5_(const integer *beta, const integer *p, const integer *emin, const logical *ieee,    \
                   integer *emax, real *rmax)                                                          \
    {                                                                                                  \
        integer below = 1, bits = 1, above, span, y;                                                   \
        while (below * 2 <= -*emin) {                                                                  \
            below *= 2;                                                                                \
            ++bits;                                                                                    \
        }                                                                                              \
        if (below == -*emin) {                                                                         \
            above = below;                                                                             \
        } else {                                                                                       \
            above = below * 2;                                                                         \
            ++bits;                                                                                    \
        }                                                                                              \
        span = above + *emin > -below - *emin ? 2 * below : 2 * above;                                 \
        *emax = span + *emin - 1;                                                                      \
        if ((1 + bits + *p) % 2 == 1 && *beta == 2) --*emax;                                           \
        if (*ieee) --*emax;                                                                            \
        const real base = (real)*beta;                                                                 \
        real z = base - 1, sum = 0, before = 0;                                                        \
        for (y = 0; y < *p; ++y) {                                                                     \
            z /= base;                                                                                 \
            if (sum < 1) before = sum;                                                                 \
            sum += z;                                                                                  \
        }                                                                                              \
        if (sum >= 1) sum = before;                                                                    \
        for (y = 0; y < *emax; ++y) sum *= base;                                                       \
        *rmax = sum;                                                                                   \
    }

MACHINE(float, s, FLT_EPSILON, FLT_MANT_DIG, FLT_MIN_EXP, FLT_MAX_EXP, FLT_MIN, FLT_MAX)
MACHINE(double, d, DBL_EPSILON, DBL_MANT_DIG, DBL_MIN_EXP, DBL_MAX_EXP, DBL_MIN, DBL_MAX)

/* ?LARFP: an elementary reflector H = I - tau (1 v)' (1 v) with H' (alpha x) = (beta 0), like
   ?LARFG but with beta real and not negative. */
extern float snrm2_(const integer *, const void *, const integer *);
extern double dnrm2_(const integer *, const void *, const integer *);
extern float scnrm2_(const integer *, const void *, const integer *);
extern double dznrm2_(const integer *, const void *, const integer *);
extern void sscal_(const integer *, const float *, void *, const integer *);
extern void dscal_(const integer *, const double *, void *, const integer *);
extern void cscal_(const integer *, const float _Complex *, void *, const integer *);
extern void zscal_(const integer *, const double _Complex *, void *, const integer *);

#define REFLECTOR(name, real, scalar, norm, scale, TINY, EPS, RE, IM, HYPOT, CMPLX_)                   \
    void name(const integer *n, scalar *alpha, scalar *x, const integer *incx, scalar *tau)            \
    {                                                                                                  \
        if (*n <= 0) {                                                                                 \
            *tau = 0;                                                                                  \
            return;                                                                                    \
        }                                                                                              \
        const integer rest = *n - 1;                                                                   \
        real tail = norm(&rest, x, incx);                                                              \
        real re = RE(*alpha), im = IM(*alpha);                                                         \
        if (tail == 0) {                                                                               \
            if (im == 0 && re >= 0) {                                                                  \
                *tau = 0;                                                                              \
                return;                                                                                \
            }                                                                                          \
            /* x is zero: only alpha needs turning onto the non-negative axis. */                      \
            const real size = im == 0 ? -re : HYPOT(re, im);                                           \
            *tau = im == 0 ? (scalar)2 : CMPLX_(1 - re / size, -im / size);                            \
            for (integer i = 0; i < rest; ++i) x[i * *incx] = 0;                                       \
            *alpha = im == 0 ? -*alpha : (scalar)size;                                                 \
            return;                                                                                    \
        }                                                                                              \
        const real small = TINY / (EPS / 2);                                                           \
        real beta = copysign(HYPOT(HYPOT(re, im), tail), re);                                          \
        integer scaled = 0;                                                                            \
        if (fabs(beta) < small) {                                                                      \
            const real big = 1 / small;                                                                \
            const scalar factor = big;                                                                 \
            do {                                                                                       \
                ++scaled;                                                                              \
                scale(&rest, &factor, x, incx);                                                        \
                beta *= big;                                                                           \
                re *= big;                                                                             \
                im *= big;                                                                             \
            } while (fabs(beta) < small);                                                              \
            tail = norm(&rest, x, incx);                                                               \
            beta = copysign(HYPOT(HYPOT(re, im), tail), re);                                           \
        }                                                                                              \
        const real sum = re + beta;                                                                    \
        scalar pivot;                                                                                  \
        if (beta < 0) {                                                                                \
            beta = -beta;                                                                              \
            pivot = CMPLX_(sum, im);                                                                   \
            *tau = -pivot / beta;                                                                      \
        } else {                                                                                       \
            /* re - beta, without cancellation */                                                      \
            const real less = im * (im / sum) + tail * (tail / sum);                                   \
            *tau = CMPLX_(less / beta, -im / beta);                                                    \
            pivot = CMPLX_(-less, im);                                                                 \
        }                                                                                              \
        pivot = 1 / pivot;                                                                             \
        scale(&rest, &pivot, x, incx);                                                                 \
        for (integer i = 0; i < scaled; ++i) beta *= small;                                            \
        *alpha = beta;                                                                                 \
    }

#define SELF(x) (x)
#define NONE(x) 0
#define ONLY(re, im) (re)
#define PAIRF(re, im) CMPLXF(re, im)
#define PAIR(re, im) CMPLX(re, im)
REFLECTOR(slarfp_, float, float, snrm2_, sscal_, FLT_MIN, FLT_EPSILON, SELF, NONE, hypotf, ONLY)
REFLECTOR(dlarfp_, double, double, dnrm2_, dscal_, DBL_MIN, DBL_EPSILON, SELF, NONE, hypot, ONLY)
REFLECTOR(clarfp_, float, float _Complex, scnrm2_, cscal_, FLT_MIN, FLT_EPSILON, crealf, cimagf, hypotf, PAIRF)
REFLECTOR(zlarfp_, double, double _Complex, dznrm2_, zscal_, DBL_MIN, DBL_EPSILON, creal, cimag, hypot, PAIR)

/* ?laqz0 with ?hgeqz's arguments (names.py). */
#define QZ3(t)                                                                                         \
    extern void t##laqz0_(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, \
                          void *, void *, void *, void *, void *, void *, void *, void *, void *,      \
                          const integer *, void *);                                                    \
    void t##hgeqz3_(void *a, void *b, void *c, void *d, void *e, void *f, void *g, void *h, void *i,   \
                    void *j, void *k, void *l, void *m, void *n, void *o, void *p, void *q, void *r,   \
                    void *s, void *info)                                                               \
    {                                                                                                  \
        const integer rec = 0;                                                                         \
        t##laqz0_(a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, &rec, info);                \
    }
QZ3(s)
QZ3(d)
QZ3(c)
QZ3(z)

#ifndef LAPACK_ILP64
/* The CLAPACK interface's routines that differ from 3.12's or are gone (legacy.py has the rest). */
#define LEGACY(name, NAME)                                                                             \
    __asm(".globl _" name "\n.set _" name ", _" name "_\n.globl _" NAME "\n.set _" NAME ", _" name "_\n" \
          ".globl _" NAME "_\n.set _" NAME "_, _" name "_")

int old_ilaver(int *major, int *minor, int *patch) __asm("_ilaver_");
int old_ilaver(int *major, int *minor, int *patch)
{
    *major = 3;
    *minor = 2;
    *patch = 1;
    return 0;
}
LEGACY("ilaver", "ILAVER");

int old_smaxloc(const float *a, const int *n) __asm("_smaxloc_");
int old_smaxloc(const float *a, const int *n)
{
    int best = 1;
    for (int i = 2; i <= *n; ++i) {
        if (a[i - 1] > a[best - 1]) best = i;
    }
    return best;
}
LEGACY("smaxloc", "SMAXLOC");

/* ?LASQ5 has since gained the shift so far and the precision, to flush small taus; zeros turn
   that off. */
#define LASQ5(real, t)                                                                                 \
    extern void t##lasq5_(int *, int *, real *, int *, real *, real *, real *, real *, real *, real *, \
                          real *, real *, int *, real *);                                              \
    int old_##t##lasq5(int *i0, int *n0, real *z, int *pp, real *tau, real *dmin, real *dmin1,         \
                       real *dmin2, real *dn, real *dnm1, real *dnm2, int *ieee) __asm("_" #t "lasq5_"); \
    int old_##t##lasq5(int *i0, int *n0, real *z, int *pp, real *tau, real *dmin, real *dmin1,         \
                       real *dmin2, real *dn, real *dnm1, real *dnm2, int *ieee)                       \
    {                                                                                                  \
        real sigma = 0, eps = 0;                                                                       \
        t##lasq5_(i0, n0, z, pp, tau, &sigma, dmin, dmin1, dmin2, dn, dnm1, dnm2, ieee, &eps);         \
        return 0;                                                                                      \
    }
LASQ5(float, s)
LASQ5(double, d)
LEGACY("slasq5", "SLASQ5");
LEGACY("dlasq5", "DLASQ5");
#endif
