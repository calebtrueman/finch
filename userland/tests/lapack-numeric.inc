/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* LAPACK's drivers in one precision; lapack-test.c includes this once per type, with T (the
   type), R (its real type), CPLX, F(name) (the routine's name in this precision), LETTER,
   DIGITS (how many printed) and TOL set. Printed: INFO, invariants (real eigenvalues, singular
   values, solutions) and whether residuals are small; never signs or phases LAPACK leaves open. */
#define CAT_(a, b) a##b
#define CAT(a, b) CAT_(a, b)
#define M(name) CAT(LETTER_, name)
#if CPLX
#define RW , rw
#define TR "C"
#define MAKE(re, im) ((T)((re) + (im) * _Complex_I))
#define CJ(x) conj(x)
#else
#define RW
#define TR "T"
#define MAKE(re, im) ((T)(re))
#define CJ(x) (x)
#endif

static void M(show)(const char *what, const R *v, int n)
{
    R big = 0;
    for (int i = 0; i < n; ++i) big = fmax(big, fabs(v[i]));
    printf("  %s:", what);
    for (int i = 0; i < n && i < 12; ++i) printf(" %.*g", DIGITS, fabs(v[i]) < big * TOL ? 0.0 : (double)v[i]);
    printf("\n");
}

static void M(fill)(T *a, int count, unsigned seed)
{
    for (int i = 0; i < count; ++i) {
        double re = noise(&seed), im = noise(&seed);
        (void)im;
        a[i] = MAKE(re, im);
    }
}

/* |op(A) X - B| / (|A| |X|), as ok or bad */
static const char *M(residual)(const T *a, int m, int n, const T *x, int k, const T *b)
{
    double worst = 0, size = 0;
    for (int j = 0; j < k; ++j)
        for (int i = 0; i < m; ++i) {
            double _Complex sum = -(double _Complex)b[i + j * m];
            for (int l = 0; l < n; ++l) {
                sum += (double _Complex)a[i + l * m] * (double _Complex)x[l + j * n];
                size = fmax(size, cabs((double _Complex)a[i + l * m]) * cabs((double _Complex)x[l + j * n]));
            }
            worst = fmax(worst, cabs(sum));
        }
    return worst <= size * n * TOL ? "ok" : "bad";
}

/* C = op(A) B, all n x n */
static void M(times)(const T *a, int adjoint, const T *b, T *c, int n)
{
    for (int j = 0; j < n; ++j)
        for (int i = 0; i < n; ++i) {
            double _Complex sum = 0;
            for (int l = 0; l < n; ++l)
                sum += (double _Complex)(adjoint ? CJ(a[l + i * n]) : a[i + l * n]) * (double _Complex)b[l + j * n];
#if CPLX
            c[i + j * n] = (T)sum;
#else
            c[i + j * n] = (T)creal(sum);
#endif
        }
}

static const char *M(unitary)(const T *q, int n)
{
    T *p = calloc((size_t)n * n, sizeof(T));
    M(times)(q, 1, q, p, n);
    double worst = 0;
    for (int i = 0; i < n * n; ++i) worst = fmax(worst, cabs((double _Complex)p[i] - (i % (n + 1) == 0)));
    free(p);
    return worst < n * TOL ? "ok" : "bad";
}

static void M(eigen)(void)
{
    enum { BIG = 160 };
    __LAPACK_int info, lw = BIG * BIG * 6;
    T *work = calloc(lw, sizeof(T));
    R *rw = calloc(BIG * 10, sizeof(R));
    printf("== %s eigenvalues\n", STR(LETTER));
    /* Nonsymmetric and generalized eigenvalues, small and large enough for the multishift code;
       printed by magnitude. macOS's ?gges3 and ?ggev3 crash from order 75 on, so finch-lapack-qz-test
       has those sizes, for Finch alone. */
#ifdef LAPACK_QZ
    static const int sizes[] = {75, 90, 130, BIG};
#else
    static const int sizes[] = {7, 30, 60, 74};
#endif
    for (int z = 0; z < 4; ++z) {
        __LAPACK_int m = sizes[z], sdim;
        size_t area = (size_t)m * m;
        T *g = calloc(area, sizeof(T)), *g0 = calloc(area, sizeof(T)), *e = calloc(area, sizeof(T)), *e0 = calloc(area, sizeof(T));
        T *q = calloc(area, sizeof(T)), *v = calloc(area, sizeof(T)), *t1 = calloc(area, sizeof(T)), *t2 = calloc(area, sizeof(T));
        R mag[BIG];
        M(fill)(g0, (int)area, 10 + z);
        M(fill)(e0, (int)area, 20 + z);
        for (int i = 0; i < m; ++i) e0[i * (m + 1)] += 20;
        memcpy(g, g0, area * sizeof(T));
#if CPLX
        T ev[BIG], beta[BIG];
        F(gees)("V", "N", NULL, &m, g, &m, &sdim, ev, q, &m, work, &lw, rw, NULL, &info);
        for (int i = 0; i < m; ++i) mag[i] = cabs(ev[i]);
#else
        R er[BIG], ei[BIG], beta[BIG];
        F(gees)("V", "N", NULL, &m, g, &m, &sdim, er, ei, q, &m, work, &lw, NULL, &info);
        for (int i = 0; i < m; ++i) mag[i] = hypot(er[i], ei[i]);
#endif
        qsort(mag, m, sizeof(R), CAT(LETTER, _down));
        M(times)(q, 0, g, t1, m);
        M(times)(g0, 0, q, t2, m);
        double worst = 0;
        for (size_t i = 0; i < area; ++i) worst = fmax(worst, cabs((double _Complex)t1[i] - (double _Complex)t2[i]));
        printf("gees %d: %d %s %s\n", (int)m, (int)info, M(unitary)(q, m), worst < 10 * m * TOL ? "ok" : "bad");
        M(show)("|w|", mag, m);

        for (int blocked = 0; blocked < 2; ++blocked) {
            memcpy(g, g0, area * sizeof(T));
            memcpy(e, e0, area * sizeof(T));
#if CPLX
            (blocked ? F(gges3) : F(gges))("V", "V", "N", NULL, &m, g, &m, e, &m, &sdim, ev, beta, q, &m, v, &m, work, &lw, rw, NULL, &info);
            for (int i = 0; i < m; ++i) mag[i] = cabs(ev[i] / beta[i]);
#else
            (blocked ? F(gges3) : F(gges))("V", "V", "N", NULL, &m, g, &m, e, &m, &sdim, er, ei, beta, q, &m, v, &m, work, &lw, NULL, &info);
            for (int i = 0; i < m; ++i) mag[i] = hypot(er[i], ei[i]) / beta[i];
#endif
            qsort(mag, m, sizeof(R), CAT(LETTER, _down));
            M(times)(q, 0, g, t1, m);
            M(times)(g0, 0, v, t2, m);
            worst = 0;
            for (size_t i = 0; i < area; ++i) worst = fmax(worst, cabs((double _Complex)t1[i] - (double _Complex)t2[i]));
            printf("%s %d: %d %s %s %s\n", blocked ? "gges3" : "gges", (int)m, (int)info, M(unitary)(q, m), M(unitary)(v, m), worst < 10 * m * TOL ? "ok" : "bad");
            M(show)("|w|", mag, m);
        }
        memcpy(g, g0, area * sizeof(T));
        memcpy(e, e0, area * sizeof(T));
#if CPLX
        F(ggev3)("N", "V", &m, g, &m, e, &m, ev, beta, q, &m, v, &m, work, &lw, rw, &info);
        for (int i = 0; i < m; ++i) mag[i] = cabs(ev[i] / beta[i]);
#else
        F(ggev3)("N", "V", &m, g, &m, e, &m, er, ei, beta, q, &m, v, &m, work, &lw, &info);
        for (int i = 0; i < m; ++i) mag[i] = hypot(er[i], ei[i]) / beta[i];
#endif
        qsort(mag, m, sizeof(R), CAT(LETTER, _down));
        printf("ggev3 %d: %d\n", (int)m, (int)info);
        M(show)("|w|", mag, m);
        free(g); free(g0); free(e); free(e0); free(q); free(v); free(t1); free(t2);
    }
    free(work);
    free(rw);
}

static void M(numeric)(void)
{
    enum { N = 7, K = 2, BIG = 160 };
    __LAPACK_int n = N, k = K, info, ip[BIG], iw[BIG * 20], lw = BIG * BIG * 6, rank, one = 1;
    T *work = calloc(lw, sizeof(T)), a[N * N], a0[N * N], b[N * K], b0[N * K], h[N * N], x[N * K];
    R *rw = calloc(BIG * BIG * 10, sizeof(R)), w[BIG], s[BIG], rcond, anorm;
    printf("== %s\n", STR(LETTER));

    M(fill)(a0, N * N, 1);
    M(fill)(b0, N * K, 2);
    for (int i = 0; i < N; ++i)
        for (int j = 0; j < N; ++j) h[i + j * N] = a0[i + j * N] + CJ(a0[j + i * N]);

#define RESET(m) memcpy(a, m, sizeof a); memcpy(b, b0, sizeof b)
    RESET(a0);
    F(gesv)(&n, &k, a, &n, ip, b, &n, &info);
    printf("gesv %d %s pivots", (int)info, M(residual)(a0, N, N, b, K, b0));
    for (int i = 0; i < N; ++i) printf(" %d", (int)ip[i]);
    printf("\n");
    for (int i = 0; i < N; ++i) w[i] = creal((double _Complex)b[i]);
    M(show)("x", w, N);
    anorm = F(lange)("1", &n, &n, a0, &n, rw);
    M(show)("norm", &anorm, 1);
#if CPLX
    F(gecon)("1", &n, a, &n, &anorm, &rcond, work, rw, &info);
#else
    F(gecon)("1", &n, a, &n, &anorm, &rcond, work, iw, &info);
#endif
    M(show)("rcond", &rcond, 1);
    F(getri)(&n, a, &n, ip, work, &lw, &info);
    M(times)(a0, 0, a, work, N);
    double off = 0;
    for (int i = 0; i < N * N; ++i) off = fmax(off, cabs((double _Complex)work[i] - (i % (N + 1) == 0)));
    printf("getri %d %s\n", (int)info, off < 1000 * TOL ? "ok" : "bad");

    RESET(h);
    for (int i = 0; i < N; ++i) a[i * (N + 1)] += 10;
    T p[N * N];
    memcpy(p, a, sizeof p);
    F(posv)("L", &n, &k, a, &n, b, &n, &info);
    printf("posv %d %s\n", (int)info, M(residual)(p, N, N, b, K, b0));
    RESET(h);
    F(posv)("U", &n, &k, a, &n, b, &n, &info);
    printf("posv indefinite %d\n", (int)info);
    RESET(h);
#if CPLX
    F(hesv)("U", &n, &k, a, &n, ip, b, &n, work, &lw, &info);
#else
    F(sysv)("U", &n, &k, a, &n, ip, b, &n, work, &lw, &info);
#endif
    printf("sysv %d %s\n", (int)info, M(residual)(h, N, N, b, K, b0));

    __LAPACK_int tall = N, few = 4;
    RESET(a0);
    F(gels)("N", &tall, &few, &k, a, &n, b, &n, work, &lw, &info);
    for (int i = 0; i < 4; ++i) w[i] = creal((double _Complex)b[i]);
    printf("gels %d\n", (int)info);
    M(show)("x", w, 4);
    RESET(a0);
    memcpy(a + N, a, N * sizeof(T));  /* rank 6 */
    rcond = (R)1e-4;
#if CPLX
    F(gelsd)(&n, &n, &k, a, &n, b, &n, s, &rcond, &rank, work, &lw, rw, iw, &info);
#else
    F(gelsd)(&n, &n, &k, a, &n, b, &n, s, &rcond, &rank, work, &lw, iw, &info);
#endif
    printf("gelsd %d rank %d\n", (int)info, (int)rank);
    M(show)("s", s, N);
    for (int i = 0; i < N; ++i) w[i] = creal((double _Complex)b[i]);
    M(show)("x", w, N);

    RESET(h);
#if CPLX
    F(heev)("V", "U", &n, a, &n, w, work, &lw, rw, &info);
#else
    F(syev)("V", "U", &n, a, &n, w, work, &lw, &info);
#endif
    printf("syev %d %s\n", (int)info, M(unitary)(a, N));
    M(show)("w", w, N);
    __LAPACK_int liw = BIG * 20, found, isuppz[2 * N];
    R lo = -1, hi = 2, abstol = 0;
    RESET(h);
#if CPLX
    __LAPACK_int lrw = BIG * BIG * 10;
    F(heevr)("V", "V", "L", &n, a, &n, &lo, &hi, &one, &one, &abstol, &found, w, p, &n, isuppz, work, &lw, rw, &lrw, iw, &liw, &info);
#else
    F(syevr)("V", "V", "L", &n, a, &n, &lo, &hi, &one, &one, &abstol, &found, w, p, &n, isuppz, work, &lw, iw, &liw, &info);
#endif
    printf("syevr %d found %d\n", (int)info, (int)found);
    M(show)("w", w, (int)found);

    T u[N * N], vt[N * N];
    RESET(a0);
    F(gesvd)("A", "A", &n, &n, a, &n, s, u, &n, vt, &n, work, &lw RW, &info);
    printf("gesvd %d %s %s\n", (int)info, M(unitary)(u, N), M(unitary)(vt, N));
    M(show)("s", s, N);
    RESET(a0);
    F(gesdd)("S", &n, &n, a, &n, s, u, &n, vt, &n, work, &lw RW, iw, &info);
    printf("gesdd %d %s %s\n", (int)info, M(unitary)(u, N), M(unitary)(vt, N));
    M(show)("s", s, N);

    /* Band and tridiagonal */
    T dl[N], d[N], du[N], tri[N * N] = {0};
    M(fill)(dl, N, 31); M(fill)(d, N, 32); M(fill)(du, N, 33);
    for (int i = 0; i < N; ++i) {
        d[i] += 3;
        tri[i * (N + 1)] = d[i];
        if (i + 1 < N) { tri[i + 1 + i * N] = dl[i]; tri[i + (i + 1) * N] = du[i]; }
    }
    T band[4 * N];
    __LAPACK_int ldb = 4;
    memset(band, 0, sizeof band);
    for (int j = 0; j < N; ++j)
        for (int i = j ? j - 1 : 0; i < N && i <= j + 1; ++i) band[2 + i - j + j * 4] = tri[i + j * N];
    memcpy(b, b0, sizeof b);
    F(gtsv)(&n, &k, dl, d, du, b, &n, &info);
    printf("gtsv %d %s\n", (int)info, M(residual)(tri, N, N, b, K, b0));
    memcpy(b, b0, sizeof b);
    F(gbsv)(&n, &one, &one, &k, band, &ldb, ip, b, &n, &info);
    printf("gbsv %d %s\n", (int)info, M(residual)(tri, N, N, b, K, b0));

    /* Singular matrix, workspace queries (not ?geqrf's and ?gelqf's: macOS asks for its own kernels'), and the reflector with a non-negative result */
    memset(a, 0, sizeof a);
    memcpy(b, b0, sizeof b);
    F(gesv)(&n, &k, a, &n, ip, b, &n, &info);
    printf("singular %d\n", (int)info);
    for (int q = 0; q < 6; ++q) {
        __LAPACK_int m = 300, ask = -1;
        const char *name = "";
        work[0] = 0;
        switch (q) {
        case 0: name = "geqlf"; F(geqlf)(&m, &m, a, &m, work, work, &ask, &info); break;
        case 1: name = "gerqf"; F(gerqf)(&m, &m, a, &m, work, work, &ask, &info); break;
        case 2: name = "getri"; F(getri)(&m, a, &m, ip, work, &ask, &info); break;
        case 3: name = "gebrd"; F(gebrd)(&m, &m, a, &m, rw, rw, work, work, work, &ask, &info); break;
        case 4: name = "gehrd"; F(gehrd)(&m, &one, &m, a, &m, work, work, &ask, &info); break;
        case 5: name = "gels"; F(gels)("N", &m, &m, &m, a, &m, b, &m, work, &ask, &info); break;
        }
        printf("%s wants %g (%d)\n", name, creal((double _Complex)work[0]), (int)info);
    }
    static const double heads[][2] = {{3, 0}, {-3, 0}, {2, -1}, {0, 0}, {-1e-39, 0}};
    for (int c = 0; c < 10; ++c) {
        T alpha = MAKE(heads[c % 5][0], heads[c % 5][1]), tail[3], tau = 0;
        __LAPACK_int len = 4;
        for (int i = 0; i < 3; ++i) tail[i] = c < 5 ? (T)(i + 1) : 0;
        F(larfp)(&len, &alpha, tail, &one, &tau);
        printf("larfp %.*g%+.*gi tau %.*g%+.*gi x %.*g\n", DIGITS, creal((double _Complex)alpha), DIGITS, cimag((double _Complex)alpha),
               DIGITS, creal((double _Complex)tau), DIGITS, cimag((double _Complex)tau), DIGITS, creal((double _Complex)tail[0]));
    }
    free(work);
    free(rw);
}
#undef CAT_
#undef CAT
#undef M
#undef RW
#undef TR
#undef MAKE
#undef CJ
#undef RESET
