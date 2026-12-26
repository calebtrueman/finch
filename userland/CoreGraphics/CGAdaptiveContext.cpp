/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Rendering buffer providers, and adaptive bitmap contexts: contexts whose layout is
 * chosen after they are drawn into, from what was drawn (CGBitmapContextCreateAdaptive).
 *
 * An adaptive context draws into a half-float surface in extended sRGB and notes the
 * colours and images used. Making an image, flushing or releasing it resolves the
 * layout (the client may change it), asks the client for a buffer and draws the surface
 * into it. The layouts, the callbacks' order and the errors are Apple's, as observed.
 */
#include "CGContextInternal.h"
#include "CGImageInternal.h"
#include <stdlib.h>
#include <string.h>

template <typename Block>
static Block
copy_block(Block b)
{
    return b ? (Block)Block_copy(b) : (Block) nullptr;
}

#pragma mark - Rendering buffer providers

struct CGRenderingBufferProvider {
    CGRuntimeBase base;
    void *info;
    size_t size;
    void *(^lock)(void *);
    void (^unlock)(void *, void *);
    void (^release)(void *);
    void *locked;
};

static void
provider_finalize(CFTypeRef cf)
{
    CGRenderingBufferProvider *p = (CGRenderingBufferProvider *)cf;
    if (p->release)
        p->release(p->info);
    Block_release(p->lock);
    if (p->unlock)
        Block_release(p->unlock);
    if (p->release)
        Block_release(p->release);
}

static const CGRuntimeClass provider_class = {
    0, "CGRenderingBufferProvider", NULL, NULL, provider_finalize, NULL, NULL, NULL, NULL, NULL, NULL, 0,
};
static CFTypeID provider_type;

CFTypeID
CGRenderingBufferProviderGetTypeID(void)
{
    return CGTypeRegister(&provider_class, &provider_type);
}

CGRenderingBufferProviderRef
CGRenderingBufferProviderCreate(void *info, size_t size, void *(^lockPointer)(void *info),
                                void (^unlockPointer)(void *info, void *pointer), void (^releaseInfo)(void *info))
{
    if (!lockPointer)
        return NULL;
    CGRenderingBufferProvider *p =
        (CGRenderingBufferProvider *)CGTypeCreateInstance(CGRenderingBufferProviderGetTypeID(), sizeof(CGRenderingBufferProvider));
    p->info = info;
    p->size = size;
    p->lock = Block_copy(lockPointer);
    p->unlock = copy_block(unlockPointer);
    p->release = copy_block(releaseInfo);
    return p;
}

CGRenderingBufferProviderRef
CGRenderingBufferProviderCreateWithCFData(CFMutableDataRef data)
{
    if (!data)
        return NULL;
    return CGRenderingBufferProviderCreate((void *)CFRetain(data), (size_t)CFDataGetLength(data),
                                           ^void *(void *info) { return CFDataGetMutableBytePtr((CFMutableDataRef)info); }, NULL,
                                           ^(void *info) { CFRelease(info); });
}

size_t CGRenderingBufferProviderGetSize(CGRenderingBufferProviderRef p) { return p ? p->size : 0; }

void *
CGRenderingBufferLockBytePtr(CGRenderingBufferProviderRef p)
{
    if (!p)
        return NULL;
    p->locked = p->lock(p->info);
    return p->locked;
}

void
CGRenderingBufferUnlockBytePtr(CGRenderingBufferProviderRef p)
{
    if (p && p->unlock && p->locked)
        p->unlock(p->info, p->locked);
    if (p)
        p->locked = NULL;
}

#pragma mark - Adaptive contexts

