// SPDX-License-Identifier: MIT OR Apache-2.0
//
// CoreGraphics API beyond drawing: display configuration, colour conversion, HDR image statistics, tone
// mapping, adaptive contexts, line/path operations, tagged PDF and the private classes. Run on Apple's and
// Finch's CoreGraphics; all but the first line should agree.
//
// The display calls only get a display or configuration that doesn't exist: nothing here may change the
// host's displays or cursor.
#import <CoreGraphics/CGConvertColorDataWithFormat.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <math.h>

static CGColorSpaceRef space(CFStringRef name) { return CGColorSpaceCreateWithName(name); }

static void text(const char *label, CFTypeRef v)
{
    printf("%s %s\n", label, v ? [[(id)v description] UTF8String] : "NULL");
}

#pragma mark - Displays

extern void CGErrorSetCallback(void (*callback)(void));
static int errors_raised;
static void count_error(void) { errors_raised++; }

static void displays(void)
{
    const CGDirectDisplayID bad = 0xdeadbeef;
    // (with a window server, ws-test.m configures Finch's display)
    printf("begin %d fade %d cancel %d complete %d\n", CGBeginDisplayConfiguration(NULL),
           CGConfigureDisplayFadeEffect(NULL, .1f, .1f, 0, 0, 0), CGCancelDisplayConfiguration(NULL),
           CGCompleteDisplayConfiguration(NULL, 0));
    float t[4] = {0};
    uint32_t n = 99;
    printf("gamma %u %d", CGDisplayGammaTableCapacity(bad), CGGetDisplayTransferByTable(bad, 4, t, t, t, &n));
    printf(" %d %d\n", CGSetDisplayTransferByFormula(bad, 0, 1, 1, 0, 1, 1, 0, 1, 1),
           CGSetDisplayTransferByTable(bad, 4, t, t, t));
    printf("mask %u %u\n", CGDisplayIDToOpenGLDisplayMask(bad), CGOpenGLDisplayMaskToDisplayID(0));
    CGDirectDisplayID ids[4];
    printf("no mask %d", CGGetDisplaysWithOpenGLDisplayMask(0, 4, ids, &n));
    printf(" %u\n", n);
    text("space", CGColorSpaceCopyName(CGDisplayCopyColorSpace(bad)));
    text("current", CGDisplayCurrentMode(bad));
    text("available", CGDisplayAvailableModes(bad));
    boolean_t exact = 9;
    text("best", CGDisplayBestModeForParameters(bad, 32, 1, 1, &exact));
    printf("exact %d stereo %d\n", exact, CGDisplaySetStereoOperation(bad, 0, 0, 0));
    CGErrorSetCallback(count_error);
    CGCancelDisplayConfiguration(NULL);
    CGErrorSetCallback(NULL);
    printf("error callback %d\n", errors_raised > 0);
}

#pragma mark - Colour conversion

static void convert(const char *label, CGColorConversionInfoRef info, CGColorBufferFormat d, CGColorBufferFormat s)
{
    static const uint8_t in[8] = {255, 0, 0, 255, 10, 128, 200, 128};
    uint8_t out[64] = {0};
    bool ok = info && CGColorConversionInfoConvertData(info, 2, 1, out, d, in, s, NULL);
    printf("%s %d", label, ok);
    for (size_t k = 0; ok && k < 2 * d.bitsPerPixel / 8; k++)
        printf(" %d", (out[k] + 2) / 4);  // to within the last bits
    puts("");
}

