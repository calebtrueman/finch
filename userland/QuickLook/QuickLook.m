/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * QuickLook: thumbnails of files, Finch's own (Apple's makes them with generator
 * plug-ins; Finch's draws the common kinds itself). An image is scaled down through
 * ImageIO; a PDF shows its first page; plain text and source code show their first lines
 * on a page; anything else (or with the icon mode option) shows its icon from
 * IconServices. FinchQuickLookThumbnail is shared with QuickLookThumbnailing and
 * QuickLookUI.
 */
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <os/lock.h>

#define QL_EXPORT __attribute__((visibility("default")))

QL_EXPORT const CFStringRef kQLThumbnailOptionIconModeKey = CFSTR("IconMode");
QL_EXPORT const CFStringRef kQLThumbnailOptionScaleFactorKey = CFSTR("QLThumbnailOptionScaleFactor");
QL_EXPORT const CFStringRef kQLThumbnailOptionContentTypeUTI = CFSTR("ContentTypeUTI");
QL_EXPORT NSString *const QLSeamlessOpeningDisplayStateContentsEDRStrengthKey = @"DisplayStateContentsEDRStrength";
QL_EXPORT NSString *const QLSeamlessOpeningDisplayStatePageKey = @"DisplayStatePage";
QL_EXPORT NSString *const QLSeamlessOpeningDisplayStatePasswordKey = @"DisplayStatePassword";
QL_EXPORT NSString *const QLSeamlessOpeningDisplayStateScreenFrameKey = @"DisplayStateScreenFrame";
QL_EXPORT NSString *const QLSeamlessOpeningDisplayStateTimeKey = @"DisplayStateTime";

static CGContextRef
bitmap(size_t w, size_t h)
{
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
    CGColorSpaceRelease(cs);
    return c;
}

static CGImageRef
image_thumbnail(NSURL *url, size_t maxPixels)
{
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!src)
        return NULL;
    NSDictionary *o = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize : @(maxPixels),
        (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
    };
    CGImageRef im = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)o);
    CFRelease(src);
    return im;
}

/* A page: white, with a hairline edge; the content drawn into its inset by `draw`. */
static CGImageRef
page(CGSize pixels, void (^draw)(CGContextRef c, CGRect content))
{
    CGContextRef c = bitmap((size_t)pixels.width, (size_t)pixels.height);
    if (!c)
        return NULL;
    CGRect r = CGRectMake(0, 0, pixels.width, pixels.height);
    CGContextSetRGBFillColor(c, 1, 1, 1, 1);
    CGContextFillRect(c, r);
    CGContextSetRGBStrokeColor(c, 0.75, 0.76, 0.78, 1);
    CGContextSetLineWidth(c, MAX(1, pixels.width / 256));
    CGContextStrokeRect(c, CGRectInset(r, 0.5, 0.5));
    draw(c, CGRectInset(r, pixels.width * 0.07, pixels.height * 0.06));
    CGImageRef im = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return im;
}

static CGImageRef
pdf_thumbnail(NSURL *url, size_t maxPixels)
{
    CGPDFDocumentRef doc = CGPDFDocumentCreateWithURL((__bridge CFURLRef)url);
    CGPDFPageRef p = doc ? CGPDFDocumentGetPage(doc, 1) : NULL;
    if (!p) {
        CGPDFDocumentRelease(doc);
        return NULL;
    }
    CGRect box = CGPDFPageGetBoxRect(p, kCGPDFCropBox);
    double s = (double)maxPixels / MAX(box.size.width, box.size.height);
    CGSize px = CGSizeMake(MAX(1, round(box.size.width * s)), MAX(1, round(box.size.height * s)));
    CGImageRef im = page(px, ^(CGContextRef c, CGRect content) {
        CGContextSaveGState(c);
        CGContextConcatCTM(c, CGPDFPageGetDrawingTransform(p, kCGPDFCropBox, CGRectMake(0, 0, px.width, px.height), 0, true));
        CGContextDrawPDFPage(c, p);
        CGContextRestoreGState(c);
    });
    CGPDFDocumentRelease(doc);
    return im;
}

