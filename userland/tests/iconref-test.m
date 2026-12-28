/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* IconRefs and icon families: made, combined, taken apart, drawn. No icon is registered. */
#import <AppKit/AppKit.h>
#include <Carbon/Carbon.h>
#include <dlfcn.h>
#include <unistd.h>

#define P(...) printf(__VA_ARGS__)

static OSType four(const char *c) { return (OSType)c[0] << 24 | (OSType)c[1] << 16 | (OSType)c[2] << 8 | (OSType)c[3]; }

/* An icon data type's handle: `value` in every byte of 32-bit ARGB, or a disc or box in a mask. */
static Handle
pixels(int side, int bytes, UInt32 colour, int inset)
{
    Handle h = NewHandleClear(side * side * bytes);
    UInt8 *p = (UInt8 *)*h;
    for (int y = inset; y < side - inset; y++)
        for (int x = inset; x < side - inset; x++)
            for (int k = 0; k < bytes; k++)
                p[(y * side + x) * bytes + k] = (UInt8)(colour >> (8 * (bytes - 1 - k)));
    return h;
}

static void
family_types(IconFamilyHandle family)
{
    if (!family) {
        P(" none\n");
        return;
    }
    UInt8 *p = (UInt8 *)*family;
    Size size = GetHandleSize((Handle)family);
    P(" %.4s size %d:", p, OSReadBigInt32(p, 4) == size);
    NSMutableArray *names = [NSMutableArray array]; /* (macOS keeps them in no order) */
    for (Size at = 8; at + 8 <= size;) {
        UInt32 length = OSReadBigInt32(p, at + 4);
        [names addObject:[NSString stringWithFormat:@"%.4s", p + at]];
        if (length < 8)
            break;
        at += length;
    }
    P(" %s\n", [[names sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
}

static IconFamilyHandle
make_family(UInt32 colour, int inset)
{
    IconFamilyHandle family = (IconFamilyHandle)NewHandle(8);
    OSWriteBigInt32(*family, 0, kIconFamilyType);
    OSWriteBigInt32(*family, 4, 8);
    Handle small = pixels(16, 4, colour, 0), small_mask = pixels(16, 1, 0xff, inset / 2), large = pixels(32, 4, colour, 0), mask = pixels(32, 1, 0xff, inset);
    SetIconFamilyData(family, kSmall32BitData, small);
    SetIconFamilyData(family, kSmall8BitMask, small_mask);
    SetIconFamilyData(family, kLarge32BitData, large);
    SetIconFamilyData(family, kLarge8BitMask, mask);
    DisposeHandle(small), DisposeHandle(small_mask), DisposeHandle(large), DisposeHandle(mask);
    return family;
}

static void
families(void)
{
    IconFamilyHandle family = (IconFamilyHandle)NewHandle(8);
    OSWriteBigInt32(*family, 0, kIconFamilyType);
    OSWriteBigInt32(*family, 4, 8);
    P("empty");
    family_types(family);
    static const struct {
        const char *type;
        int side, bytes;
    } kinds[] = {{"is32", 16, 4}, {"s8mk", 16, 1}, {"il32", 32, 4}, {"l8mk", 32, 1}, {"ih32", 48, 4}, {"h8mk", 48, 1}, {"it32", 128, 4}, {"t8mk", 128, 1}, {"icl8", 32, 1}, {"ics8", 16, 1}};
    for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++) {
        Handle h = pixels(kinds[i].side, kinds[i].bytes, kinds[i].bytes == 1 ? 0xff : 0x00336699, 0);
        P("set %s %d", kinds[i].type, SetIconFamilyData(family, four(kinds[i].type), h));
        family_types(family);
        Handle back = NewHandle(0);
        OSErr error = GetIconFamilyData(family, four(kinds[i].type), back);
        P("  get %d %ld", error, GetHandleSize(back));
        if (!error && kinds[i].bytes == 4 && GetHandleSize(back) >= 8) /* (macOS 26 gives another mask back than it got) */
            for (int k = 0; k < 8; k++)
                P(" %02x", (UInt8)(*back)[k]);
        P("\n");
        DisposeHandle(h), DisposeHandle(back);
    }
    Handle wrong = NewHandle(10);
    P("wrong size %d", SetIconFamilyData(family, four("is32"), wrong));
    family_types(family);
    P("remove %d", SetIconFamilyData(family, four("it32"), NULL));
    family_types(family);
    HLock((Handle)family);
    P("null %d %d\n", SetIconFamilyData(NULL, four("is32"), wrong), GetIconFamilyData(family, four("is32"), NULL));
}

static void
draw(const char *what, IconRef icon, CGRect rect, IconAlignmentType align, IconTransformType transform)
{
    static UInt8 bits[40][40][4];
    memset(bits, 0, sizeof bits);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(bits, 40, 40, 8, 160, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    OSStatus error = PlotIconRefInContext(context, &rect, align, transform, NULL, kPlotIconRefNormalFlags, icon);
    int left = 40, right = -1, top = 40, bottom = -1;
    for (int y = 0; y < 40; y++)
        for (int x = 0; x < 40; x++)
            if (bits[y][x][3] > 127) {
                left = MIN(left, x), right = MAX(right, x), top = MIN(top, y), bottom = MAX(bottom, y);
            }
    P("%s %d:", what, error);
    if (right >= 0) {
        UInt8 *c = bits[(top + bottom) / 2][(left + right) / 2];
        P(" x %d-%d y %d-%d colour %d %d %d %d", left, right, top, bottom, (c[0] + 4) / 8, (c[1] + 4) / 8, (c[2] + 4) / 8, (c[3] + 4) / 8);
    }
    P("\n");
    CGContextRelease(context);
    CGColorSpaceRelease(space);
}

static UInt16
owners(IconRef icon)
{
    UInt16 count = 0;
    GetIconRefOwners(icon, &count);
    return count;
}

int
main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        Dl_info info;
        dladdr((void *)GetIconRefFromFileInfo, &info);
        P("%s\n", info.dli_fname);
        families();

        IconFamilyHandle red = make_family(0x00ff0000, 4), blue = make_family(0x000000ff, 12);
        IconRef a = NULL, b = NULL;
        HLock((Handle)red), HLock((Handle)blue);
        P("from a family %d %d\n", GetIconRefFromIconFamilyPtr(*red, GetHandleSize((Handle)red), &a), GetIconRefFromIconFamilyPtr(*blue, GetHandleSize((Handle)blue), &b));
        P("valid %d %d %d\n", IsValidIconRef(a), IsValidIconRef(NULL), owners(a));
        AcquireIconRef(a);
        P("acquired %d", owners(a));
        ReleaseIconRef(a);
        P(" released %d\n", owners(a));
        P("mask empty %d data %d %d %d %d\n", IsIconRefMaskEmpty(a), IsDataAvailableInIconRef(kSmall32BitData, a), IsDataAvailableInIconRef(kLarge32BitData, a), IsDataAvailableInIconRef(kThumbnail32BitData, a), IsDataAvailableInIconRef(kLarge8BitMask, a));

        draw("red 32", a, CGRectMake(4, 4, 32, 32), kAlignNone, kTransformNone);
        draw("red 16", a, CGRectMake(4, 4, 16, 16), kAlignNone, kTransformNone);
        draw("blue 32", b, CGRectMake(4, 4, 32, 32), kAlignNone, kTransformNone);
        draw("wide", a, CGRectMake(0, 4, 40, 16), kAlignNone, kTransformNone);
        draw("wide left", a, CGRectMake(0, 4, 40, 16), kAlignLeft, kTransformNone);
        draw("wide right", a, CGRectMake(0, 4, 40, 16), kAlignRight, kTransformNone);
        draw("tall", a, CGRectMake(4, 0, 16, 40), kAlignNone, kTransformNone);
        draw("tall centre", a, CGRectMake(4, 0, 16, 40), kAlignAbsoluteCenter, kTransformNone);
        draw("disabled", a, CGRectMake(4, 4, 32, 32), kAlignNone, kTransformDisabled);
        draw("selected", a, CGRectMake(4, 4, 32, 32), kAlignNone, kTransformSelected);
        draw("offline", a, CGRectMake(4, 4, 32, 32), kAlignNone, kTransformOffline);
        draw("open", a, CGRectMake(4, 4, 32, 32), kAlignNone, kTransformOpen);
        draw("no rect", a, CGRectMake(4, 4, 0, 0), kAlignNone, kTransformNone);
        P("null %d\n", PlotIconRefInContext(NULL, &CGRectZero, 0, 0, NULL, 0, a));

        CGRect rect = {{10, 20}, {32, 32}};
        static const CGPoint points[] = {{26, 36}, {11, 21}, {13, 36}, {15, 36}, {41, 51}, {100, 100}, {26, 25}, {26, 23}};
        for (size_t i = 0; i < sizeof points / sizeof *points; i++)
            P("contains %g,%g %d %d\n", points[i].x, points[i].y, IconRefContainsCGPoint(&points[i], &rect, kAlignNone, 0, a), IconRefContainsCGPoint(&points[i], &rect, kAlignNone, 0, b));
        static const CGRect tests[] = {{{0, 0}, {12, 22}}, {{0, 0}, {20, 30}}, {{12, 22}, {1, 1}}, {{0, 0}, {100, 100}}, {{24, 34}, {2, 2}}};
        for (size_t i = 0; i < sizeof tests / sizeof *tests; i++)
            P("intersects %zu %d %d\n", i, IconRefIntersectsCGRect(&tests[i], &rect, kAlignNone, 0, a), IconRefIntersectsCGRect(&tests[i], &rect, kAlignNone, 0, b));
        HIShapeRef shape = IconRefToHIShape(&rect, kAlignNone, 0, a);
        CGRect bounds = CGRectZero;
        if (shape)
            HIShapeGetBounds(shape, &bounds);
        P("shape %d %g %g %g %g rectangular %d\n", shape != NULL, bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height, shape && HIShapeIsRectangular(shape));

        IconRef both = NULL, back = NULL, front = NULL;
        P("composite %d", CompositeIconRef(a, b, &both));
        P(" is %d", IsIconRefComposite(both, &back, &front));
        P(" back %d front %d plain %d", back == a, front == b, IsIconRefComposite(a, &back, &front));
        P(" null %d %d\n", CompositeIconRef(NULL, b, &both), CompositeIconRef(a, NULL, &both));
        CompositeIconRef(a, b, &both);

        IconFamilyHandle out = NULL;
        P("to family %d", IconRefToIconFamily(a, kSelectorAllAvailableData, &out));
        family_types(out);
        out = NULL;
        P("large only %d\n", IconRefToIconFamily(a, kSelectorAllLargeData, &out));
        IconTransformType transform = 9;
        IconRef variant = GetIconRefVariant(a, kOpenIconVariant, &transform);
        P("variant same %d transform %x\n", variant == a, transform);

        P("override %d", OverrideIconRef(a, b));
        P("\n"); /* (macOS 26 draws the icon as before) */
        P("removed %d", RemoveIconRefOverride(a));
        draw(" as", a, CGRectMake(4, 4, 32, 32), kAlignNone, kTransformNone);
        P("update %d null %d\n", UpdateIconRef(a), UpdateIconRef(NULL));

        NSImage *image = [[[NSImage alloc] initWithIconRef:a] autorelease];
        P("image %d %g %g\n", image != nil, image.size.width, image.size.height);

        IconRef folder = NULL, folder2 = NULL, text = NULL, file = NULL, none = NULL;
        P("folder %d", GetIconRef(kOnSystemDisk, kSystemIconsCreator, kGenericFolderIcon, &folder));
        P(" again %d same %d", GetIconRef(kOnSystemDisk, kSystemIconsCreator, kGenericFolderIcon, &folder2), folder == folder2);
        P(" valid %d empty %d\n", IsValidIconRef(folder), IsIconRefMaskEmpty(folder));
        draw("folder", folder, CGRectMake(4, 4, 0, 0), kAlignNone, kTransformNone);
        P("unknown %d\n", GetIconRef(kOnSystemDisk, four("zzzz"), four("zzzz"), &none));
        P("type info %d", GetIconRefFromTypeInfo(0, 0, CFSTR("txt"), NULL, kIconServicesNormalUsageFlag, &text));
        P(" mime %d", GetIconRefFromTypeInfo(0, 0, NULL, CFSTR("text/html"), kIconServicesNormalUsageFlag, &text));
        P(" type %d", GetIconRefFromTypeInfo(0, four("TEXT"), NULL, NULL, kIconServicesNormalUsageFlag, &text));
        P(" nothing %d\n", GetIconRefFromTypeInfo(0, 0, NULL, NULL, kIconServicesNormalUsageFlag, &text));
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-icon-%d.txt", getpid()]];
        [@"x" writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL];
        FSRef ref;
        FSPathMakeRef((const UInt8 *)path.fileSystemRepresentation, &ref, NULL);
        SInt16 label = 9;
        P("file %d", GetIconRefFromFileInfo(&ref, 0, NULL, kFSCatInfoNone, NULL, kIconServicesNormalUsageFlag, &file, &label));
        P(" label %d valid %d empty %d", label, IsValidIconRef(file), IsIconRefMaskEmpty(file));
        P(" null %d\n", GetIconRefFromFileInfo(NULL, 0, NULL, kFSCatInfoNone, NULL, kIconServicesNormalUsageFlag, &file, &label));
        IconFamilyHandle read = NULL;
        P("read an icon from text %d %d\n", ReadIconFromFSRef(&ref, &read), read == NULL);
        NSMutableData *icns = [NSMutableData dataWithBytes:*red length:(NSUInteger)GetHandleSize((Handle)red)];
        [icns writeToFile:path atomically:NO];
        P("read an icon %d", ReadIconFromFSRef(&ref, &read));
        family_types(read);
        unlink(path.fileSystemRepresentation);
        P("from folder %d\n", GetIconRefFromFolder(0, 0, 0, 0, 0, &none));
        Boolean custom = 9;
        P("custom icons %d", GetCustomIconsEnabled(kOnSystemDisk, &custom));
        P(" %d\n", custom);
    }
    return 0;
}