struct CGAdaptiveState {
    CGContentInfo content;
    CGComponent maximum;       /* kCGAdaptiveMaximumBitDepth, or unknown */
    bool (^resolve)(const CGContentInfo *, CGBitmapParameters *);
    CGRenderingBufferProviderRef (^allocate)(const CGContentInfo *, const CGBitmapParameters *);
    void (^free_buffer)(CGRenderingBufferProviderRef, const CGContentInfo *, const CGBitmapParameters *);
    void (^error)(CFErrorRef, const CGContentInfo *, const CGBitmapParameters *);
    /* what was last resolved */
    CGRenderingBufferProviderRef provider;
    CGContentInfo provider_content;
    uint8_t provider_parameters[sizeof(CGBitmapParameters)];  /* (its width and height are const) */
    CGColorSpaceRef provider_space;
    CGImageRef image;
    uint32_t generation;
};

static void
drop_buffer(CGAdaptiveState *a)
{
    CGImageRelease(a->image);
    a->image = NULL;
    if (a->provider) {
        if (a->free_buffer)
            a->free_buffer(a->provider, &a->provider_content, (const CGBitmapParameters *)a->provider_parameters);
        CFRelease(a->provider);
    }
    a->provider = NULL;
    CGColorSpaceRelease(a->provider_space);
    a->provider_space = NULL;
}

void
CGAdaptiveContextFinalize(CGContextRef c)
{
    CGAdaptiveState *a = c->adaptive;
    if (!a)
        return;
    drop_buffer(a);
    if (a->resolve)
        Block_release(a->resolve);
    if (a->allocate)
        Block_release(a->allocate);
    if (a->free_buffer)
        Block_release(a->free_buffer);
    if (a->error)
        Block_release(a->error);
    free(a);
}

/* What a colour or an image asks of the layout. */
void
CGAdaptiveContextNoteColor(CGContextRef c, CGColorSpaceRef space, CGFloat alpha, float headroom)
{
    CGContentInfo &i = c->adaptive->content;
    CGColorSpaceModel model = space ? CGColorSpaceGetModel(space) : kCGColorSpaceModelMonochrome;
    if (model == kCGColorSpaceModelRGB || model == kCGColorSpaceModelXYZ)
        i.contentColorModels = (CGColorModel)(i.contentColorModels | kCGColorModelRGB);
    else if (model == kCGColorSpaceModelCMYK)
        i.contentColorModels = (CGColorModel)(i.contentColorModels | kCGColorModelCMYK);
    else if (model == kCGColorSpaceModelLab)
        i.contentColorModels = (CGColorModel)(i.contentColorModels | kCGColorModelLab);
    else if (model == kCGColorSpaceModelDeviceN)
        i.contentColorModels = (CGColorModel)(i.contentColorModels | kCGColorModelDeviceN);
    if (space && (CGColorSpaceIsWideGamutRGB(space) || CGColorSpaceUsesExtendedRange(space) || model == kCGColorSpaceModelCMYK ||
                  model == kCGColorSpaceModelLab || model == kCGColorSpaceModelXYZ))
        i.hasWideGamut = true;
    if (alpha * CGContextState(c).alpha < 1)
        i.hasTransparency = true;
    if (headroom > i.largestContentHeadroom)
        i.largestContentHeadroom = headroom;
}

static CGComponent
component_of(size_t bits, CGBitmapInfo info)
{
    if (info & kCGBitmapFloatComponents)
        return bits == 16 ? kCGComponentFloat16Bit : kCGComponentFloat32Bit;
    return bits <= 8 ? kCGComponentInteger8Bit : bits == 10 ? kCGComponentInteger10Bit : bits == 16 ? kCGComponentInteger16Bit : kCGComponentInteger32Bit;
}

/* How deep a component is, to compare them by. */
static int
depth_rank(CGComponent k)
{
    switch (k) {
    case kCGComponentInteger8Bit: return 1;
    case kCGComponentInteger10Bit: return 2;
    case kCGComponentInteger16Bit: return 3;
    case kCGComponentFloat16Bit: return 4;
    case kCGComponentInteger32Bit: return 5;
    case kCGComponentFloat32Bit: return 6;
    default: return 0;
    }
}