static void conversion(void)
{
    CGColorSpaceRef srgb = space(kCGColorSpaceSRGB), p3 = space(kCGColorSpaceDisplayP3);
    CGColorSpaceRef pq = space(kCGColorSpaceITUR_2100_PQ), linear = space(kCGColorSpaceExtendedLinearSRGB);
    CGColorSpaceRef gray = space(kCGColorSpaceGenericGrayGamma2_2);
    CGColorBufferFormat rgba = {0, (CGBitmapInfo)kCGImageAlphaPremultipliedLast, 8, 32, 8}, rgbx = rgba, bgra = rgba, rgb = rgba;
    CGColorBufferFormat deep = {0, (CGBitmapInfo)kCGImageAlphaPremultipliedLast, 16, 64, 16}, odd = rgba, newer = rgba, narrow = rgba;
    rgbx.bitmapInfo = (CGBitmapInfo)kCGImageAlphaNoneSkipLast;
    bgra.bitmapInfo = kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little;
    rgb.bitmapInfo = 0, rgb.bitsPerPixel = 24;
    odd.bitsPerComponent = 7, newer.version = 1, narrow.bytesPerRow = 4;
    CGColorConversionInfoRef i = CGColorConversionInfoCreate(srgb, p3);
    convert("rgba", i, rgba, rgba);
    convert("rgbx", i, rgbx, rgba);
    convert("bgra", i, bgra, rgba);
    convert("from bgra", i, rgba, bgra);
    convert("rgb", i, rgb, rgba);
    convert("16", i, deep, rgba);
    convert("7 bits", i, odd, rgba);
    convert("version 1", i, newer, rgba);
    convert("narrow", i, narrow, rgba);
    printf("same %d NULL %d\n", CGColorConversionInfoCreate(srgb, srgb) != NULL,
           CGColorConversionInfoCreate(NULL, p3) != NULL);
    i = CGColorConversionInfoCreateFromList(NULL, srgb, kCGColorConversionTransformFromSpace, kCGRenderingIntentDefault,
                                            p3, kCGColorConversionTransformToSpace, kCGRenderingIntentDefault, NULL);
    convert("list", i, rgba, rgba);

    uint8_t in[8] = {255, 0, 0, 255, 10, 128, 200, 128}, out[8] = {0};
    CGColorDataFormat to = {0, p3, (CGBitmapInfo)kCGImageAlphaPremultipliedLast, 8, 8, 0, NULL}, from = to;
    from.colorspace_info = srgb;
    printf("data %d", CGConvertColorDataWithFormat(2, 1, out, to, in, from, NULL));
    for (int k = 0; k < 8; k++)
        printf(" %d", (out[k] + 2) / 4);
    to.version = 1;
    printf(" version 1 %d", CGConvertColorDataWithFormat(2, 1, out, to, in, from, NULL));
    to.version = 0, to.bytes_per_row = 4;
    printf(" narrow %d\n", CGConvertColorDataWithFormat(2, 1, out, to, in, from, NULL));

    // which tone mappings exist: source, its headroom, target, its headroom
    struct { const char *name; CGColorSpaceRef a; float from; CGColorSpaceRef b; float to; } cases[] = {
        {"pq>srgb", pq, 0, srgb, 0}, {"pq>srgb", pq, 4, srgb, 1}, {"linear>srgb", linear, 0, srgb, 0},
        {"linear>pq", linear, 0, pq, 0}, {"pq>linear", pq, 0, linear, 0}, {"up", linear, 2, srgb, 4},
        {"half", linear, .5f, srgb, 1}, {"sdr source", srgb, 2, linear, 1}, {"gray", pq, 4, gray, 1},
        {"negative", linear, -2, srgb, 1}, {"same", linear, 2, linear, 1}};
    for (size_t k = 0; k < sizeof cases / sizeof *cases; k++) {
        printf("tone %s %g>%g:", cases[k].name, cases[k].from, cases[k].to);
        for (CGToneMapping m = kCGToneMappingDefault; m <= kCGToneMappingNone; m++) {
            CFErrorRef e = NULL;
            printf(" %d", CGColorConversionInfoCreateForToneMapping(cases[k].a, cases[k].from, cases[k].b, cases[k].to,
                                                                    m, NULL, &e) != NULL);
        }
        puts("");
    }
}

#pragma mark - HDR images