/* The first lines of a text file, on a page in proportion to a letter sheet. */
static CGImageRef
text_thumbnail(NSURL *url, size_t maxPixels)
{
    NSData *d = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:NULL];
    if (!d)
        return NULL;
    NSString *s = [[NSString alloc] initWithData:[d subdataWithRange:NSMakeRange(0, MIN(d.length, (NSUInteger)4096))]
                                        encoding:NSUTF8StringEncoding];
    if (!s)
        s = [[NSString alloc] initWithData:[d subdataWithRange:NSMakeRange(0, MIN(d.length, (NSUInteger)4096))]
                                  encoding:NSISOLatin1StringEncoding];
    if (!s)
        return NULL;
    CGSize px = CGSizeMake(round(maxPixels * 0.77), maxPixels);
    return page(px, ^(CGContextRef c, CGRect content) {
        CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontUserFixedPitch, MAX(4, px.height / 40), NULL);
        CGColorRef ink = CGColorCreateSRGB(0.15, 0.15, 0.15, 1);
        NSDictionary *a = @{(id)kCTFontAttributeName : (__bridge id)font, (id)kCTForegroundColorAttributeName : (__bridge id)ink};
        NSAttributedString *as = [[NSAttributedString alloc] initWithString:s attributes:a];
        CTFramesetterRef fs = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)as);
        CGPathRef path = CGPathCreateWithRect(content, NULL);
        CTFrameRef frame = CTFramesetterCreateFrame(fs, CFRangeMake(0, 0), path, NULL);
        CTFrameDraw(frame, c);
        CFRelease(frame);
        CGPathRelease(path);
        CFRelease(fs);
        CGColorRelease(ink);
        if (font)
            CFRelease(font);
    });
}

/* The file's icon from IconServices, at the pixel size. */
static CGImageRef
icon_thumbnail(NSURL *url, size_t maxPixels)
{
    static Class iconClass, descClass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_LAZY);
        iconClass = NSClassFromString(@"ISIcon");
        descClass = NSClassFromString(@"ISImageDescriptor");
    });
    if (!iconClass || !descClass)
        return NULL;
    id icon = ((id(*)(id, SEL, id))objc_msgSend)([iconClass alloc], sel_registerName("initWithURL:"), url);
    id d = ((id(*)(id, SEL, CGSize, double))objc_msgSend)([descClass alloc], sel_registerName("initWithSize:scale:"),
                                                          CGSizeMake(maxPixels, maxPixels), 1);
    CGImageRef im = ((CGImageRef(*)(id, SEL, id))objc_msgSend)(icon, sel_registerName("CGImageForDescriptor:"), d);
    return im ? CGImageRetain(im) : NULL;
}

/* The thumbnail of a file, no larger than maxPixels on its longer side (+1). iconMode:
   the icon, whatever the file is. */
/* (SPI for QuickLookThumbnailing and QuickLookUI) */
QL_EXPORT CGImageRef
FinchQuickLookThumbnail(NSURL *url, size_t maxPixels, BOOL iconMode, BOOL *isIcon)
{
    if (isIcon)
        *isIcon = NO;
    if (!url || maxPixels < 1)
        return NULL;
    if (!iconMode) {
        UTType *t = nil;
        [url getResourceValue:&t forKey:NSURLContentTypeKey error:NULL];
        if (!t)
            t = [UTType typeWithFilenameExtension:url.pathExtension];
        CGImageRef im = NULL;
        if ([t conformsToType:UTTypePDF])
            im = pdf_thumbnail(url, maxPixels);
        else if ([t conformsToType:UTTypeImage])
            im = image_thumbnail(url, maxPixels);
        else if ([t conformsToType:UTTypePlainText] || [t conformsToType:UTTypeSourceCode] || [t conformsToType:UTTypeJSON] ||
                 [t conformsToType:UTTypeXML])
            im = text_thumbnail(url, maxPixels);
        if (im)
            return im;
    }
    if (isIcon)
        *isIcon = YES;
    return icon_thumbnail(url, maxPixels);
}

/* A document's thumbnail for the C calls, whose maxSize is in points, scaled by the
   options' scale factor: NULL for what only has an icon. In icon mode the thumbnail sits in
   the middle of a square, with a margin of 6% for its shadow and edge; `content` is then
   where. */
