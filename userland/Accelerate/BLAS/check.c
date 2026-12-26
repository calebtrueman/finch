/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Argument checks of the BLAS. The wrappers gen-abi.py writes call finch_blas_bad before the
 * routine, with what each argument is and its value; it reports a bad one as macOS does: to the
 * program's handler (SetBLASParamErrorProc, one per interface), after which the call returns, or
 * else on stderr, and the program exits.
 */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "check.h"

enum { ColMajor = 102, RowMajor = 101, NoTrans = 111, Trans = 112, ConjTrans = 113, Left = 141 };
enum { MAX_ARGS = 16 };

void finch_xerbla_(const char *name, const long *info); /* blas.c */

typedef void (*Handler)(const char *function, const char *parameter, const void *position, const void *value);
static Handler handlers[3];

void finch_blas_set_handler(int interface, void *handler) { handlers[interface] = (Handler)handler; }

/* Call the handler, whose integers are the interface's, or exit. */
static void report(int interface, const char *function, const char *parameter, long position, const long *value)
{
    Handler handler = handlers[interface];
    if (!handler) {
        if (value)
            fprintf(stderr, "BLAS error: Parameter %s passed to %s was %ld, which is invalid.\n", parameter, function, *value);
        else
            fprintf(stderr, " BLAS error: Parameter number %ld passed to %s had an invalid value\n", position, function);
        exit(-1);
    }
    if (interface == FINCH_BLAS_ILP64) {
        handler(function, parameter, &position, value);
    } else {
        int narrow_position = (int)position, narrow_value = value ? (int)*value : 0;
        handler(function, parameter, &narrow_position, value ? &narrow_value : NULL);
    }
}

static long at_least_1(long n) { return n > 1 ? n : 1; }

/* The smallest leading dimension of matrix `which` (0 for A). The sizes are m, n, k in the order
   the routine takes them. */
static long least_ld(int family, int which, int row, int transa, int transb, int left, const long *size)
{
    switch (family) {
    case F_GEADD:
        return at_least_1(size[(which == 0 ? transa != NoTrans : which == 1 ? transb != NoTrans : 0) != row]);
    case F_GEMM: /* m, n, k */
        if (which == 0)
            return at_least_1((transa != NoTrans) != row ? size[2] : size[0]);
        if (which == 1)
            return at_least_1((transb != NoTrans) != row ? size[1] : size[2]);
        return at_least_1(size[row]);
    case F_GBMV: /* m, n, kl, ku */
        return size[2] + size[3] + 1;
    case F_GEMV:
    case F_GER:
        return at_least_1(size[row]);
    case F_BAND: /* n, k */
        return size[1] + 1;
    case F_SIDED: /* m, n: symm, hemm, trmm, trsm */
        return at_least_1(which == 0 ? size[!left] : size[row]);
    case F_SYRK: /* n, k */
    case F_HERK:
    case F_SYR2K:
    case F_HER2K: {
        int last = which == (family == F_SYR2K || family == F_HER2K ? 2 : 1);
        return at_least_1(last || (transa == NoTrans) != row ? size[0] : size[1]);
    }
    default: /* n */
        return at_least_1(size[0]);
    }
}

/* Is the argument at i, of the given kind, acceptable to every routine that takes one? */
static int valid(char kind, long value)
{
    switch (kind) {
    case 'O': return value == RowMajor || value == ColMajor;
    case 'T': return value >= NoTrans && value <= ConjTrans;
    case 'U': return value == 121 || value == 122;
    case 'D': return value == 131 || value == 132;
    case 'S': return value == 141 || value == 142;
    case 'i': return value >= 0;
    case 'c': return value != 0;
    default: return 1;
    }
}

/* What level 3 prints first, handler or not. */
static void explain(char kind, const char *parameter, long value, long least)
{
    char name[16];
    size_t n = 0;
    for (; parameter[n] && n < sizeof name - 1; ++n)
        name[n] = (char)(parameter[n] >= 'a' ? parameter[n] - 0x20 : parameter[n]);
    name[n] = 0;
    if (kind == 'l')
        fprintf(stderr, "%s must be >= %ld, but is set to %ld.", name, least, value);
    else if (kind == 'i')
        fprintf(stderr, "%s cannot be less than zero 0, but has value %ld.", name, value);
    else
        fprintf(stderr, "%s cannot be %ld.", name, value);
}

/* A bad Fortran letter goes to XERBLA, under the Fortran name. */
static void bad_letter(const char *function, long position)
{
    char name[7] = "      ";
    const char *from = strchr(function, '_') + 1;
    for (int n = 0; from[n] && n < 6; ++n)
        name[n] = (char)(from[n] >= 'a' ? from[n] - 0x20 : from[n]);
    finch_xerbla_(name, &position);
}