static CGImageRef float_image(CFStringRef name, const float *px)
{
    CGDataProviderRef p = CGDataProviderCreateWithCFData((CFDataRef)[NSData dataWithBytes:px length:64]);
    return CGImageCreate(4, 1, 32, 128, 64, space(name),
                         kCGImageAlphaNoneSkipLast | kCGBitmapFloatComponents | kCGBitmapByteOrder32Little, p, NULL, 0, 0);
}

static void hdr_images(void)
{
    static const float px[16] = {.2f, .4f, .6f, 1, .9f, .1f, .1f, 1, .7f, .7f, .2f, 1, .5f, .5f, .5f, 1};
    CFStringRef names[] = {kCGColorSpaceSRGB, kCGColorSpaceExtendedLinearSRGB, kCGColorSpaceITUR_2100_PQ,
                           kCGColorSpaceITUR_2100_HLG};
    for (size_t k = 0; k < 4; k++) {
        CGImageRef im = float_image(names[k], px), stats = CGImageCreateCopyWithCalculatedHDRStats(im);
        CGImageRef light = CGImageCreateCopyWithContentAverageLightLevel(im, .4f);
        printf("%s calculated %.2f %.3f get %.3f %.3f\n", [(NSString *)names[k] UTF8String],
               CGImageCalculateContentHeadroom(im), CGImageCalculateContentAverageLightLevel(im),
               CGImageGetContentHeadroom(im), CGImageGetContentAverageLightLevel(im));
        printf("  stats %d %.2f %.3f light %d %.3f\n", stats != NULL, CGImageGetContentHeadroom(stats),
               CGImageGetContentAverageLightLevel(stats), light != NULL, CGImageGetContentAverageLightLevel(light));
        CGImageRef more = CGImageCreateCopyWithContentHeadroom(3, im);
        CGImageRef crop = CGImageCreateWithImageInRect(more, CGRectMake(0, 0, 1, 1));
        printf("  headroom %d %g crop %g\n", more != NULL, CGImageGetContentHeadroom(more),
               CGImageGetContentHeadroom(crop));
    }
}

// Which tone mappings an image can be drawn with. (Not EXR gamma, which Finch doesn't draw. The mapped
// pixels aren't compared: from a command line tool Apple's come out blank.)
static void tone_mapped_draws(void)
{
    static const float px[16] = {.2f, .4f, .6f, 1, .9f, .1f, .1f, 1, .7f, .7f, .2f, 1, .5f, .5f, .5f, 1};
    CGImageRef images[] = {float_image(kCGColorSpaceSRGB, px), float_image(kCGColorSpaceExtendedLinearSRGB, px),
                           CGImageCreateCopyWithContentHeadroom(3, float_image(kCGColorSpaceExtendedLinearSRGB, px)),
                           float_image(kCGColorSpaceITUR_2100_PQ, px)};
    CGToneMapping methods[] = {kCGToneMappingDefault, kCGToneMappingImageSpecificLumaScaling,
                               kCGToneMappingReferenceWhiteBased, kCGToneMappingITURecommended, kCGToneMappingNone};
    for (int target = 0; target < 3; target++)
        for (int k = 0; k < 4; k++) {
            printf("draw image %d for headroom %d:", k, target);
            for (int m = 0; m < 5; m++) {
                CGContextRef c = target ? CGBitmapContextCreate(NULL, 4, 1, 16, 0, space(kCGColorSpaceExtendedLinearSRGB), 0x1101)
                                        : CGBitmapContextCreate(NULL, 4, 1, 8, 0, space(kCGColorSpaceSRGB), 1);
                if (target == 2)
                    CGContextSetEDRTargetHeadroom(c, 2);
                printf(" %d", CGContextDrawImageApplyingToneMapping(c, CGRectMake(0, 0, 4, 1), images[k], methods[m], NULL));
            }
            puts("");
        }
    CGContextRef none = NULL;
    printf("draw in NULL %d\n", CGContextDrawImageApplyingToneMapping(none, CGRectMake(0, 0, 4, 1), images[0], 0, NULL));
}