void
CGAdaptiveContextNoteImage(CGContextRef c, CGImageRef image)
{
    if (image->is_mask) {
        CGColorRef fill = CGContextState(c).fill;
        CGAdaptiveContextNoteColor(c, CGColorGetColorSpace(fill), CGColorGetAlpha(fill), 1);
        c->adaptive->content.hasTransparency = true;
        return;
    }
    CGColorSpaceRef space = image->space;
    if (space && CGColorSpaceGetModel(space) == kCGColorSpaceModelIndexed)
        space = CGColorSpaceGetBaseColorSpace(space);
    CGImageAlphaInfo a = CGImageGetAlphaInfo(image);
    bool opaque = (a == kCGImageAlphaNone || a == kCGImageAlphaNoneSkipFirst || a == kCGImageAlphaNoneSkipLast) && !image->mask && !image->masking;
    bool gray = space && CGColorSpaceGetModel(space) == kCGColorSpaceModelMonochrome;
    CGAdaptiveContextNoteColor(c, space, opaque ? 1 : 0, gray ? 0 : CGImageGetContentHeadroom(image));
    CGContentInfo &i = c->adaptive->content;
    CGComponent k = component_of(image->bpc, image->info);
    if (depth_rank(k) > depth_rank(i.deepestImageComponent))
        i.deepestImageComponent = k;
}

static size_t
component_bits(CGComponent k)
{
    switch (k) {
    case kCGComponentInteger8Bit: return 8;
    case kCGComponentInteger10Bit: return 10;
    case kCGComponentInteger16Bit:
    case kCGComponentFloat16Bit: return 16;
    case kCGComponentInteger32Bit:
    case kCGComponentFloat32Bit: return 32;
    default: return 0;
    }
}

/* The layout Apple's proposes for some content. */
static void
propose(CGAdaptiveState *a, CGBitmapParameters *p)
{
    const CGContentInfo &i = a->content;
    bool gray = !(i.contentColorModels & ~(uint32_t)kCGColorModelGray) && !i.hasWideGamut;
    bool hdr = i.largestContentHeadroom > 1, deep = (hdr || i.hasWideGamut);
    CFStringRef space = gray ? kCGColorSpaceGenericGrayGamma2_2
                        : hdr ? kCGColorSpaceExtendedLinearDisplayP3
                        : deep ? kCGColorSpaceExtendedSRGB
                               : kCGColorSpaceSRGB;
    p->component = deep ? kCGComponentFloat16Bit : kCGComponentInteger8Bit;
    if (a->maximum != kCGComponentUnknown && depth_rank(a->maximum) < depth_rank(p->component))
        p->component = a->maximum;
    size_t bytes = component_bits(p->component) / 8;
    bool image = i.deepestImageComponent != kCGComponentUnknown;
    p->hasPremultipliedAlpha = i.hasTransparency;
    p->format = kCGImagePixelFormatPacked;
    if (gray) {
        p->layout = i.hasTransparency ? kCGBitmapLayoutGrayAlpha : kCGBitmapLayoutGray;
        p->bytesPerPixel = bytes * (i.hasTransparency ? 2 : 1);
        p->byteOrder = CFByteOrderUnknown;
    } else {
        p->layout = !i.hasTransparency ? kCGBitmapLayoutRGBX : image && bytes == 1 ? kCGBitmapLayoutBGRA : kCGBitmapLayoutRGBA;
        p->bytesPerPixel = bytes * 4;
        p->byteOrder = bytes > 1 || (i.hasTransparency && !image) ? CFByteOrderLittleEndian : CFByteOrderUnknown;
    }
    p->alignedBytesPerRow = (p->width * p->bytesPerPixel + 31) & ~(size_t)31;
    p->colorSpace = CGColorSpaceCreateWithName(space);
    p->edrTargetHeadroom = i.largestContentHeadroom;
}

