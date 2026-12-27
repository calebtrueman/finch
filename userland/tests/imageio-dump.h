/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the ImageIO comparison tests share: values printed in a fixed order,
 * and the other implementation. A test runs itself again without the DYLD_
 * variables to have macOS's ImageIO write or read a file, whichever framework
 * the first process was given; so "macOS's wrote, this one reads" and "this
 * one wrote, macOS's reads" are lines like any others.
 */
#ifndef IMAGEIO_DUMP_H
#define IMAGEIO_DUMP_H

#include <ImageIO/ImageIO.h>
#include <CoreGraphics/CoreGraphics.h>
#include <crt_externs.h>
#include <dlfcn.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

static inline void
print_loaded(void)
{
    Dl_info info;
    dladdr((void *)CGImageSourceCreateWithData, &info);
    printf("ImageIO: %s\n", info.dli_fname);
}

static inline void
print_string(CFStringRef s)
{
    CFIndex n = CFStringGetMaximumSizeForEncoding(CFStringGetLength(s), kCFStringEncodingUTF8) + 1;
    char *b = malloc((size_t)n);
    if (CFStringGetCString(s, b, n, kCFStringEncodingUTF8)) {
        putchar('"');
        for (char *p = b; *p; p++)
            if (*p == '\n')
                printf("\\n");
            else
                putchar(*p);
        putchar('"');
    } else {
        printf("(unprintable)");
    }
    free(b);
}

static inline CFComparisonResult
compare_keys(const void *a, const void *b, void *context)
{
    (void)context;
    return CFStringCompare(a, b, 0);
}

static void print_tag(CGImageMetadataTagRef t);

static void
print_value(CFTypeRef v)
{
    if (!v) {
        printf("NULL");
        return;
    }
    CFTypeID t = CFGetTypeID(v);
    if (t == CFStringGetTypeID()) {
        print_string(v);
    } else if (t == CFBooleanGetTypeID()) {
        printf("%s", CFBooleanGetValue(v) ? "true" : "false");
    } else if (t == CFNumberGetTypeID()) {
        double d = 0;
        CFNumberGetValue(v, kCFNumberDoubleType, &d);
        printf("%.6g%s", d, CFNumberIsFloatType(v) ? "f" : "");
    } else if (t == CFArrayGetTypeID()) {
        printf("[");
        for (CFIndex i = 0; i < CFArrayGetCount(v); i++) {
            printf("%s", i ? ", " : "");
            print_value(CFArrayGetValueAtIndex(v, i));
        }
        printf("]");
    } else if (t == CFDictionaryGetTypeID()) {
        CFIndex n = CFDictionaryGetCount(v);
        const void **k = calloc((size_t)n + 1, sizeof *k);
        CFDictionaryGetKeysAndValues(v, k, NULL);
        CFMutableArrayRef a = CFArrayCreateMutable(NULL, 0, NULL);
        for (CFIndex i = 0; i < n; i++)
            CFArrayAppendValue(a, k[i]);
        CFArraySortValues(a, CFRangeMake(0, n), compare_keys, NULL);
        printf("{");
        for (CFIndex i = 0; i < n; i++) {
            const void *key = CFArrayGetValueAtIndex(a, i);
            printf("%s", i ? ", " : "");
            print_string(key);
            printf(": ");
            print_value(CFDictionaryGetValue(v, key));
        }
        printf("}");
        CFRelease(a);
        free(k);
    } else if (t == CGImageMetadataTagGetTypeID()) {
        print_tag((CGImageMetadataTagRef)v);
    } else if (t == CFDataGetTypeID()) {
        printf("<%ld bytes>", (long)CFDataGetLength(v));
    } else if (t == CFNullGetTypeID()) {
        printf("null");
    } else {
        printf("(other)");
    }
}

static void
print_tag(CGImageMetadataTagRef t)
{
    CFStringRef prefix = CGImageMetadataTagCopyPrefix(t), name = CGImageMetadataTagCopyName(t);
    CFStringRef ns = CGImageMetadataTagCopyNamespace(t);
    CFTypeRef value = CGImageMetadataTagCopyValue(t);
    CFArrayRef qualifiers = CGImageMetadataTagCopyQualifiers(t);
    printf("<");
    print_value(prefix);
    printf(":");
    print_value(name);
    printf(" %d ", CGImageMetadataTagGetType(t));
    print_value(ns);
    if (qualifiers) {
        printf(" ?");
        print_value(qualifiers);
    }
    printf(" = ");
    print_value(value);
    printf(">");
    CFTypeRef all[] = {prefix, name, ns, value, qualifiers};
    for (int i = 0; i < 5; i++)
        if (all[i])
            CFRelease(all[i]);
}

/* Macros for the literals of property dictionaries (never released: tests are short). */
static inline CFNumberRef
real(double v)
{
    return CFNumberCreate(NULL, kCFNumberDoubleType, &v);
}

static inline CFNumberRef
whole(int v)
{
    return CFNumberCreate(NULL, kCFNumberIntType, &v);
}

/* dict(key, value, key, value, ..., NULL) */
static inline CFMutableDictionaryRef
dict(const void *key, ...)
{
    CFMutableDictionaryRef d =
        CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    va_list ap;
    va_start(ap, key);
    for (; key; key = va_arg(ap, const void *)) {
        const void *v = va_arg(ap, const void *);
        CFDictionarySetValue(d, key, v);
    }
    va_end(ap);
    return d;
}

static inline CFArrayRef
list(const void *value, ...)
{
    CFMutableArrayRef a = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    va_list ap;
    va_start(ap, value);
    for (; value; value = va_arg(ap, const void *))
        CFArrayAppendValue(a, value);
    va_end(ap);
    return a;
}

static inline CFMutableDataRef
read_file(const char *path)
{
    CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
    FILE *f = fopen(path, "rb");
    if (!f)
        return d;
    char b[4096];
    size_t n;
    while ((n = fread(b, 1, sizeof b, f)) > 0)
        CFDataAppendBytes(d, (const UInt8 *)b, (CFIndex)n);
    fclose(f);
    return d;
}

static inline void
write_file(const char *path, CFDataRef d)
{
    FILE *f = fopen(path, "wb");
    if (!f)
        return;
    fwrite(CFDataGetBytePtr(d), 1, (size_t)CFDataGetLength(d), f);
    fclose(f);
}

/* This program again, with macOS's frameworks: `self what name path`. */
static inline void
run_macos(const char *what, const char *name, const char *path)
{
    char **env = *_NSGetEnviron();
    size_t n = 0, kept = 0;
    while (env[n])
        n++;
    char **clean = calloc(n + 1, sizeof *clean);
    for (size_t i = 0; i < n; i++)
        if (strncmp(env[i], "DYLD_", 5))
            clean[kept++] = env[i];
    char *argv[] = {(*_NSGetArgv())[0], (char *)what, (char *)name, (char *)path, NULL};
    fflush(stdout);
    pid_t pid;
    int status = -1;
    if (posix_spawn(&pid, argv[0], NULL, NULL, argv, clean) == 0)
        waitpid(pid, &status, 0);
    if (status)
        printf("macOS's %s %s: status %d\n", what, name, status);
    free(clean);
}

#endif