static void context_state(void)
{
    struct { const char *name; CFStringRef space; size_t bpc; uint32_t info; } formats[] = {
        {"srgb 8", kCGColorSpaceSRGB, 8, 1}, {"extended half", kCGColorSpaceExtendedSRGB, 16, 0x1101},
        {"extended float", kCGColorSpaceExtendedLinearSRGB, 32, 0x2101}, {"pq 16", kCGColorSpaceITUR_2100_PQ, 16, 0x1001}};
    for (size_t k = 0; k < 4; k++) {
        CGContextRef c = CGBitmapContextCreate(NULL, 4, 4, formats[k].bpc, 0, space(formats[k].space), formats[k].info);
        printf("%s headroom %g", formats[k].name, CGContextGetEDRTargetHeadroom(c));
        float set[] = {2, .5f, -1, 1, 0};
        for (int j = 0; j < 5; j++) {
            bool ok = CGContextSetEDRTargetHeadroom(c, set[j]);
            printf(" %g:%d,%g", set[j], ok, CGContextGetEDRTargetHeadroom(c));
        }
        CGContentToneMappingInfo t = {kCGToneMappingEXRGamma, CGEXRToneMappingGammaGetDefaultOptions()};
        CGContextSetContentToneMappingInfo(c, t);
        CGContextSaveGState(c);
        CGContextSetContentToneMappingInfo(c, (CGContentToneMappingInfo){kCGToneMappingNone, NULL});
        printf(" tone %d", CGContextGetContentToneMappingInfo(c).method);
        CGContextRestoreGState(c);
        t = CGContextGetContentToneMappingInfo(c);
        printf(" %d %d\n", t.method, t.options != NULL);
    }
}

#pragma mark - Adaptive contexts

static void adaptive(const char *name, NSDictionary *aux, bool provide, void (^draw)(CGContextRef))
{
    printf("adaptive %s\n", name);
    CGContextRef c = CGBitmapContextCreateAdaptive(10, 6, (CFDictionaryRef)aux,
        ^bool(const CGContentInfo *ci, CGBitmapParameters *p) {
            CFStringRef cs = CGColorSpaceCopyName(p->colorSpace);
            printf("  resolve deepest %u models %u wide %d transparent %d headroom %g\n", ci->deepestImageComponent,
                   ci->contentColorModels, ci->hasWideGamut, ci->hasTransparency, ci->largestContentHeadroom);
            printf("    %zux%zu %zu %zu component %u layout %u format %u %s premultiplied %d order %ld headroom %g\n",
                   p->width, p->height, p->bytesPerPixel, p->alignedBytesPerRow, p->component, p->layout, p->format,
                   [(id)cs UTF8String], p->hasPremultipliedAlpha, (long)p->byteOrder, p->edrTargetHeadroom);
            return true;
        },
        ^CGRenderingBufferProviderRef(const CGContentInfo *ci, const CGBitmapParameters *p) {
            size_t n = p->alignedBytesPerRow * p->height;
            printf("  allocate %zu\n", n);
            return provide ? CGRenderingBufferProviderCreateWithCFData((CFMutableDataRef)[NSMutableData dataWithLength:n])
                           : NULL;
        },
        ^(CGRenderingBufferProviderRef r, const CGContentInfo *ci, const CGBitmapParameters *p) { puts("  free"); },
        ^(CFErrorRef e, const CGContentInfo *ci, const CGBitmapParameters *p) {
            printf("  error %s %ld\n", [(id)CFErrorGetDomain(e) UTF8String], CFErrorGetCode(e));
        });
    draw(c);
    CGImageRef im = CGBitmapContextCreateImage(c);
    printf("  image %d %zu %zu %u\n", im != NULL, CGImageGetBitsPerComponent(im), CGImageGetBitsPerPixel(im),
           CGImageGetBitmapInfo(im));
    CGContextRelease(c);
    puts("  released");
    CGImageRelease(im);
}

static void fill(CGContextRef c, CGColorRef color)
{
    CGContextSetFillColorWithColor(c, color);
    CGContextFillRect(c, CGRectMake(1, 1, 4, 4));
}

