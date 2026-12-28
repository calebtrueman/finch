/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Icons.h: drawing IconRefs, their shapes, and icon families. LaunchServices has the
 * IconRefs (Icons.m there) and IconServices their pictures.
 *
 * A picture is worked on as N x N pixels, at the size it's drawn at: with its transform,
 * and for its shape, which is where it's more than half opaque.
 */
#import <ApplicationServices/ApplicationServices.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include <dlfcn.h>

enum { kIconOfType, kIconOfItem, kIconOfFamily, kIconComposite }; /* as in LaunchServices */
typedef int (*IconRefGet)(IconRef icon, CFTypeRef *value, IconRef *back, IconRef *front);

@interface NSObject (FinchIconServices)
- (instancetype)initWithURL:(NSURL *)url;
- (instancetype)initWithType:(NSString *)type;
- (instancetype)initWithIcnsData:(NSData *)data;
- (instancetype)initWithSize:(CGSize)size scale:(double)scale;
- (id)imageForDescriptor:(id)descriptor;
- (CGImageRef)CGImage;
@end

/* Pixels of 8-bit RGBA, premultiplied, in sRGB, from the top. */
struct picture {
    size_t side;
    UInt8 *pixels;
};

static CGContextRef
context_of(const struct picture *picture)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(picture->pixels, picture->side, picture->side, 8, picture->side * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (context)
        CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    return context;
}

static bool
draw_into(CGContextRef context, size_t side, IconRef icon)
{
    CFTypeRef value = NULL;
    IconRef back = NULL, front = NULL;
    static IconRefGet get; /* (LaunchServices' own, which the framework to link with doesn't show) */
    if (!get)
        get = (IconRefGet)dlsym(RTLD_DEFAULT, "_FinchIconRefGet");
    int kind = get ? get(icon, &value, &back, &front) : -1;
    if (kind < 0)
        return false;
    if (kind == kIconComposite)
        return draw_into(context, side, back) && draw_into(context, side, front);
    static Class icon_class, descriptor_class;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/IconServices.framework/Versions/A/IconServices", RTLD_LAZY);
        icon_class = NSClassFromString(@"ISIcon");
        descriptor_class = NSClassFromString(@"ISImageDescriptor");
    });
    id made = [icon_class alloc];
    made = kind == kIconOfFamily ? [made initWithIcnsData:value] : kind == kIconOfItem ? [made initWithURL:value] : [made initWithType:value];
    id descriptor = [[descriptor_class alloc] initWithSize:CGSizeMake(side, side) scale:1];
    CGImageRef image = [[made imageForDescriptor:descriptor] CGImage];
    if (image)
        CGContextDrawImage(context, CGRectMake(0, 0, side, side), image);
    [descriptor release];
    [made release];
    return image != NULL;
}

/* The pixels are the caller's to free; none if there's no picture. */
static struct picture
picture_of(IconRef icon, CGFloat size)
{
    struct picture picture = {(size_t)MIN(MAX(ceil(size), 1), 1024), NULL};
    picture.pixels = calloc(picture.side * picture.side, 4);
    @autoreleasepool {
        CGContextRef context = picture.pixels ? context_of(&picture) : NULL;
        bool drawn = context && draw_into(context, picture.side, icon);
        CGContextRelease(context);
        if (!drawn) {
            free(picture.pixels);
            picture.pixels = NULL;
        }
    }
    return picture;
}

static CGImageRef
image_of(const struct picture *picture)
{
    CGContextRef context = context_of(picture);
    CGImageRef image = context ? CGBitmapContextCreateImage(context) : NULL;
    CGContextRelease(context);
    return image;
}

static bool
opaque(const struct picture *picture, ptrdiff_t x, ptrdiff_t y)
{
    ptrdiff_t side = (ptrdiff_t)picture->side;
    return x >= 0 && y >= 0 && x < side && y < side && picture->pixels[(y * side + x) * 4 + 3] > 127;
}

