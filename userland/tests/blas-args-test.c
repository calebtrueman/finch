/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the BLAS does with bad arguments, on Apple's Accelerate and Finch's (tools/host-tests.sh):
 * every routine in the SDK's headers (blas-args.py's table), one argument wrong at a time. With a
 * handler set (SetBLASParamErrorProc) it reports and returns; without one it exits. Printed: the
 * message, the handler's arguments, and whether any of the caller's memory was written. Then
 * several wrong at once, for the order of the checks, and the handlers of the three interfaces
 * (32-bit, 64-bit and legacy), which are independent.
 */
#define ACCELERATE_NEW_LAPACK 1
#include <Accelerate/Accelerate.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include "blas-args.c"

enum { MAX_ARGS = 16, SPACE = 512 };

static void handler(const char *function, const char *parameter, const int *value, const int *expected)
{
    /* value points at the parameter's number for all but the appleblas_ routines, which name it */
    printf("{%s|%s|%d|%s}", function, parameter, value ? *value : 0, expected ? "value" : "");
}

/* A call with the registers and stack given: integers go in x0-x7 and then on the stack, 4 bytes
   each when they are ints. */
struct frame {
    unsigned long x[8];
    double v[8];
    unsigned char stack[128];
};
extern void finch_invoke(const struct frame *frame, void (*function)(void));
__asm(".text\n.p2align 2\n.globl _finch_invoke\n_finch_invoke:\n"
#if __has_feature(ptrauth_calls)
      "pacibsp\n"
#endif
      "stp x29, x30, [sp, #-16]!\nmov x29, sp\nsub sp, sp, #128\n"
      "mov x9, x0\nmov x10, x1\n"
      "add x11, x9, #128\nmov x12, sp\nmov x13, #16\n"
      "1: ldr x14, [x11], #8\nstr x14, [x12], #8\nsubs x13, x13, #1\nb.ne 1b\n"
      "ldp d0, d1, [x9, #64]\nldp d2, d3, [x9, #80]\nldp d4, d5, [x9, #96]\nldp d6, d7, [x9, #112]\n"
      "ldp x0, x1, [x9]\nldp x2, x3, [x9, #16]\nldp x4, x5, [x9, #32]\nldp x6, x7, [x9, #48]\n"
#if __has_feature(ptrauth_calls)
      "blraaz x10\n"
#else
      "blr x10\n"
#endif
      "mov sp, x29\nldp x29, x30, [sp], #16\n"
#if __has_feature(ptrauth_calls)
      "retab\n");
#else
      "ret\n");
#endif

static unsigned char space[MAX_ARGS][SPACE], before[MAX_ARGS][SPACE];

static void call(const struct routine *r, const int *values, const char *letters)
{
    struct frame frame;
    memset(&frame, 0, sizeof frame);
    int gx = 0, gv = 0;
    size_t at = 0;
    static int held[MAX_ARGS];
    for (int i = 0; r->kinds[i]; ++i) {
        char k = r->kinds[i];
        if (k == 'f' || k == 'd') {
            if (k == 'f') {
                float one = 1;
                memcpy(&frame.v[gv++], &one, sizeof one);
            } else {
                frame.v[gv++] = 1;
            }
            continue;
        }
        unsigned long word;
        size_t size = 8;
        if (r->fortran && strchr("tugs", k)) {
            word = (unsigned long)&letters[i];
        } else if (r->fortran && strchr("ilc", k)) {
            held[i] = values[i];
            word = (unsigned long)&held[i];
        } else if (k == 'p') {
            word = (unsigned long)space[i];
        } else {
            word = (unsigned)values[i];
            size = 4;
        }
        if (gx < 8) {
            frame.x[gx++] = word;
        } else {
            at = (at + size - 1) & ~(size - 1);
            memcpy(frame.stack + at, &word, size);
            at += size;
        }
    }
    finch_invoke(&frame, r->call);
}

/* One call in a process of its own, as some of macOS's report and then run on into a crash. */
static void attempt(const struct routine *r, const int *values, const char *letters)
{
    pid_t child = fork();
    if (child == 0) {
        call(r, values, letters);
        if (!strncmp(r->name, "appleblas_", 10)) _exit(0);
        printf("%s", memcmp(before, space, sizeof space) ? " wrote" : "");
        _exit(0);
    }
    int status = 0;
    waitpid(child, &status, 0);
    if (!strncmp(r->name, "appleblas_", 10)) { /* macOS's run on after reporting, some into a crash */
        printf("\n");
        return;
    }
    if (WIFSIGNALED(status)) printf(" died");
    else if (WEXITSTATUS(status)) printf(" exit %d", WEXITSTATUS(status));
    printf("\n");
}