static void adaptive_contexts(void)
{
    char *buffer = malloc(64);
    CGRenderingBufferProviderRef r = CGRenderingBufferProviderCreate(buffer, 64,
        ^void *(void *info) { puts("lock"); return info; }, ^(void *info, void *p) { puts("unlock"); },
        ^(void *info) { puts("release"); free(info); });
    printf("provider %zu %d\n", CGRenderingBufferProviderGetSize(r), CGRenderingBufferLockBytePtr(r) == buffer);
    CGRenderingBufferUnlockBytePtr(r);
    CFRelease(r);
    adaptive("gray", nil, true, ^(CGContextRef c) { fill(c, CGColorCreateGenericGray(.5, 1)); });
    adaptive("red", nil, true, ^(CGContextRef c) { fill(c, CGColorCreateSRGB(1, 0, 0, 1)); });
    adaptive("translucent", nil, true, ^(CGContextRef c) { fill(c, CGColorCreateSRGB(1, 0, 0, .5)); });
    adaptive("wide", nil, true, ^(CGContextRef c) {
        fill(c, CGColorCreate(space(kCGColorSpaceDisplayP3), (CGFloat[]){1, 0, 0, 1}));
    });
    adaptive("hdr", nil, true, ^(CGContextRef c) {
        fill(c, CGColorCreateWithContentHeadroom(4, space(kCGColorSpaceExtendedLinearSRGB), 4, 1, 1, 1));
    });
    adaptive("no buffer", nil, false, ^(CGContextRef c) { fill(c, CGColorCreateSRGB(1, 0, 0, 1)); });
    printf("empty size %d\n", CGBitmapContextCreateAdaptive(0, 6, NULL, NULL, NULL, NULL, NULL) != NULL);
}

#pragma mark - Paths

static void element(void *info, const CGPathElement *e)
{
    static const int points[] = {1, 1, 2, 3, 0};
    printf(" %c", "MLQCZ"[e->type]);
    for (int k = 0; k < points[e->type]; k++)  // (curve crossings to a tenth)
        printf(" %g,%g", round(e->points[k].x * 10) / 10 + 0., round(e->points[k].y * 10) / 10 + 0.);
}
static void path(const char *label, CGPathRef p)
{
    printf("%s:", label);
    if (p)
        CGPathApply(p, NULL, element);
    puts(p ? "" : " NULL");
}

static void paths(void)
{
    CGMutablePathRef line = CGPathCreateMutable(), nested = CGPathCreateMutable();
    CGPathMoveToPoint(line, NULL, -5, 5);
    CGPathAddLineToPoint(line, NULL, 25, 5);
    CGPathRef box = CGPathCreateWithRect(CGRectMake(0, 0, 10, 10), NULL);
    CGPathRef corner = CGPathCreateWithRect(CGRectMake(5, 5, 10, 10), NULL);
    CGPathRef away = CGPathCreateWithRect(CGRectMake(20, 0, 10, 10), NULL);
    path("line in box", CGPathCreateCopyOfLineByIntersectingPath(line, box, false));
    path("line out of box", CGPathCreateCopyOfLineBySubtractingPath(line, box, false));
    path("box in box", CGPathCreateCopyOfLineByIntersectingPath(corner, box, false));
    path("box out of box", CGPathCreateCopyOfLineBySubtractingPath(corner, box, false));
    path("apart in", CGPathCreateCopyOfLineByIntersectingPath(away, box, false));
    path("apart out", CGPathCreateCopyOfLineBySubtractingPath(away, box, false));
    path("NULL", CGPathCreateCopyOfLineByIntersectingPath(NULL, box, false));
    // components: their starting points and order differ, so by bounds and what they hold
    CGPathAddRect(nested, NULL, CGRectMake(0, 0, 30, 30));
    CGPathAddRect(nested, NULL, CGRectMake(10, 10, 10, 10));
    CGPathAddRect(nested, NULL, CGRectMake(50, 0, 5, 5));
    CGPathAddRect(nested, NULL, CGRectMake(13, 13, 3, 3));
    for (int even_odd = 0; even_odd < 2; even_odd++) {
        NSMutableArray *lines = [NSMutableArray array];
        for (id p in [(NSArray *)CGPathCreateSeparateComponents(nested, even_odd) autorelease])
            [lines addObject:[NSString stringWithFormat:@"%@ %d", NSStringFromRect(CGPathGetBoundingBox((CGPathRef)p)),
                              CGPathContainsPoint((CGPathRef)p, NULL, CGPointMake(11, 11), even_odd)]];
        [lines sortUsingSelector:@selector(compare:)];
        printf("components %s\n", [[lines componentsJoinedByString:@"; "] UTF8String]);
    }
    printf("components NULL %d\n", CGPathCreateSeparateComponents(NULL, false) != NULL);
}