/* The bitmap info of a layout, or false for one there is none for. */
static bool
bitmap_info(const CGBitmapParameters *p, uint32_t *out)
{
    size_t bits = component_bits(p->component);
    if (!bits || bits == 10)
        return false;
    uint32_t info = 0;
    bool swap = false, premultiplied = p->hasPremultipliedAlpha;
    uint32_t last = premultiplied ? kCGImageAlphaPremultipliedLast : kCGImageAlphaLast;
    uint32_t first = premultiplied ? kCGImageAlphaPremultipliedFirst : kCGImageAlphaFirst;
    switch (p->layout) {
    case kCGBitmapLayoutAlphaOnly: info = kCGImageAlphaOnly; break;
    case kCGBitmapLayoutGray:
    case kCGBitmapLayoutCMYK: info = kCGImageAlphaNone; break;
    case kCGBitmapLayoutGrayAlpha:
    case kCGBitmapLayoutRGBA: info = last; break;
    case kCGBitmapLayoutARGB: info = first; break;
    case kCGBitmapLayoutRGBX: info = kCGImageAlphaNoneSkipLast; break;
    case kCGBitmapLayoutXRGB: info = kCGImageAlphaNoneSkipFirst; break;
    case kCGBitmapLayoutBGRA: info = first; swap = true; break;
    case kCGBitmapLayoutBGRX: info = kCGImageAlphaNoneSkipFirst; swap = true; break;
    case kCGBitmapLayoutABGR: info = last; swap = true; break;
    case kCGBitmapLayoutXBGR: info = kCGImageAlphaNoneSkipLast; swap = true; break;
    default: return false;
    }
    if (swap && bits != 8)
        return false;
    if (swap)
        info |= kCGBitmapByteOrder32Little;
    else if (bits == 16)
        info |= p->byteOrder == CFByteOrderLittleEndian ? kCGBitmapByteOrder16Little : p->byteOrder == CFByteOrderBigEndian ? kCGBitmapByteOrder16Big : 0;
    else if (bits == 32)
        info |= p->byteOrder == CFByteOrderLittleEndian ? kCGBitmapByteOrder32Little : p->byteOrder == CFByteOrderBigEndian ? kCGBitmapByteOrder32Big : 0;
    if (p->component == kCGComponentFloat16Bit || p->component == kCGComponentFloat32Bit)
        info |= kCGBitmapFloatComponents;
    *out = info;
    return true;
}

static void
report(CGAdaptiveState *a, CFIndex code, CFStringRef text, const CGBitmapParameters *p)
{
    if (!a->error)
        return;
    CFStringRef key = CFSTR("NSDescription");
    CFErrorRef e = CFErrorCreateWithUserInfoKeysAndValues(NULL, CFSTR("CGAdaptiveBitmapContextDomain"), code, (const void *const *)&key,
                                                          (const void *const *)&text, 1);
    a->error(e, &a->content, p);
    CFRelease(e);
}