/* Where the opaque pixels are, of 1; false if there are none. */
static bool
opaque_bounds(const struct picture *picture, CGRect *bounds)
{
    ptrdiff_t side = (ptrdiff_t)picture->side, left = side, right = -1, top = side, bottom = -1;
    for (ptrdiff_t y = 0; y < side; y++)
        for (ptrdiff_t x = 0; x < side; x++)
            if (opaque(picture, x, y))
                left = MIN(left, x), right = MAX(right, x), top = MIN(top, y), bottom = MAX(bottom, y);
    if (right < 0)
        return false;
    *bounds = CGRectMake((CGFloat)left / side, (CGFloat)top / side, (CGFloat)(right + 1 - left) / side, (CGFloat)(bottom + 1 - top) / side);
    return true;
}

#pragma mark - Drawing

/* An open icon is its outline, filled with a light blue; a disabled one is half white; one that's offline has
   a pattern of dots; a selected one is half as bright. */
static void
transform(struct picture *picture, IconTransformType kind)
{
    size_t side = picture->side;
    IconTransformType state = kind & 0xff;
    UInt8 *before = NULL;
    if (state == kTransformOpen) {
        before = malloc(side * side * 4);
        if (!before)
            return;
        memcpy(before, picture->pixels, side * side * 4);
    }
    struct picture shape = {side, before};
    for (size_t y = 0; y < side; y++) {
        for (size_t x = 0; x < side; x++) {
            UInt8 *p = picture->pixels + (y * side + x) * 4;
            unsigned alpha = p[3];
            if (state == kTransformDisabled) {
                for (int k = 0; k < 3; k++)
                    p[k] = (UInt8)((p[k] + alpha) / 2);
            } else if (state == kTransformOffline && x % 4 == (y % 2 ? 0 : 2)) {
                p[0] = p[1] = p[2] = 0;
            } else if (state == kTransformOpen) {
                ptrdiff_t i = (ptrdiff_t)x, j = (ptrdiff_t)y;
                bool edge = opaque(&shape, i, j) && !(opaque(&shape, i - 1, j) && opaque(&shape, i + 1, j) && opaque(&shape, i, j - 1) && opaque(&shape, i, j + 1));
                p[0] = p[1] = (UInt8)(edge ? 0 : alpha * 0xcc / 255);
                p[2] = (UInt8)(edge ? 0 : alpha);
            }
            if (kind & kTransformSelected)
                for (int k = 0; k < 3; k++)
                    p[k] /= 2;
        }
    }
    free(before);
}

/* The icon fills its rectangle; an alignment puts its opaque part at the edge. */
static CGRect
aligned(const struct picture *picture, CGRect rect, IconAlignmentType align, bool y_up)
{
    CGRect part;
    if (align == kAlignNone || !opaque_bounds(picture, &part))
        return rect;
    CGFloat left = part.origin.x, right = 1 - CGRectGetMaxX(part), top = part.origin.y, bottom = 1 - CGRectGetMaxY(part);
    IconAlignmentType across = align & 0xc, down = align & 0x3;
    CGFloat x = across == kAlignLeft ? -left : across == kAlignRight ? right : across == kAlignHorizontalCenter ? (right - left) / 2 : 0;
    CGFloat y = down == kAlignTop ? -top : down == kAlignBottom ? bottom : down == kAlignVerticalCenter ? (bottom - top) / 2 : 0;
    return CGRectOffset(rect, x * rect.size.width, (y_up ? -y : y) * rect.size.height);
}

OSStatus
PlotIconRefInContext(CGContextRef context, const CGRect *rect, IconAlignmentType align, IconTransformType kind, const RGBColor *label, PlotIconRefFlags flags, IconRef icon)
{
    (void)label, (void)flags; /* (macOS draws the same with any) */
    if (!rect || !IsValidIconRef(icon))
        return paramErr;
    if (!context || CGRectIsEmpty(*rect))
        return noErr;
    CGRect device = CGContextConvertRectToDeviceSpace(context, *rect);
    struct picture picture = picture_of(icon, MAX(fabs(device.size.width), fabs(device.size.height)));
    if (!picture.pixels)
        return noIconDataAvailableErr;
    if (kind)
        transform(&picture, kind);
    CGImageRef image = image_of(&picture);
    CGContextSaveGState(context);
    CGContextDrawImage(context, aligned(&picture, *rect, align, true), image);
    CGContextRestoreGState(context);
    CGImageRelease(image);
    free(picture.pixels);
    return noErr;
}

#pragma mark - Shape