static void prepare(const struct routine *r, int *values, char *letters)
{
    for (int i = 0; r->kinds[i]; ++i) {
        letters[i] = 0;
        values[i] = 0;
        switch (r->kinds[i]) {
        case 'O': values[i] = CblasColMajor; break;
        case 'T': values[i] = CblasNoTrans; break;
        case 'U': values[i] = CblasUpper; break;
        case 'D': values[i] = CblasNonUnit; break;
        case 'S': values[i] = CblasLeft; break;
        case 't': letters[i] = 'N'; break;
        case 'u': letters[i] = 'U'; break;
        case 'g': letters[i] = 'N'; break;
        case 's': letters[i] = 'L'; break;
        case 'i': values[i] = 2; break;
        case 'l': values[i] = 6; break;
        case 'c': values[i] = 1; break;
        }
        for (int b = 0; b < SPACE / 4; ++b) {
            float one = 1.5f;
            memcpy(space[i] + b * 4, &one, 4);
        }
    }
    memcpy(before, space, sizeof space);
}

typedef void (*Handler)(const char *, const char *, const void *, const void *);
extern void set_legacy(Handler) __asm("_SetBLASParamErrorProc");
extern void set_32(Handler) __asm("_SetBLASParamErrorProc$NEWLAPACK");
extern void set_64(Handler) __asm("_SetBLASParamErrorProc$NEWLAPACK$ILP64");
extern void scal_legacy(int, double, double *, int) __asm("_cblas_dscal");
extern void scal_32(int, double, double *, int) __asm("_cblas_dscal$NEWLAPACK");
extern void scal_64(long, double, double *, long) __asm("_cblas_dscal$NEWLAPACK$ILP64");
extern void scal_fortran(const int *, const double *, double *, const int *) __asm("_dscal_");
extern void gemv_64(int, int, long, long, const void *, const void *, long, const void *, long, const void *, void *, long)
    __asm("_cblas_zgemv$NEWLAPACK$ILP64");

static void handler_32(const char *function, const char *parameter, const void *position, const void *value)
{
    printf(" {%s|%s|%d}", function, parameter, *(const int *)position);
}
static void handler_64(const char *function, const char *parameter, const void *position, const void *value)
{
    printf(" {%s|%s|%ld|%ld}", function, parameter, *(const long *)position, value ? *(const long *)value : 0);
}

static void interfaces(void)
{
    for (int set = 0; set < 3; ++set) {
        for (int c = 0; c < 5; ++c) {
            printf("handler %d call %d:", set, c);
            pid_t child = fork();
            if (child == 0) {
                double a[8] = {0}, one = 1;
                int two = 2, zero = 0;
                if (set == 0) set_legacy(handler_32);
                if (set == 1) set_32(handler_32);
                if (set == 2) set_64(handler_64);
                if (c == 0) scal_legacy(2, 1, a, 0);
                if (c == 1) scal_32(2, 1, a, 0);
                if (c == 2) scal_64(2, 1, a, 0);
                if (c == 3) scal_fortran(&two, &one, a, &zero);
                if (c == 4) gemv_64(102, 111, -5, 1, a, a, 1, a, 1, a, a, 1);
                _exit(0);
            }
            int status = 0;
            waitpid(child, &status, 0);
            printf(" exit %d\n", WIFEXITED(status) ? WEXITSTATUS(status) : -1);
        }
    }
}

