// SPDX-License-Identifier: MIT OR Apache-2.0
#include <CoreGraphics/CoreGraphics.h>
#include <stdbool.h>
#include <stdio.h>

extern bool CGColorSpaceIsICCCompatible(CGColorSpaceRef space);
extern CGAffineTransform CGContextGetBaseCTM(CGContextRef context);
extern void CGContextSetOwnerIdentity(CGContextRef context, unsigned token);
extern unsigned CGContextGetOwnerIdentity(CGContextRef context);
extern void CGContextSetBaseCTM(CGContextRef context, CGAffineTransform transform);
extern CGColorSpaceRef CGContextCopyDeviceColorSpace(CGContextRef context);
extern int CGSMainConnectionID(void);
extern CGError CGSSetConnectionProperty(int connection, int target, CFStringRef key, CFTypeRef value);
extern CGError CGSCopyConnectionProperty(int connection, int target, CFStringRef key, CFTypeRef *value);
extern CGError CGSGetScreenRectForWindow(int connection, uint32_t window, CGRect *rect);
extern bool CGPDFDocumentIsTaggedPDF(CGPDFDocumentRef document);

/* The calls WebKit makes of its own window server connection. */
static void
show_connection(void)
{
    int me = CGSMainConnectionID();
    CFTypeRef value = NULL;
    CGError error = CGSCopyConnectionProperty(me, me, CFSTR("FinchTestUnset"), &value);
    printf("unset property %d %s\n", error, value ? "set" : "null");
    error = CGSSetConnectionProperty(me, me, CFSTR("FinchTest"), CFSTR("kept"));
    CGError copied = CGSCopyConnectionProperty(me, me, CFSTR("FinchTest"), &value);
    printf("property %d %d %d\n", error, copied, value && CFEqual(value, CFSTR("kept")));
    if (value)
        CFRelease(value);
    error = CGSSetConnectionProperty(me, me, CFSTR("FinchTest"), NULL);
    value = NULL;
    copied = CGSCopyConnectionProperty(me, me, CFSTR("FinchTest"), &value);
    printf("removed %d %d %s\n", error, copied, value ? "set" : "null");
    CGRect rect = CGRectMake(1, 2, 3, 4);
    error = CGSGetScreenRectForWindow(me, 0x7ffffff0, &rect);
    printf("no such window %d null %d\n", error, CGRectIsNull(rect));
}

static void
show_tagged(const char *name, const char *entries)
{
    char pdf[700];
    int at[3], n = snprintf(pdf, sizeof pdf, "%%PDF-1.4\n");
    at[0] = n;
    n += snprintf(pdf + n, sizeof pdf - n, "1 0 obj\n<</Type/Catalog/Pages 2 0 R%s>>\nendobj\n", entries);
    at[1] = n;
    n += snprintf(pdf + n, sizeof pdf - n, "2 0 obj\n<</Type/Pages/Kids[3 0 R]/Count 1>>\nendobj\n");
    at[2] = n;
    n += snprintf(pdf + n, sizeof pdf - n, "3 0 obj\n<</Type/Page/Parent 2 0 R/MediaBox[0 0 9 9]>>\nendobj\n");
    int xref = n;
    n += snprintf(pdf + n, sizeof pdf - n, "xref\n0 4\n0000000000 65535 f \n%010d 00000 n \n%010d 00000 n \n%010d 00000 n \n"
                  "trailer\n<</Size 4/Root 1 0 R>>\nstartxref\n%d\n%%%%EOF\n", at[0], at[1], at[2], xref);
    CFDataRef data = CFDataCreate(NULL, (const UInt8 *)pdf, n);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
    CGPDFDocumentRef document = CGPDFDocumentCreateWithProvider(provider);
    printf("%s: document %d tagged %d\n", name, document != NULL, document && CGPDFDocumentIsTaggedPDF(document));
    CGPDFDocumentRelease(document);
    CGDataProviderRelease(provider);
    CFRelease(data);
}

static void
show_compatibility(const char *name, CGColorSpaceRef space)
{
    printf("icc %s %d\n", name, CGColorSpaceIsICCCompatible(space));
}

int
main(void)
{
    puts("CoreGraphics private helpers");
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorSpaceRef indexed = CGColorSpaceCreateIndexed(rgb, 1, (const uint8_t[]){0, 0, 0, 255, 255, 255});
    CGColorSpaceRef pattern = CGColorSpaceCreatePattern(NULL);
    show_compatibility("rgb", rgb);
    show_compatibility("gray", gray);
    show_compatibility("srgb", srgb);
    show_compatibility("indexed", indexed);
    show_compatibility("pattern", pattern);

    uint8_t pixel[4] = {0};
    CGContextRef context = CGBitmapContextCreate(pixel, 1, 1, 8, sizeof pixel, rgb, kCGImageAlphaPremultipliedLast);
    unsigned owner = CGContextGetOwnerIdentity(context);
    CGContextSetOwnerIdentity(context, 1234);
    printf("owner: %u, %u, no context's %u\n", owner, CGContextGetOwnerIdentity(context), CGContextGetOwnerIdentity(NULL));
    CGContextSetOwnerIdentity(context, 0);
    CGAffineTransform base = CGContextGetBaseCTM(context);
    printf("base %.0f %.0f %.0f %.0f %.0f %.0f\n", base.a, base.b, base.c, base.d, base.tx, base.ty);
    CGAffineTransform replacement = CGAffineTransformMake(2, 3, 4, 5, 6, 7);
    CGContextSetBaseCTM(context, replacement);
    base = CGContextGetBaseCTM(context);
    printf("set base %.0f %.0f %.0f %.0f %.0f %.0f\n", base.a, base.b, base.c, base.d, base.tx, base.ty);
    CGContextSetBaseCTM(context, replacement);
    CGAffineTransform device = CGContextGetUserSpaceToDeviceSpaceTransform(context);
    printf("device %.0f %.0f %.0f %.0f %.0f %.0f\n", device.a, device.b, device.c, device.d, device.tx, device.ty);
    CGColorSpaceRef device_space = CGContextCopyDeviceColorSpace(context);
    printf("device space %d\n", device_space ? (int)CGColorSpaceGetModel(device_space) : -1);

    if (device_space)
        CGColorSpaceRelease(device_space);
    CGContextRelease(context);
    CGColorSpaceRelease(pattern);
    CGColorSpaceRelease(indexed);
    CGColorSpaceRelease(srgb);
    CGColorSpaceRelease(gray);
    CGColorSpaceRelease(rgb);

    show_connection();
    show_tagged("plain", "");
    show_tagged("marked", "/MarkInfo<</Marked true>>");
    show_tagged("tree", "/StructTreeRoot<</Type/StructTreeRoot>>");
    show_tagged("marked, tree", "/MarkInfo<</Marked true>>/StructTreeRoot<</Type/StructTreeRoot>>");
    show_tagged("not marked, tree", "/MarkInfo<</Marked false>>/StructTreeRoot<</Type/StructTreeRoot>>");
    return 0;
}