/* (`rect` has y going up here, and down in the next two, as on macOS) */
Boolean
IconRefContainsCGPoint(const CGPoint *point, const CGRect *rect, IconAlignmentType align, IconServicesUsageFlags flags, IconRef icon)
{
    (void)flags;
    if (!point || !rect || CGRectIsEmpty(*rect))
        return false;
    struct picture picture = picture_of(icon, MAX(rect->size.width, rect->size.height));
    if (!picture.pixels)
        return false;
    CGRect at = aligned(&picture, *rect, align, true);
    CGFloat x = (point->x - at.origin.x) / at.size.width * picture.side, y = (1 - (point->y - at.origin.y) / at.size.height) * picture.side;
    bool inside = opaque(&picture, (ptrdiff_t)floor(x), (ptrdiff_t)ceil(y) - 1);
    free(picture.pixels);
    return inside;
}

HIShapeRef
IconRefToHIShape(const CGRect *rect, IconAlignmentType align, IconServicesUsageFlags flags, IconRef icon)
{
    (void)flags;
    if (!rect || !IsValidIconRef(icon))
        return NULL;
    HIMutableShapeRef shape = HIShapeCreateMutable();
    struct picture picture = CGRectIsEmpty(*rect) ? (struct picture){0, NULL} : picture_of(icon, MAX(rect->size.width, rect->size.height));
    if (!picture.pixels)
        return shape;
    CGRect at = aligned(&picture, *rect, align, false);
    CGFloat across = at.size.width / picture.side, down = at.size.height / picture.side;
    ptrdiff_t side = (ptrdiff_t)picture.side;
    for (ptrdiff_t y = 0; y < side;) {
        ptrdiff_t rows = 1; /* rows that are the same go in together */
        for (; y + rows < side; rows++) {
            ptrdiff_t x = 0;
            while (x < side && opaque(&picture, x, y) == opaque(&picture, x, y + rows))
                x++;
            if (x < side)
                break;
        }
        for (ptrdiff_t x = 0; x < side; x++) {
            ptrdiff_t start = x;
            while (opaque(&picture, x, y))
                x++;
            if (x > start) {
                CGRect run = CGRectMake(at.origin.x + start * across, at.origin.y + y * down, (x - start) * across, rows * down);
                HIShapeUnionWithRect(shape, &run);
            }
        }
        y += rows;
    }
    free(picture.pixels);
    return shape;
}

Boolean
IconRefIntersectsCGRect(const CGRect *test, const CGRect *rect, IconAlignmentType align, IconServicesUsageFlags flags, IconRef icon)
{
    HIShapeRef shape = test ? IconRefToHIShape(rect, align, flags, icon) : NULL;
    bool meets = shape && HIShapeIntersectsRect(shape, test);
    if (shape)
        CFRelease(shape);
    return meets;
}

Boolean
IsIconRefMaskEmpty(IconRef icon)
{
    struct picture picture = picture_of(icon, 32);
    if (!picture.pixels)
        return true;
    bool empty = true;
    for (size_t i = 0; empty && i < picture.side * picture.side; i++)
        empty = !picture.pixels[i * 4 + 3];
    free(picture.pixels);
    return empty;
}

/* A variant is the icon itself with a transform to draw it with. Tiles and rollovers say none. */
IconRef
GetIconRefVariant(IconRef icon, OSType variant, IconTransformType *out)
{
    if (out && variant != kTileIconVariant && variant != kRolloverIconVariant)
        *out = (IconTransformType)(variant == kOpenIconVariant ? kTransformOpen : variant == kDropIconVariant ? kTransformSelected :
                                   variant == kOpenDropIconVariant ? kTransformOpen | kTransformSelected : kTransformNone);
    return icon;
}

#pragma mark - Families

/* What a family has of each size. 24-bit colours are in runs, a channel after the other; the rest is as it is. */
static const struct element {
    OSType type;
    UInt16 side;
    UInt8 bytes; /* a pixel, as programs have them; 0 is what isn't known here */
} elements[] = {
    {kSmall32BitData, 16, 4}, {kLarge32BitData, 32, 4}, {kHuge32BitData, 48, 4}, {kThumbnail32BitData, 128, 4},
    {kSmall8BitMask, 16, 1}, {kLarge8BitMask, 32, 1}, {kHuge8BitMask, 48, 1}, {kThumbnail8BitMask, 128, 1},
    {kSmall8BitData, 16, 1}, {kLarge8BitData, 32, 1}, {kHuge8BitData, 48, 1},
};