static CGImageRef
document_thumbnail(NSURL *url, CGSize maxSize, NSDictionary *o, CGRect *content)
{
    double scale = [o[(__bridge NSString *)kQLThumbnailOptionScaleFactorKey] doubleValue];
    if (scale <= 0)
        scale = 1;
    size_t side = (size_t)lround(MAX(maxSize.width, maxSize.height) * scale);
    if (side < 1)
        return NULL;
    BOOL framed = [o[(__bridge NSString *)kQLThumbnailOptionIconModeKey] boolValue], icon = NO;
    size_t px = framed ? MAX(1, (size_t)lround(side * 0.88)) : side;
    CGImageRef im = FinchQuickLookThumbnail(url, px, NO, &icon);
    if (icon) {
        CGImageRelease(im);
        return NULL;
    }
    if (!im || !framed)
        return im;
    CGContextRef c = bitmap(side, side);
    CGRect r = CGRectMake(0, 0, CGImageGetWidth(im), CGImageGetHeight(im));
    r.origin = CGPointMake(floor((side - r.size.width) / 2), floor((side - r.size.height) / 2));
    if (c) {
        CGContextSaveGState(c);
        CGContextSetShadow(c, CGSizeMake(0, -(double)side / 100), (double)side / 50);
        CGContextSetRGBFillColor(c, 1, 1, 1, 1);
        CGContextFillRect(c, r);
        CGContextRestoreGState(c);
        CGContextDrawImage(c, r, im);
        CGImageRelease(im);
        im = CGBitmapContextCreateImage(c);
        CGContextRelease(c);
        if (content)
            *content = r;
    }
    return im;
}

QL_EXPORT CGImageRef
QLThumbnailImageCreate(CFAllocatorRef allocator, CFURLRef url, CGSize maxSize, CFDictionaryRef options)
{
    return document_thumbnail((__bridge NSURL *)url, maxSize, (__bridge NSDictionary *)options, NULL);
}

#pragma mark - QLThumbnail

/* CF's runtime class interface (CFRuntime.h, private to CF). */
typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef);
    CFTypeRef (*copy)(CFAllocatorRef, CFTypeRef);
    void (*finalize)(CFTypeRef);
    Boolean (*equal)(CFTypeRef, CFTypeRef);
    CFHashCode (*hash)(CFTypeRef);
    CFStringRef (*copyFormattingDesc)(CFTypeRef, CFDictionaryRef);
    CFStringRef (*copyDebugDesc)(CFTypeRef);
    void (*reclaim)(CFTypeRef);
    uint32_t (*refcount)(intptr_t, CFTypeRef);
    uintptr_t requiredAlignment;
} FinchCFRuntimeClass;
extern CFTypeID _CFRuntimeRegisterClass(const FinchCFRuntimeClass *cls);
extern CFTypeRef _CFRuntimeCreateInstance(CFAllocatorRef allocator, CFTypeID typeID, CFIndex extraBytes, unsigned char *category);

/* A thumbnail that can be made in the background: a CF object holding its request, and the
   image once it's made. Cancelling counts only while it is being made, as on macOS. */
typedef struct __QLThumbnail {
    uintptr_t isa;
    uint64_t info;
    CFURLRef url;
    CFDictionaryRef options;
    CGSize maxSize;
    os_unfair_lock lock;             /* the fields below */
    dispatch_group_t working;        /* while it's being made */
    bool made, cancelled;
    CGImageRef image;
    CGRect content;
} *QLThumbnailRef;

static void
thumbnail_finalize(CFTypeRef cf)
{
    QLThumbnailRef t = (QLThumbnailRef)cf;
    if (t->url)
        CFRelease(t->url);
    if (t->options)
        CFRelease(t->options);
    CGImageRelease(t->image);
    t->working = nil;
}

static CFStringRef
thumbnail_description(CFTypeRef cf)
{
    QLThumbnailRef t = (QLThumbnailRef)cf;
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("<QLThumbnail %p %@>"), cf, CFURLGetString(t->url));
}

QL_EXPORT CFTypeID
QLThumbnailGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        static const FinchCFRuntimeClass cls = {
            .className = "QLThumbnail",
            .finalize = thumbnail_finalize,
            .copyDebugDesc = thumbnail_description,
        };
        type = _CFRuntimeRegisterClass(&cls);
    });
    return type;
}