#pragma mark - Tagged PDF

static CGContextRef pdf(NSMutableData *data)
{
    CGRect box = CGRectMake(0, 0, 200, 200);
    return CGPDFContextCreate(CGDataConsumerCreateWithCFData((CFMutableDataRef)data), &box, NULL);
}

static void structure(CGPDFDictionaryRef e, int depth, CGPDFDictionaryRef *pages, size_t page_count)
{
    const char *type = "?";
    CGPDFDictionaryRef page = NULL;
    CGPDFDictionaryGetName(e, "S", &type);
    printf("%*s%s", 2 * depth, "", type);
    if (CGPDFDictionaryGetDictionary(e, "Pg", &page))
        for (size_t k = 0; k < page_count; k++)
            if (pages[k] == page)
                printf(" page %zu", k + 1);
    for (const char **key = (const char *[]){"T", "Lang", "Alt", "ActualText", NULL}; *key; key++) {
        CGPDFStringRef s = NULL;
        if (CGPDFDictionaryGetString(e, *key, &s))
            printf(" %s=%s", *key, [(NSString *)CGPDFStringCopyTextString(s) UTF8String]);
    }
    CGPDFArrayRef kids = NULL;
    CGPDFInteger content = 0;
    if (CGPDFDictionaryGetInteger(e, "K", &content))
        printf(" content %ld", content);
    puts("");
    CGPDFDictionaryRef kid = NULL;
    if (CGPDFDictionaryGetArray(e, "K", &kids))
        for (size_t k = 0; k < CGPDFArrayGetCount(kids); k++)
            if (CGPDFArrayGetDictionary(kids, k, &kid))
                structure(kid, depth + 1, pages, page_count);
}

static void begin_marked(CGPDFScannerRef s, void *info)
{
    CGPDFDictionaryRef d = NULL;
    CGPDFInteger content = -1;
    const char *tag = "?";
    CGPDFScannerPopDictionary(s, &d);
    CGPDFScannerPopName(s, &tag);
    CGPDFDictionaryGetInteger(d, "MCID", &content);
    printf(" %s%ld(", tag, content);
}
static void end_marked(CGPDFScannerRef s, void *info) { printf(")"); }
static void rectangle(CGPDFScannerRef s, void *info)
{
    CGPDFReal v[4] = {0};
    for (int k = 4; k-- > 0;)
        CGPDFScannerPopNumber(s, &v[k]);
    if (v[2] == 5)  // the test's own, not a clip
        printf(" r%g", v[0]);
}