/* Level 1 checks little, and most routines not at all. */
static int bad_level1(int interface, const struct finch_blas_routine *routine, const long *v)
{
    int count = (int)strlen(routine->kinds), bad = 0;
    long last = v[count - 1];
    switch (routine->family) {
    case F_ASUM: bad = v[0] > 0 && last <= 0 ? count : 0; break;
    case F_SCAL: bad = last <= 0 ? count : 0; break;
    case F_LASTINC: bad = last == 0 ? count : 0; break;
    case F_SWAP: bad = v[2] == 0 ? 3 : last == 0 ? count : 0; break;
    }
    if (bad)
        report(interface, routine->function, "", bad, NULL);
    return bad;
}

int finch_blas_bad(int interface, const struct finch_blas_routine *routine, const long *given)
{
    int family = routine->family, complex = routine->complex, fortran = routine->fortran, count = 0;
    if (family <= F_SWAP)
        return bad_level1(interface, routine, given);

    /* A Fortran call is the CBLAS one in column-major order, once its letters are known good.
       Gather the sizes and options the leading dimensions depend on. */
    long v[MAX_ARGS], size[4] = {0};
    char k[MAX_ARGS];
    int sizes = 0, transa = NoTrans, transb = NoTrans, transposes = 0, left = 1, level3 = family >= F_GEMM;
    const char *kinds = routine->kinds;
    if (fortran) {
        v[count] = ColMajor;
        k[count++] = 'O';
        if (kinds[0] == '*')
            ++kinds;
    }
    int bad = 0;
    for (int i = 0; kinds[i]; ++i, ++count) {
        long value = given[i];
        char kind = kinds[i];
        int upper = (int)value & ~0x20;
        switch (kind) {
        case 't':
            value = upper == 'N' ? NoTrans : upper == 'T' ? Trans : upper == 'C' ? ConjTrans : 0;
            break;
        case 'u': value = upper == 'U' ? 121 : upper == 'L' ? 122 : 0; break;
        case 'g': value = upper == 'N' ? 131 : upper == 'U' ? 132 : 0; break;
        case 's': value = upper == 'L' ? 141 : upper == 'R' ? 142 : 0; break;
        }
        if (kind >= 's' || kind == 'g') {
            if (!value) {
                bad_letter(routine->function, i + 1);
                return 1;
            }
            kind = kind == 'g' ? 'D' : (char)(kind & ~0x20);
        }
        v[count] = value;
        k[count] = kind;
        if (kind == 'i' && sizes < 4)
            size[sizes++] = value;
        else if (kind == 'T')
            *(transposes++ ? &transb : &transa) = (int)value;
        else if (kind == 'S')
            left = value == Left;
    }

    int wrong[MAX_ARGS], matrix = 0;
    long least[MAX_ARGS];
    for (int i = 0; i < count; ++i) {
        wrong[i] = !valid(k[i], v[i]);
        if (k[i] == 'l') {
            least[i] = least_ld(family, matrix++, v[0] == RowMajor, transa, transb, left, size);
            wrong[i] = v[i] < least[i];
        } else if (k[i] == 'T' && complex) {
            wrong[i] |= ((family == F_HERK || family == F_HER2K) && v[i] == Trans) || (family == F_SYR2K && v[i] == ConjTrans);
        }
        bad |= wrong[i];
    }
    if (!bad)
        return 0;

    /* In the arguments' order, but for ?gemv, which looks at LDA last, and [cz]gemv and [cz]ger?, which
       look at the order and then, if that is good, at LDA last. */
    int every = (complex && !level3) || family == F_GEADD; /* these name the argument, and report all bad ones */
    int lda_last = family == F_GEMV || (complex && family == F_GER);
    for (int late = 0; late < 2; ++late) {
        for (int i = 0; i < count; ++i) {
            int last = lda_last && (k[i] == 'l' || (k[i] == 'O' && complex));
            if (last != late || !wrong[i] || (last && k[i] == 'l' && wrong[0]))
                continue;
            const char *name = i < fortran ? "order" : routine->names[i - fortran];
            if (!every) {
                if (level3)
                    explain(k[i], name, v[i], k[i] == 'l' ? least[i] : 0);
                report(interface, routine->function, "", i + 1, NULL);
                return 1;
            }
            long position = i + 1;
            if (k[i] == 'T') {
                name = family == F_GEADD ? (i == 1 ? "transA" : "transB") : family == F_GEMV || family == F_GBMV ? "transpose" : "trans";
            } else if (k[i] == 'c' && family != F_GBMV && strcmp(routine->function + 7, "hbmv")) {
                name = !strcmp(name, "incx") ? "incX" : "incY";
            }
            if (k[i] == 'c' && family == F_TPMV)
                position = 9; /* as macOS numbers it */
            report(interface, routine->function, name, position, &v[i]);
        }
    }
    return 1;
}

/* ?rotm: the flag that starts P has to be one of four values. */
int finch_blas_bad_rotm(int interface, const char *function, long n, double flag)
{
    if (n <= 0 || flag == -2 || flag == -1 || flag == 0 || flag == 1)
        return 0;
    report(interface, function, "", 6, NULL);
    return 1;
}