QL_EXPORT QLThumbnailRef
QLThumbnailCreate(CFAllocatorRef allocator, CFURLRef url, CGSize maxSize, CFDictionaryRef options)
{
    if (!url)
        return NULL;
    QLThumbnailRef t = (QLThumbnailRef)_CFRuntimeCreateInstance(allocator, QLThumbnailGetTypeID(),
                                                                sizeof(struct __QLThumbnail) - 2 * sizeof(uint64_t), NULL);
    if (!t)
        return NULL;
    t->url = CFRetain(url);
    t->options = options ? CFDictionaryCreateCopy(allocator, options) : NULL;
    t->maxSize = maxSize;
    t->lock = OS_UNFAIR_LOCK_INIT;
    return t;
}

QL_EXPORT CFURLRef
QLThumbnailCopyDocumentURL(QLThumbnailRef t)
{
    return CFRetain(t->url);
}

QL_EXPORT CGSize
QLThumbnailGetMaximumSize(QLThumbnailRef t)
{
    return t->maxSize;
}

QL_EXPORT CFDictionaryRef
QLThumbnailCopyOptions(QLThumbnailRef t)
{
    return t->options ? CFRetain(t->options) : NULL;
}

/* Take on making the image: true for the one caller that does, who then calls
   thumbnail_make. The others wait on `working`. */
static bool
thumbnail_begin(QLThumbnailRef t, dispatch_group_t *working)
{
    os_unfair_lock_lock(&t->lock);
    bool begin = !t->made && !t->working;
    if (begin) {
        t->working = dispatch_group_create();
        t->cancelled = false;
        dispatch_group_enter(t->working);
    }
    *working = t->working;
    os_unfair_lock_unlock(&t->lock);
    return begin;
}

static void
thumbnail_make(QLThumbnailRef t)
{
    CGRect content = CGRectZero;
    CGImageRef im = NULL;
    @autoreleasepool {
        im = document_thumbnail((__bridge NSURL *)t->url, t->maxSize, (__bridge NSDictionary *)t->options, &content);
    }
    os_unfair_lock_lock(&t->lock);
    dispatch_group_t working = t->working;
    t->working = nil;
    if (t->cancelled) {
        CGImageRelease(im);
    } else {
        t->image = im;
        t->content = content;
        t->made = true;
    }
    os_unfair_lock_unlock(&t->lock);
    dispatch_group_leave(working);
}

QL_EXPORT void
QLThumbnailDispatchAsync(QLThumbnailRef t, dispatch_queue_t queue, dispatch_block_t completion)
{
    dispatch_group_t working = nil;
    bool begin = thumbnail_begin(t, &working);
    CFRetain(t);
    if (begin)
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ thumbnail_make(t); });
    dispatch_block_t done = ^{
        if (completion)
            completion();
        CFRelease(t);
    };
    if (working)
        dispatch_group_notify(working, queue, done);
    else
        dispatch_async(queue, done);
}

QL_EXPORT CGImageRef
QLThumbnailCopyImage(QLThumbnailRef t)
{
    dispatch_group_t working = nil;
    if (thumbnail_begin(t, &working))
        thumbnail_make(t);
    else if (working)
        dispatch_group_wait(working, DISPATCH_TIME_FOREVER);
    os_unfair_lock_lock(&t->lock);
    CGImageRef im = CGImageRetain(t->image);
    os_unfair_lock_unlock(&t->lock);
    return im;
}

QL_EXPORT CGRect
QLThumbnailGetContentRect(QLThumbnailRef t)
{
    os_unfair_lock_lock(&t->lock);
    CGRect r = t->content;
    os_unfair_lock_unlock(&t->lock);
    return r;
}

QL_EXPORT void
QLThumbnailCancel(QLThumbnailRef t)
{
    os_unfair_lock_lock(&t->lock);
    if (t->working)
        t->cancelled = true;
    os_unfair_lock_unlock(&t->lock);
}

QL_EXPORT Boolean
QLThumbnailIsCancelled(QLThumbnailRef t)
{
    os_unfair_lock_lock(&t->lock);
    bool cancelled = t->cancelled;
    os_unfair_lock_unlock(&t->lock);
    return cancelled;
}