static void show_tags(const char *label, NSData *data)
{
    printf("tags: %s\n", label);
    CGPDFDocumentRef doc = CGPDFDocumentCreateWithProvider(CGDataProviderCreateWithCFData((CFDataRef)data));
    CGPDFDictionaryRef catalog = CGPDFDocumentGetCatalog(doc), info = NULL, root = NULL, top = NULL;
    CGPDFBoolean marked = false;
    if (CGPDFDictionaryGetDictionary(catalog, "MarkInfo", &info))
        CGPDFDictionaryGetBoolean(info, "Marked", &marked);
    printf("  marked %d\n", marked);
    size_t n = CGPDFDocumentGetNumberOfPages(doc);
    CGPDFDictionaryRef pages[8];
    CGPDFOperatorTableRef table = CGPDFOperatorTableCreate();
    CGPDFOperatorTableSetCallback(table, "BDC", begin_marked);
    CGPDFOperatorTableSetCallback(table, "EMC", end_marked);
    CGPDFOperatorTableSetCallback(table, "re", rectangle);
    for (size_t k = 0; k < n; k++) {
        CGPDFPageRef page = CGPDFDocumentGetPage(doc, k + 1);
        pages[k] = CGPDFPageGetDictionary(page);
        printf("  content:");
        CGPDFScannerScan(CGPDFScannerCreate(CGPDFContentStreamCreateWithPage(page), table, NULL));
        puts("");
    }
    if (CGPDFDictionaryGetDictionary(catalog, "StructTreeRoot", &root) && CGPDFDictionaryGetDictionary(root, "K", &top))
        structure(top, 1, pages, n);
}

static void square(CGContextRef c, CGFloat at) { CGContextFillRect(c, CGRectMake(at, at, 5, 5)); }

static void tagged_pdf(void)
{
    NSMutableData *data = [NSMutableData data];
    CGContextRef c = pdf(data);
    CGPDFContextBeginTag(c, CGPDFTagTypeDocument, NULL);  // outside a page: ignored
    CGPDFContextBeginPage(c, NULL);
    CGPDFContextBeginTag(c, CGPDFTagTypeSection, (CFDictionaryRef)@{(id)kCGPDFTagPropertyTitleText: @"Séction"});
    CGPDFContextBeginTag(c, CGPDFTagTypeHeader1, (CFDictionaryRef)@{(id)kCGPDFTagPropertyActualText: @"Heading",
                                                                    (id)kCGPDFTagPropertyLanguageText: @"en-US"});
    square(c, 1);
    CGPDFContextEndTag(c);
    square(c, 2);
    CGPDFContextBeginTag(c, CGPDFTagTypeFigure, (CFDictionaryRef)@{(id)kCGPDFTagPropertyAlternativeText: @"A box"});
    CGContextSaveGState(c);
    CGContextClipToRect(c, CGRectMake(0, 0, 9, 9));
    CGContextTranslateCTM(c, 0, 1);
    CGPDFContextBeginTag(c, CGPDFTagTypeSpan, NULL);  // clipped and moved
    square(c, 3);
    CGContextRestoreGState(c);
    square(c, 4);
    CGPDFContextEndTag(c);
    CGPDFContextEndTag(c);
    CGPDFContextEndTag(c);
    CGPDFContextEndPage(c);
    CGPDFContextBeginPage(c, NULL);
    CGPDFContextBeginTag(c, CGPDFTagTypeParagraph, NULL);
    CGPDFContextEndTag(c);
    CGPDFContextBeginTag(c, CGPDFTagTypeList, NULL);
    CGPDFContextBeginTag(c, CGPDFTagTypeListItem, NULL);
    square(c, 5);
    CGPDFContextEndTag(c);
    CGPDFContextEndTag(c);
    CGPDFContextEndTag(c);  // one too many
    square(c, 6);
    CGPDFContextEndPage(c);
    CGPDFContextClose(c);
    show_tags("nested", data);

    data = [NSMutableData data];
    c = pdf(data);
    CGPDFContextBeginPage(c, NULL);
    CGContextBeginTransparencyLayer(c, NULL);
    CGPDFContextBeginTag(c, CGPDFTagTypeParagraph, NULL);
    square(c, 1);
    CGPDFContextEndTag(c);
    CGContextEndTransparencyLayer(c);
    CGPDFContextEndPage(c);
    CGPDFContextClose(c);
    show_tags("in a layer", data);

    data = [NSMutableData data];
    c = pdf(data);
    CGPDFContextBeginPage(c, NULL);
    square(c, 1);
    CGPDFContextEndPage(c);
    CGPDFContextClose(c);
    show_tags("none", data);
    for (int type = 100; type <= 800; type++)
        if (CGPDFTagTypeGetName((CGPDFTagType)type))
            printf(" %d%s", type, CGPDFTagTypeGetName((CGPDFTagType)type));
    puts("");
}