static const struct element *
element_of(OSType type)
{
    for (size_t i = 0; i < sizeof elements / sizeof *elements; i++)
        if (elements[i].type == type)
            return &elements[i];
    return NULL;
}

/* A byte under 0x80 is followed by that many and one more, others by one that's there that many minus 125 times. */
static void
encode(NSMutableData *out, const UInt8 *bytes, size_t count, size_t step)
{
    for (size_t i = 0; i < count;) {
        UInt8 value = bytes[i * step];
        size_t run = 1;
        while (i + run < count && run < 130 && bytes[(i + run) * step] == value)
            run++;
        if (run >= 3) {
            UInt8 pair[2] = {(UInt8)(run + 125), value};
            [out appendBytes:pair length:2];
            i += run;
            continue;
        }
        UInt8 plain[129];
        size_t n = 0;
        while (i < count && n < 128 && !(i + 2 < count && bytes[i * step] == bytes[(i + 1) * step] && bytes[i * step] == bytes[(i + 2) * step]))
            plain[++n] = bytes[i++ * step];
        plain[0] = (UInt8)(n - 1);
        [out appendBytes:plain length:n + 1];
    }
}

static bool
decode(const UInt8 *in, size_t length, UInt8 *out, size_t count)
{
    size_t made = 0;
    for (size_t i = 0; made < 3 * count && i < length;) {
        UInt8 code = in[i++];
        size_t run = code < 0x80 ? (size_t)code + 1 : (size_t)code - 125;
        for (size_t k = 0; k < run && made < 3 * count && i < length; k++, made++) {
            out[made % count * 4 + 1 + made / count] = in[i];
            i += code < 0x80;
        }
        i += code >= 0x80;
    }
    return made == 3 * count;
}

/* Where an element is, from its type on; 0 if it isn't there. */
static Size
find(const UInt8 *family, Size size, OSType type, UInt32 *length)
{
    for (Size at = 8; at + 8 <= size; at += *length) {
        *length = OSReadBigInt32(family, at + 4);
        if (*length < 8 || *length > (UInt64)(size - at))
            break;
        if (OSReadBigInt32(family, at) == type)
            return at;
    }
    return 0;
}

static void
append(NSMutableData *family, OSType type, NSData *data)
{
    UInt32 head[2] = {CFSwapInt32HostToBig(type), CFSwapInt32HostToBig((UInt32)data.length + 8)};
    [family appendBytes:head length:8];
    [family appendData:data];
    OSWriteBigInt32(family.mutableBytes, 4, (UInt32)family.length);
}

OSErr
SetIconFamilyData(IconFamilyHandle family, OSType type, Handle data)
{
    if (!family || !*family || GetHandleSize((Handle)family) < 8)
        return paramErr;
    const struct element *element = element_of(type);
    Size size = data && *data ? GetHandleSize(data) : 0;
    size_t count = element ? (size_t)element->side * element->side : 0;
    if (!size || (element && size != (Size)(count * element->bytes)))
        return noErr; /* (and nothing changes, as on macOS) */
    OSErr error = noErr;
    @autoreleasepool {
        NSMutableData *stored = [NSMutableData data], *whole = [NSMutableData dataWithBytes:*family length:(NSUInteger)GetHandleSize((Handle)family)];
        if (element && element->bytes == 4) {
            if (element->side == 128)
                [stored increaseLengthBy:4];
            for (int k = 1; k < 4; k++)
                encode(stored, (const UInt8 *)*data + k, count, 4);
        } else {
            [stored appendBytes:*data length:(NSUInteger)size];
        }
        UInt32 length = 0;
        Size at = find(whole.bytes, (Size)whole.length, type, &length);
        if (at)
            [whole replaceBytesInRange:NSMakeRange((NSUInteger)at, length) withBytes:NULL length:0];
        append(whole, type, stored);
        error = PtrToXHand(whole.bytes, (Handle)family, (Size)whole.length);
    }
    return error;
}