/* The bitmap for what is drawn now, with the client's buffer behind it; its image, or NULL. */
static CGImageRef
resolve(CGContextRef c)
{
    CGAdaptiveState *a = c->adaptive;
    uint32_t generation = (*c->surface)->generationID();
    if (a->image && a->generation == generation)
        return a->image;
    drop_buffer(a);
    CGBitmapParameters proposal = {.width = c->width, .height = c->height};
    propose(a, &proposal);
    CGColorSpaceRef made = proposal.colorSpace;
    CGBitmapParameters changed = proposal;
    /* (true keeps the proposal, whatever was changed) */
    const CGBitmapParameters *p = &proposal;
    if (a->resolve && !a->resolve(&a->content, &changed))
        p = &changed;
    CGRenderingBufferProviderRef provider = NULL;
    if (a->allocate) {
        provider = a->allocate(&a->content, p);
        if (!provider) {
            report(a, -3, CFSTR("allocate callback returned NULL CGBufferProviderRef"), p);
            CGColorSpaceRelease(made);
            return NULL;
        }
    }
    a->provider = provider;
    a->provider_content = a->content;
    memcpy(a->provider_parameters, p, sizeof *p);
    a->provider_space = CGColorSpaceRetain(p->colorSpace);
    a->generation = generation;
    uint32_t info;
    CGContextRef bitmap = NULL;
    void *bytes = NULL;
    if (bitmap_info(p, &info) && (!provider || (p->alignedBytesPerRow && CGRenderingBufferProviderGetSize(provider) / p->alignedBytesPerRow >= p->height))) {
        bytes = provider ? CGRenderingBufferLockBytePtr(provider) : NULL;
        if (bytes || !provider)
            bitmap = CGBitmapContextCreate(bytes, p->width, p->height, component_bits(p->component), p->alignedBytesPerRow, p->colorSpace,
                                           (CGBitmapInfo)info);
    }
    if (bitmap) {
        CGRect all = CGRectMake(0, 0, (CGFloat)c->width, (CGFloat)c->height);
        CGContextClearRect(bitmap, all);
        CGContextSetInterpolationQuality(bitmap, kCGInterpolationNone);
        CGContextDrawSkImage(bitmap, all, NULL, (*c->surface)->makeImageSnapshot(), false);
        a->image = CGBitmapContextCreateImage(bitmap);
        CGContextRelease(bitmap);
    } else {
        report(a, -2, CFSTR("Failed to create bitmap context when using provided CGBitmapParameters"), p);
    }
    if (bytes)
        CGRenderingBufferUnlockBytePtr(provider);
    CGColorSpaceRelease(made);
    return a->image;
}

CGImageRef CGAdaptiveContextCreateImage(CGContextRef c) { return CGImageRetain(resolve(c)); }
void CGAdaptiveContextFlush(CGContextRef c) { resolve(c); }

CGContextRef
CGBitmapContextCreateAdaptive(size_t width, size_t height, CFDictionaryRef auxiliaryInfo,
                              bool (^onResolve)(const CGContentInfo *, CGBitmapParameters *),
                              CGRenderingBufferProviderRef (^onAllocate)(const CGContentInfo *, const CGBitmapParameters *),
                              void (^onFree)(CGRenderingBufferProviderRef, const CGContentInfo *, const CGBitmapParameters *),
                              void (^onError)(CFErrorRef, const CGContentInfo *, const CGBitmapParameters *))
{
    if (!width || !height || width > 0x7fffff || height > 0x7fffff)
        return NULL;
    struct CGContext *c = CGContextCreateBase(CG_CONTEXT_ADAPTIVE, width, height);
    c->draw_space = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
    c->skspace = new sk_sp<SkColorSpace>(CGSkColorSpace(c->draw_space));
    sk_sp<SkSurface> surface =
        SkSurfaces::Raster(SkImageInfo::Make((int)width, (int)height, kRGBA_F16_SkColorType, kPremul_SkAlphaType, *c->skspace));
    CGAdaptiveState *a = c->adaptive = (CGAdaptiveState *)calloc(1, sizeof(CGAdaptiveState));
    if (!surface || !a) {
        CFRelease(c);
        return NULL;
    }
    surface->getCanvas()->clear(SkColor4f{0, 0, 0, 0});
    c->surface = new sk_sp<SkSurface>(surface);
    c->canvas = surface->getCanvas();
    a->content.contentColorModels = kCGColorModelGray;
    CFTypeRef maximum = auxiliaryInfo ? CFDictionaryGetValue(auxiliaryInfo, kCGAdaptiveMaximumBitDepth) : NULL;
    if (maximum && CFGetTypeID(maximum) == CFNumberGetTypeID())
        CFNumberGetValue((CFNumberRef)maximum, kCFNumberSInt32Type, &a->maximum);
    if (!depth_rank(a->maximum))
        a->maximum = kCGComponentUnknown;
    a->resolve = copy_block(onResolve);
    a->allocate = copy_block(onAllocate);
    a->free_buffer = copy_block(onFree);
    a->error = copy_block(onError);
    return c;
}
