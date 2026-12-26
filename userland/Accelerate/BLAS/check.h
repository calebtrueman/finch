/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The BLAS's argument checks (check.c), called by the wrappers gen-abi.py writes. */
#pragma once

enum { FINCH_BLAS_LEGACY, FINCH_BLAS_LP64, FINCH_BLAS_ILP64 };

/* Routines whose checks are alike */
enum finch_blas_family {
    F_ASUM, F_SCAL, F_LASTINC, F_SWAP,                        /* level 1 */
    F_GEMV, F_GER, F_GBMV, F_BAND, F_TPMV, F_ORDERN,          /* level 2; F_ORDERN: LDA is at least n */
    F_GEMM, F_SIDED, F_SYRK, F_HERK, F_SYR2K, F_HER2K, F_GEADD /* level 3 */
};

/* A routine: its CBLAS name, and per argument its name and kind.
   kinds, one letter per argument: O order, T transpose, U uplo, D diagonal, S side, i size, l leading
   dimension, c increment, . unchecked; t, u, g, s for the Fortran letters of T, U, D, S. A leading *
   marks a Fortran routine that has an order in CBLAS but no letters of its own. */
struct finch_blas_routine {
    const char *function, *kinds;
    const char *const *names;
    unsigned char family, complex, fortran;
};

/* Report bad arguments; 1 if the call should return. */
int finch_blas_bad(int interface, const struct finch_blas_routine *routine, const long *values);
int finch_blas_bad_rotm(int interface, const char *function, long n, double flag);
void finch_blas_set_handler(int interface, void *handler);