#pragma mark - Private classes

// Every class here is a plain value: a CGVirtualDisplay itself is never made on the host.
@interface NSObject (FinchCoreGraphicsPrivate)
- (id)initWithWidth:(unsigned)w height:(unsigned)h refreshRate:(double)r;
- (id)initWithBitmapContext:(CGContextRef)c;
- (CGImageRef)createImageWithData:(NSData *)data;
@end

static void private_classes(void)
{
    id d = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    printf("descriptor %s\n", [[[d valueForKey:@"displayInfo"] description] UTF8String]);
    [d setValue:@5 forKey:@"vendorID"];
    [d setValue:@7 forKey:@"serialNum"];
    [d setValue:@"Screen" forKey:@"name"];
    [d setValue:@800 forKey:@"maxPixelsWide"];
    [d setValue:[NSValue valueWithPoint:NSMakePoint(.5, .25)] forKey:@"redPrimary"];
    printf("%s\n", [[[d dictionaryWithValuesForKeys:@[@"vendorID", @"productID", @"serialNumber", @"name", @"maxPixelsWide",
                                                      @"redPrimary"]] description] UTF8String]);
    id m = [[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:1920 height:1080 refreshRate:60];
    printf("mode %s\n", [[[m dictionaryWithValuesForKeys:@[@"width", @"height", @"refreshRate"]] description] UTF8String]);
    id s = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
    NSArray *keys = @[@"modes", @"hiDPI", @"rotation", @"refreshDeadline", @"isReference"];
    printf("settings %s\n", [[[s dictionaryWithValuesForKeys:keys] description] UTF8String]);
    [s setValue:@[m] forKey:@"modes"];
    [s setValue:@1 forKey:@"hiDPI"];
    printf("settings %lu %s\n", [[s valueForKey:@"modes"] count], [[[s valueForKey:@"hiDPI"] description] UTF8String]);

    Class format_class = NSClassFromString(@"CGBitmapFormat");
    for (id name in @[(id)kCGColorSpaceSRGB, (id)kCGColorSpaceDisplayP3, (id)kCGColorSpaceGenericRGBLinear]) {
        CGContextRef c = CGBitmapContextCreate(NULL, 3, 2, 8, 32, space((CFStringRef)name),
                                               (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        id format = [[format_class alloc] initWithBitmapContext:c];
        NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:format requiringSecureCoding:YES error:NULL];
        id back = [NSKeyedUnarchiver unarchivedObjectOfClass:format_class fromData:archive error:NULL];
        NSArray *fields = @[@"width", @"height", @"bitsPerComponent", @"bitsPerPixel", @"bytesPerRow", @"bitmapInfo"];
        printf("format %s\n", [[[[back dictionaryWithValuesForKeys:fields] description]
                                stringByReplacingOccurrencesOfString:@"\n" withString:@""] UTF8String]);
        CGImageRef im = [back createImageWithData:[NSData dataWithBytes:CGBitmapContextGetData(c) length:64]];
        printf("  image %zu %zu same space %d short %d\n", CGImageGetWidth(im), CGImageGetBytesPerRow(im),
               CFEqual(CGImageGetColorSpace(im), space((CFStringRef)name)),
               [back createImageWithData:[NSMutableData dataWithLength:20]] != NULL);
    }
}

int main(void)
{
    Dl_info image;
    dladdr((void *)CGContextGetTypeID, &image);
    printf("CoreGraphics API: %s\n", image.dli_fname);
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        displays();
        conversion();
        hdr_images();
        tone_mapped_draws();
        context_state();
        adaptive_contexts();
        paths();
        tagged_pdf();
        private_classes();
    }
    return 0;
}
