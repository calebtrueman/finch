/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * LAPACK, run on Apple's Accelerate and Finch's and compared (tools/host-tests.sh): the main
 * drivers in all four types (lapack-numeric.inc), the tuning tables and machine constants, the
 * CLAPACK interface, and every routine that reports INFO, in both integer sizes, called with
 * invalid and with empty arguments (lapack-args.py's table), its error message included.
 */
#define ACCELERATE_NEW_LAPACK 1
#include <Accelerate/Accelerate.h>
#include <complex.h>
#include <dlfcn.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include "lapack-args.c"

#define STR_(x) #x
#define STR(x) STR_(x)

static double noise(unsigned *seed)
{
    *seed = *seed * 1664525u + 1013904223u;
    return (double)(*seed >> 8) / (1 << 23) - 1;
}
#define DOWN(name, R) \
    static int name(const void *a, const void *b) { R x = *(const R *)a, y = *(const R *)b; return x < y ? 1 : x > y ? -1 : 0; }
DOWN(s_down, float)
DOWN(d_down, double)
DOWN(c_down, float)
DOWN(z_down, double)

#define LETTER s
#define LETTER_ s_
#define T float
#define R float
#define CPLX 0
#define F(name) s##name##_
#define DIGITS 3
#define TOL 2e-5
#include "lapack-numeric.inc"
#undef LETTER
#undef LETTER_
#undef T
#undef F
#undef CPLX
#define LETTER c
#define LETTER_ c_
#define T float _Complex
#define CPLX 1
#define F(name) c##name##_
#include "lapack-numeric.inc"
#undef LETTER
#undef LETTER_
#undef T
#undef F
#undef CPLX
#undef R
#undef DIGITS
#undef TOL
#define LETTER d
#define LETTER_ d_
#define T double
#define R double
#define CPLX 0
#define F(name) d##name##_
#define DIGITS 9
#define TOL 1e-12
#include "lapack-numeric.inc"
#undef LETTER
#undef LETTER_
#undef T
#undef F
#undef CPLX
#define LETTER z
#define LETTER_ z_
#define T double _Complex
#define CPLX 1
#define F(name) z##name##_
#include "lapack-numeric.inc"

static void tuning(void)
{
    static const char *names[] = {"GETRF", "GETRI", "POTRF", "GEQRF", "GELQF", "GERQF", "GEHRD", "GEBRD", "SYTRF", "SYTRD", "HETRF",
        "HETRD", "SYGST", "HEGST", "ORGQR", "ORMQR", "UNGQR", "UNMQR", "GBTRF", "PBTRF", "TRTRI", "TREVC", "LAUUM", "STEBZ", "GGHRD",
        "HSEQR", "LAQZ0", "GELST", "GEQRT", "TPQRT", "SYTRF_RK", "SYTRF_ROOK", "SYTRF_AA", "TRSYL", "XXXXX", "dgetrf"};
    printf("== tuning\n");
    for (unsigned i = 0; i < sizeof names / sizeof *names; ++i)
        for (const char *t = "SDCZ"; *t; ++t) {
            char name[20];
            snprintf(name, sizeof name, "%c%s", *t, names[i]);
            printf("%s:", name);
            for (__LAPACK_int spec = 0; spec <= 18; ++spec) {
                __LAPACK_int n1 = 700, n2 = 1, n3 = 700, n4 = 100;
                printf(" %d", (int)ilaenv_(&spec, name, "SVV", &n1, &n2, &n3, &n4));
            }
            for (__LAPACK_int spec = 1; spec <= 5; ++spec) {
                __LAPACK_int n1 = 700, n2 = 32, n3 = 8, n4 = 4;
                snprintf(name, sizeof name, "%c%s", *t, "SYTRD_2STAGE");
                printf(" %d", (int)ilaenv2stage_(&spec, name, "N", &n1, &n2, &n3, &n4));
            }
            printf("\n");
        }
    for (const char *c = "ESBPNRMULOespx"; *c; ++c) {
        char which[2] = {*c, 0};
        float f = slamch_(which);
        double d = dlamch_(which);
        printf("lamch %c %a %a\n", *c, *c == 'x' ? 0 : f, *c == 'x' ? 0 : d);
    }
    int major, minor, patch;
    ilaver_(&major, &minor, &patch);
    printf("ilaver %d.%d.%d\n", major, minor, patch);
    int three = 3;
    printf("lsamen %d %d\n", lsamen_(&three, "abcd", "ABCX"), lsamen_(&three, "abd", "abc") );
    for (int i = 110; i < 114; ++i) {
        char r = '-';
        chla_transtype_(&r, 1, &i);
        printf("transtype %d %c\n", i, r);
    }
    printf("%d %d %d %d\n", ilatrans_("C"), ilauplo_("l"), iladiag_("U"), ilaprec_("E"));
}

/* clapack.h's interface: subroutines return 0, real functions return double. */
extern int L_dgesv(int *, int *, double *, int *, int *, double *, int *, int *) __asm("_dgesv_");
extern int L_DGESV(int *, int *, double *, int *, int *, double *, int *, int *) __asm("_DGESV");
extern double L_slange(const char *, int *, int *, float *, int *, float *) __asm("_slange_");
extern double L_slamch(const char *) __asm("_slamch");
extern int L_ilaver(int *, int *, int *) __asm("_ilaver_");
extern int L_smaxloc(float *, int *) __asm("_smaxloc_");
extern int L_dlasq5(int *, int *, double *, int *, double *, double *, double *, double *, double *, double *, double *, int *) __asm("_dlasq5_");
extern int L_slamc5(int *, int *, int *, int *, int *, float *) __asm("_slamc5_");
extern int L_slamc1(int *, int *, int *, int *) __asm("_slamc1_");
extern int L_slamc4(int *, float *, int *) __asm("_slamc4_");
extern void L_cladiv(float _Complex *, float _Complex *, float _Complex *) __asm("_cladiv_");

static void legacy(void)
{
    printf("== legacy\n");
    int n = 2, k = 1, ip[2], info = 9, a_ = 0, b_ = 0, c_ = 0, d_ = 0;
    double a[] = {4, 1, 2, 3}, b[] = {1, 2};
    int r = L_dgesv(&n, &k, a, &n, ip, b, &n, &info);
    printf("dgesv %d %d %.12g %.12g\n", r, info, b[0], b[1]);
    n = -1;
    r = L_DGESV(&n, &k, a, &n, ip, b, &n, &info);
    printf("DGESV %d %d\n", r, info);
    n = 2;
    float f[] = {1.1f, -7, 3, 9};
    printf("slange %.15g slamch %.15g\n", L_slange("M", &n, &n, f, &n, NULL), L_slamch("P"));
    L_ilaver(&a_, &b_, &c_);
    printf("ilaver %d.%d.%d\n", a_, b_, c_);
    n = 4;
    printf("smaxloc %d\n", L_smaxloc(f, &n));
    float z = 0, eps = 1;
    int beta = 2, p = 24, emin = -125, ieee = 1;
    L_slamc5(&beta, &p, &emin, &ieee, &a_, &z);
    printf("slamc5 %d %a\n", a_, z);
    L_slamc1(&a_, &b_, &c_, &d_);
    printf("slamc1 %d %d %d %d\n", a_, b_, c_, d_);
    L_slamc4(&a_, &eps, &beta);
    printf("slamc4 %d\n", a_);
    float _Complex q, x = 1 + 2 * _Complex_I, y = 3 - _Complex_I;
    L_cladiv(&q, &x, &y);
    printf("cladiv %g %g\n", crealf(q), cimagf(q));
    double qd[4 * 6 + 1], tau = 0.01, o[6];
    for (int i = 0; i < 25; ++i) qd[i] = 1 + i * 0.125;
    int i0 = 1, n0 = 6, pp = 0;
    L_dlasq5(&i0, &n0, qd, &pp, &tau, o, o + 1, o + 2, o + 3, o + 4, o + 5, &ieee);
    printf("dlasq5");
    for (int i = 0; i < 6; ++i) printf(" %.10g", o[i]);
    printf("\n");
}

/* Every routine with INFO: what it says of bad, empty and tiny arguments. (macOS's ?potrf leave the
   type out of the name in their message; Finch's say DPOTRF, so the name's first letter is masked
   there.) */
static void arguments(void)
{
    static const char *const letters[] = {"?", "N", "V", "U", "A", "S", "L", "E"};
    static const long numbers[] = {-1, 0, 1};
    enum { SPACE = 1 << 14 };
    printf("== arguments\n");
    for (size_t r = 0; r < sizeof routines / sizeof *routines; ++r) {
        const struct routine *t = &routines[r];
        for (int wide = 0; wide < 2; ++wide) {
            int out[2];
            pipe(out);
            fflush(stdout);
            pid_t child = fork();
            if (child == 0) {
                alarm(5);
                close(out[0]);
                dup2(out[1], 1);
                dup2(out[1], 2);
                setvbuf(stdout, NULL, _IOFBF, 1 << 16);
                char *space = malloc((size_t)MAX_ARGS * SPACE);
                for (unsigned c = 0; c < sizeof letters / sizeof *letters; ++c)
                    for (unsigned i = 0; i < 3; ++i) {
                        void *v[MAX_ARGS] = {0};
                        long number = numbers[i], info = wide ? 77 : 0x4d0000004dl;
                        int count = (int)strlen(t->kinds);
                        memset(space, 0, (size_t)MAX_ARGS * SPACE);
                        for (int p = 0; p < count; ++p)
                            switch (t->kinds[p]) {
                            case 'c': v[p] = (void *)letters[c]; break;
                            case 'i': v[p] = &number; break;
                            case 'o': v[p] = &info; break;
                            case 'f': v[p] = NULL; break;
                            default: v[p] = space + (size_t)p * SPACE;
                            }
                        typedef void (*Call)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *,
                            void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *,
                            void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *);
                        _Static_assert(MAX_ARGS == 35, "one argument each");
                        ((Call)(wide ? t->wide : t->narrow))(v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9], v[10], v[11],
                            v[12], v[13], v[14], v[15], v[16], v[17], v[18], v[19], v[20], v[21], v[22], v[23], v[24], v[25], v[26],
                            v[27], v[28], v[29], v[30], v[31], v[32], v[33], v[34]);
                        fflush(stderr);
                        printf("%s%ld", c + i ? " " : "", wide ? info : (long)(int)info);
                        fflush(stdout);
                    }
                _exit(0);
            }
            close(out[1]);
            printf("%s%s ", t->name, wide ? " (64)" : "");
            char buffer[8192];
            ssize_t got;
            size_t kept = 0;
            while (kept < sizeof buffer - 1 && (got = read(out[0], buffer + kept, sizeof buffer - 1 - kept)) > 0) kept += (size_t)got;
            buffer[kept] = 0;
            for (char *at = buffer; (at = strstr(at, "POTRF, ")); ++at) {
                if (at > buffer) at[-1] = ' ';
            }
            fputs(buffer, stdout);
            close(out[0]);
            int status = 0;
            waitpid(child, &status, 0);
            if (WIFSIGNALED(status)) printf(" died");
            printf("\n");
        }
    }
}

int main(int argc, char **argv)
{
#ifdef LAPACK_QZ
    s_eigen();
    d_eigen();
    c_eigen();
    z_eigen();
    return 0;
#endif
    Dl_info where;
    void *symbol = dlsym(RTLD_DEFAULT, "dgesv$NEWLAPACK");
    printf("LAPACK: %s\n", symbol && dladdr(symbol, &where) ? where.dli_fname : "?");
    const char *only = argc > 1 ? argv[1] : "";
    if (!*only || !strcmp(only, "numeric")) {
        s_numeric();
        d_numeric();
        c_numeric();
        z_numeric();
    }
    if (!*only || !strcmp(only, "eigen")) {
        s_eigen();
        d_eigen();
        c_eigen();
        z_eigen();
    }
    if (!*only || !strcmp(only, "tuning")) tuning();
    if (!*only || !strcmp(only, "legacy")) legacy();
    if (!*only || !strcmp(only, "arguments")) arguments();
    return 0;
}
