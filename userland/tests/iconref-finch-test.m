/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* IconRefs on Finch alone: registered, overridden and combined, which isn't tried on a Mac or differs there. */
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

int
main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        Dl_info info;
        dladdr((void *)RegisterIconRefFromIconFamily, &info);
        if (!strncmp(info.dli_fname, "/System/", 8) && access("/usr/libexec/finch-windowserver", F_OK)) {
            P("this is for Finch's LaunchServices only\n");
            return 1;
        }
        CGRect rect = CGRectMake(4, 4, 32, 32);
        IconFamilyHandle red = make_family(0x00ff0000, 4), blue = make_family(0x000000ff, 12);
        IconRef a = NULL, b = NULL, found = NULL, both = NULL;
        OSType creator = four("Fnch");
        P("register %d %d %d\n", RegisterIconRefFromIconFamily(creator, four("one "), red, &a), RegisterIconRefFromIconFamily(creator, four("two "), blue, &b), RegisterIconRefFromIconFamily(creator, four("bad "), NULL, &found));
        P("find %d", GetIconRef(kOnSystemDisk, creator, four("one "), &found));
        P(" same %d\n", found == a);
        draw("one", found, rect, kAlignNone, kTransformNone);
        P("again %d\n", RegisterIconRefFromIconFamily(creator, four("one "), blue, NULL));
        GetIconRef(kOnSystemDisk, creator, four("one "), &found);
        draw("one", found, rect, kAlignNone, kTransformNone);
        draw("the first", a, rect, kAlignNone, kTransformNone);
        P("unregister %d %d\n", UnregisterIconRef(creator, four("one ")), UnregisterIconRef(creator, four("three")));
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-iconref-%d.icns", getpid()]];
        [[NSData dataWithBytes:*red length:(NSUInteger)GetHandleSize((Handle)red)] writeToFile:path atomically:NO];
        FSRef ref;
        FSPathMakeRef((const UInt8 *)path.fileSystemRepresentation, &ref, NULL);
        IconRef file = NULL;
        P("a file's %d", RegisterIconRefFromFSRef(creator, four("file"), &ref, &file));
        draw("", file, rect, kAlignNone, kTransformNone);
        unlink(path.fileSystemRepresentation);

        P("override %d %d\n", OverrideIconRef(a, b), OverrideIconRef(a, a));
        draw("one as two", a, rect, kAlignNone, kTransformNone);
        P("back %d\n", RemoveIconRefOverride(a));
        draw("one", a, rect, kAlignNone, kTransformNone);
        CompositeIconRef(a, b, &both);
        draw("both", both, rect, kAlignNone, kTransformNone);
        ReleaseIconRef(a), ReleaseIconRef(a), ReleaseIconRef(b), ReleaseIconRef(b);
        P("released, but kept by both: %d %d\n", IsValidIconRef(a), IsValidIconRef(both));
        draw("both", both, rect, kAlignNone, kTransformNone);
        ReleaseIconRef(both);
        P("gone: %d %d\n", IsValidIconRef(a), IsValidIconRef(both));
        draw("top", file, CGRectMake(4, 0, 16, 40), kAlignTop, kTransformNone);
        draw("bottom", file, CGRectMake(4, 0, 16, 40), kAlignBottom, kTransformNone);

        IconFamilyHandle out = NULL;
        P("to a family %d", IconRefToIconFamily(file, kSelectorAllAvailableData, &out));
        IconRef again = NULL;
        P(" and back %d\n", GetIconRefFromIconFamilyPtr(*out, GetHandleSize((Handle)out), &again));
        draw("the same", again, rect, kAlignNone, kTransformNone);
        draw("small", again, CGRectMake(4, 4, 16, 16), kAlignNone, kTransformNone);
    }
    return 0;
}