int main(int argc, char **argv)
{
    Dl_info where;
    void *symbol = dlsym(RTLD_DEFAULT, "cblas_dgemm");
    printf("BLAS: %s\n", symbol && dladdr(symbol, &where) ? where.dli_fname : "?");
    const char *only = argc > 1 ? argv[1] : NULL;
    SetBLASParamErrorProc(handler);
    int errors = dup(2);
    freopen("/dev/null", "w", stderr); /* the explanations' wording is each library's own */
    setvbuf(stdout, NULL, _IONBF, 0);
    for (size_t n = 0; n < sizeof routines / sizeof *routines; ++n) {
        const struct routine *r = &routines[n];
        if (only && strcmp(only, r->name)) continue;
        int count = (int)strlen(r->kinds);
        /* Row major too, for the routines that have it */
        for (int order = CblasColMajor; order >= CblasRowMajor; --order) {
            if (order == CblasRowMajor && r->kinds[0] != 'O') break;
            for (int i = 0; i < count; ++i) {
                char k = r->kinds[i];
                static const int bad[] = {-1, 0, 1, 7};
                for (int b = 0; b < 4; ++b) {
                    int values[MAX_ARGS];
                    char letters[MAX_ARGS];
                    if (strchr("pfd", k)) break;
                    if (strchr("tugs", k) && b) break;
                    if (strchr("OTUDS", k) && bad[b] != 7 && bad[b] != 0) continue;
                    if (strchr("ilc", k) && bad[b] == 7) continue;
                    prepare(r, values, letters);
                    if (r->kinds[0] == 'O') values[0] = order;
                    values[i] = bad[b];
                    if (strchr("tugs", k)) letters[i] = '?';
                    printf("%s%s %d=%d: ", r->name, order == CblasRowMajor ? " row" : "", i + 1, bad[b]);
                    attempt(r, values, letters);
                }
            }
            { /* conjugate transposes, where the checks may differ */
                int values[MAX_ARGS], any = 0;
                char letters[MAX_ARGS];
                for (int pass = 0; pass < 2; ++pass) {
                    prepare(r, values, letters);
                    if (r->kinds[0] == 'O') values[0] = order;
                    any = 0;
                    for (int i = 0; i < count; ++i) {
                        if (r->kinds[i] == 'T') values[i] = pass ? CblasConjTrans : CblasTrans, any = 1;
                        if (r->kinds[i] == 't') letters[i] = pass ? 'C' : 'T', any = 1;
                    }
                    if (!any) break;
                    printf("%s%s %s: ", r->name, order == CblasRowMajor ? " row" : "", pass ? "conjugate" : "transpose");
                    attempt(r, values, letters);
                }
            }
        }
    }
    /* Several wrong at once: which is reported */
    unsigned long seed = 1;
    for (size_t n = 0; n < sizeof routines / sizeof *routines; ++n) {
        const struct routine *r = &routines[n];
        if (only && strcmp(only, r->name)) continue;
        if (!strncmp(r->name, "appleblas_", 10)) continue; /* macOS's run on after reporting */
        for (int trial = 0; trial < 24; ++trial) {
            int values[MAX_ARGS];
            char letters[MAX_ARGS];
            prepare(r, values, letters);
            printf("%s", r->name);
            for (int i = 0; r->kinds[i]; ++i) {
                char k = r->kinds[i];
                seed = seed * 6364136223846793005ul + 1442695040888963407ul;
                unsigned pick = (unsigned)(seed >> 40);
                if (strchr("pfd", k)) continue;
                static const int integers[] = {-1, 0, 1, 2, 2, 3, 4, 6};
                if (strchr("ilc", k)) values[i] = integers[pick % 8];
                else if (strchr("OTUDS", k)) values[i] = pick % 12 ? values[i] + (int)(pick / 12 % 2) * (k == 'O' ? -1 : 1) : 7;
                else letters[i] = pick % 12 ? (k == 't' ? "NTC" : k == 'u' ? "ULl" : k == 'g' ? "NUu" : "LRr")[pick / 12 % 3] : '?';
                if (letters[i]) printf(" %c", letters[i]);
                else printf(" %d", values[i]);
            }
            printf(": ");
            attempt(r, values, letters);
        }
    }
    if (only) return 0;
    /* Without a handler */
    SetBLASParamErrorProc(NULL);
    dup2(errors, 2);
    for (int c = 0; c < 4; ++c) {
        pid_t child = fork();
        if (child == 0) {
            double a[16] = {0};
            int bad = -1, one = 1;
            switch (c) {
            case 0: cblas_dgemm(CblasColMajor, CblasNoTrans, CblasNoTrans, -1, 1, 1, 1, a, 1, a, 1, 1, a, 1); break;
            case 1: dgemm_("N", "N", &bad, &one, &one, a, a, &one, a, &one, a, a, &one); break;
            case 2: dtrsm_("L", "?", "N", "N", &one, &one, a, a, &one, a, &one); break;
            case 3: cblas_dscal(2, 1, a, 0); break;
            }
            printf(" returned");
            _exit(3);
        }
        int status = 0;
        waitpid(child, &status, 0);
        printf("\nno handler %d: exit %d signal %d\n", c, WIFEXITED(status) ? WEXITSTATUS(status) : -1,
               WIFSIGNALED(status) ? WTERMSIG(status) : 0);
    }
    interfaces();
    return 0;
}