OSErr
GetIconFamilyData(IconFamilyHandle family, OSType type, Handle out)
{
    if (!family || !*family || !out)
        return paramErr;
    const UInt8 *bytes = (const UInt8 *)*family;
    UInt32 length = 0;
    Size at = find(bytes, GetHandleSize((Handle)family), type, &length);
    if (!at)
        return noIconDataAvailableErr;
    const struct element *element = element_of(type);
    const UInt8 *data = bytes + at + 8;
    size_t size = length - 8, count = element ? (size_t)element->side * element->side : 0;
    if (!element || element->bytes == 1 || size == count * 4)
        return PtrToXHand(data, out, (Size)size);
    UInt8 *pixels = malloc(count * 4);
    if (!pixels)
        return memFullErr;
    memset(pixels, 0xff, count * 4);
    size_t skip = element->side == 128 && size > 4 ? 4 : 0;
    OSErr error = decode(data + skip, size - skip, pixels, count) ? PtrToXHand(pixels, out, (Size)(count * 4)) : noIconDataAvailableErr;
    free(pixels);
    return error;
}

/* A family of today's kind, whatever the icon is of: small sizes as ARGB in runs, larger ones as PNG. */
OSErr
IconRefToIconFamily(IconRef icon, IconSelectorValue which, IconFamilyHandle *out)
{
    static const struct {
        OSType type;
        UInt16 side;
        bool runs;
        IconSelectorValue which;
    } kinds[] = {
        {'ic04', 16, true, kSelectorAllSmallData}, {'ic11', 32, false, 0}, {'ic05', 32, true, kSelectorAllLargeData},
        {'ic12', 64, false, 0}, {'ic07', 128, false, 0}, {'ic13', 256, false, 0}, {'ic08', 256, false, 0},
        {'ic14', 512, false, 0}, {'ic09', 512, false, 0}, {'ic10', 1024, false, 0},
    };
    if (!out || !IsValidIconRef(icon))
        return paramErr;
    OSErr error = noErr;
    @autoreleasepool {
        NSMutableData *family = [NSMutableData dataWithBytes:"icns\0\0\0\10" length:8];
        for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++) {
            if (which != kSelectorAllAvailableData && !(which & kinds[i].which))
                continue;
            struct picture picture = picture_of(icon, kinds[i].side);
            if (!picture.pixels)
                continue;
            NSMutableData *data = [NSMutableData data];
            size_t count = picture.side * picture.side;
            if (kinds[i].runs) {
                for (size_t k = 0; k < count; k++) { /* (these aren't premultiplied) */
                    UInt8 *p = picture.pixels + k * 4;
                    for (int c = 0; c < 3 && p[3]; c++)
                        p[c] = (UInt8)MIN((p[c] * 255 + p[3] / 2) / p[3], 255);
                }
                [data appendBytes:"ARGB" length:4];
                for (int k = 0; k < 4; k++)
                    encode(data, picture.pixels + (k + 3) % 4, count, 4);
            } else {
                CGImageRef image = image_of(&picture);
                CGImageDestinationRef file = CGImageDestinationCreateWithData((CFMutableDataRef)data, CFSTR("public.png"), 1, NULL);
                if (file) {
                    CGImageDestinationAddImage(file, image, NULL);
                    CGImageDestinationFinalize(file);
                    CFRelease(file);
                }
                CGImageRelease(image);
            }
            free(picture.pixels);
            append(family, kinds[i].type, data);
        }
        if (family.length > 8) {
            Handle handle = NULL;
            error = PtrToHand(family.bytes, &handle, (Size)family.length);
            *out = (IconFamilyHandle)handle;
        } else {
            error = noIconDataAvailableErr;
        }
    }
    return error;
}

#pragma mark - Procedures

#undef NewIconActionUPP
#undef NewIconGetterUPP
#undef DisposeIconActionUPP
#undef DisposeIconGetterUPP
#undef InvokeIconActionUPP
#undef InvokeIconGetterUPP
IconActionUPP NewIconActionUPP(IconActionProcPtr procedure) { return procedure; }
IconGetterUPP NewIconGetterUPP(IconGetterProcPtr procedure) { return procedure; }
void DisposeIconActionUPP(IconActionUPP upp) { (void)upp; }
void DisposeIconGetterUPP(IconGetterUPP upp) { (void)upp; }
OSErr InvokeIconActionUPP(ResType type, Handle *icon, void *data, IconActionUPP upp) { return upp(type, icon, data); }
Handle InvokeIconGetterUPP(ResType type, void *data, IconGetterUPP upp) { return upp(type, data); }
