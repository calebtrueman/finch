/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Menus' selection modes and palettes, and AppKit's old C functions: the window lists,
 * interface styles, bitmaps, OpenGL's options and the data detector type names; what
 * a pasteboard item's text looks like; Core Image's images and colours from AppKit's.
 * Shows nothing. Compared with Apple's.
 */
#import "controller-support.h"
#import <CoreImage/CoreImage.h>
#import <OpenGL/gl.h>

/* (AppKit's header declares them; Foundation has them) */
extern NSString *const NSTypeIdentifierDateText, *const NSTypeIdentifierAddressText;
extern NSString *const NSTypeIdentifierPhoneNumberText, *const NSTypeIdentifierTransitInformationText;

static NSString *
states(NSMenu *menu)
{
    return [[menu.itemArray valueForKey:@"state"] componentsJoinedByString:@" "];
}

@interface Target : NSObject
@end
@implementation Target
- (void)go:(NSMenuItem *)sender { out(@"    sent by %@ with %@", sender.title, states(sender.menu)); }
- (void)other:(NSMenuItem *)sender { out(@"    other by %@ with %@", sender.title, states(sender.menu)); }
@end

static void
show(NSString *label, NSMenu *m)
{
    out(@"  %@: style %ld mode %ld autoenables %d, %@, selected %@", label, (long)m.presentationStyle, (long)m.selectionMode, m.autoenablesItems, states(m),
        [[m.selectedItems valueForKey:@"title"] componentsJoinedByString:@","]);
}

static void
choose(NSMenu *m, NSArray<NSNumber *> *indexes)
{
    for (NSNumber *i in indexes) {
        [m performActionForItemAtIndex:i.integerValue];
        out(@"   chose %@: %@", i, states(m));
    }
}

static void
menus(void)
{
    out(@"palettes");
    NSArray *colors = @[ NSColor.redColor, NSColor.blueColor, NSColor.greenColor ];
    NSMenu *m = [NSMenu paletteMenuWithColors:colors
                                       titles:@[ @"a", @"b" ]
                             selectionHandler:^(NSMenu *menu) {
                                 out(@"    told %@", [[menu.selectedItems valueForKey:@"title"] componentsJoinedByString:@","]);
                             }];
    show(@"new", m);
    for (NSMenuItem *i in m.itemArray)
        out(@"   [%@] image %d action %@ target %@ enabled %d", i.title, i.image != nil, NSStringFromSelector(i.action), i.target, i.enabled);
    for (NSInteger mode = 0; mode < 3; mode++) {
        m.selectionMode = mode;
        show(@"mode", m);
        choose(m, @[ @0, @1, @2, @2 ]);
        m.selectedItems = @[ m.itemArray[0], m.itemArray[1] ];
        show(@"set", m);
    }
    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(4, 5)];
    m = [NSMenu paletteMenuWithColors:@[ NSColor.redColor ] titles:@[ @"a", @"b" ] templateImage:image selectionHandler:nil];
    out(@"  with an image: %lu items, the same image %d, template %d", (unsigned long)m.numberOfItems, m.itemArray[0].image == image, image.template);

    out(@"menus");
    Target *target = [Target new];
    for (NSInteger mode = 0; mode < 3; mode++) {
        m = [[NSMenu alloc] initWithTitle:@"m"];
        m.selectionMode = mode;
        for (NSString *title in @[ @"1", @"2", @"3", @"4" ])
            [m addItemWithTitle:title action:title.intValue < 3 ? @selector(go:) : @selector(other:) keyEquivalent:@""].target = target;
        show(@"plain", m);
        choose(m, @[ @0, @1, @2, @3, @3 ]);
        m.itemArray[0].state = NSControlStateValueMixed;
        show(@"mixed", m);
        m.selectedItems = m.itemArray;
        show(@"all", m);
        m.selectedItems = @[];
        show(@"none", m);
    }
}

static void
functions(void)
{
    out(@"functions");
    out(@"  load %d, application %d", NSApplicationLoad(), NSApp != nil);
    out(@"  types %@ %@ %@ %@", NSTypeIdentifierDateText, NSTypeIdentifierAddressText, NSTypeIdentifierPhoneNumberText, NSTypeIdentifierTransitInformationText);
    NSInteger count = -1, list[2] = {-7, -7};
    NSCountWindows(&count);
    NSWindowList(2, list);
    out(@"  windows %ld: %ld %ld", (long)count, (long)list[0], (long)list[1]);
    count = -1;
    NSCountWindowsForContext(0, &count);
    out(@"  everyone's counted %d", count >= 0);

    [NSUserDefaults.standardUserDefaults registerDefaults:@{@"NSInterfaceStyle" : @"windows", @"Style" : @"nextstep"}];
    NSView *view = [NSView new];
    out(@"  styles %lu %lu %lu", (unsigned long)NSInterfaceStyleForKey(nil, nil), (unsigned long)NSInterfaceStyleForKey(@"Style", nil),
        (unsigned long)NSInterfaceStyleForKey(@"Style", view));
    view.interfaceStyle = NSWindows95InterfaceStyle;
    out(@"  a view's own %lu %lu", (unsigned long)view.interfaceStyle, (unsigned long)NSInterfaceStyleForKey(@"Style", view));

    GLint major = 9, minor = 9;
    NSOpenGLGetVersion(&major, &minor);
    out(@"  OpenGL %d %d", major, minor);
    for (NSOpenGLGlobalOption o = NSOpenGLGOFormatCacheSize; o <= NSOpenGLGOUseBuildCache; o++) {
        GLint value = -9;
        NSOpenGLGetOption(o, &value);
        out(@"   option %u: %d", o, value);
    }

    for (int planar = 0; planar < 2; planar++) {
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:4 pixelsHigh:4 bitsPerSample:8 samplesPerPixel:4
                                                                          hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        const unsigned char mixed[] = {255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255}, red[] = {255, 0, 255, 0}, green[] = {0, 255, 255, 0}, blue[] = {0, 0, 255, 255};
        const unsigned char *const one[5] = {mixed}, *const three[5] = {red, green, blue};
        NSDrawBitmap(NSMakeRect(1, 1, 2, 2), 2, 2, 8, 3, planar ? 8 : 24, planar ? 2 : 6, planar, NO, NSDeviceRGBColorSpace, planar ? three : one);
        [NSGraphicsContext restoreGraphicsState];
        for (NSInteger y = 0; y < 4; y++) {
            NSMutableString *row = [NSMutableString string];
            for (NSInteger x = 0; x < 4; x++) {
                NSUInteger p[4];
                [rep getPixel:p atX:x y:y];
                [row appendFormat:@" %lu/%lu/%lu/%lu", (unsigned long)p[0], (unsigned long)p[1], (unsigned long)p[2], (unsigned long)p[3]];
            }
            out(@"  %@", row);
        }
    }
}

static void
detection(void)
{
    out(@"detection");
    NSSet *patterns = [NSSet setWithObjects:NSPasteboardDetectionPatternProbableWebURL, NSPasteboardDetectionPatternProbableWebSearch,
                                            NSPasteboardDetectionPatternNumber, nil];
    for (NSString *text in @[ @"https://apple.com", @"apple.com", @"hello world", @"42", @"4.5 ", @"see https://apple.com/a now", @"" ]) {
        NSPasteboardItem *item = [NSPasteboardItem new];
        [item setString:text forType:NSPasteboardTypeString];
        NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
        [board clearContents];
        if (text.length)
            [board writeObjects:@[ item ]];
        if ([text isEqual:@"42"])
            item = board.pasteboardItems[0];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [item detectPatternsForPatterns:patterns
                      completionHandler:^(NSSet *found, NSError *error) {
                          out(@"  [%@] %@ %@", text, [[found.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "],
                              error.userInfo);
                          dispatch_semaphore_signal(done);
                      }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        [item detectValuesForPatterns:patterns
                    completionHandler:^(NSDictionary *found, NSError *error) {
                        for (NSString *key in [found.allKeys sortedArrayUsingSelector:@selector(compare:)])
                            out(@"    [%@] %@", found[key], error);
                        dispatch_semaphore_signal(done);
                    }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        [board releaseGlobally];
    }
}

static void
core_image(void)
{
    out(@"Core Image");
    CIColor *color = [[CIColor alloc] initWithColor:[NSColor colorWithCalibratedRed:.2 green:.4 blue:.6 alpha:.5]];
    out(@"  colour %.3f %.3f %.3f %.3f", color.red, color.green, color.blue, color.alpha);
    NSBitmapImageRep *(^make)(void) = ^{
        return [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:4 pixelsHigh:4 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
                                                         isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    };
    NSBitmapImageRep *from = make();
    for (NSInteger i = 0; i < 16; i++) {
        NSUInteger p[4] = {(NSUInteger)(i % 4) * 80, (NSUInteger)(i / 4) * 80, 0, 255};
        [from setPixel:p atX:i % 4 y:i / 4];
    }
    CIImage *image = [[CIImage alloc] initWithBitmapImageRep:from];
    out(@"  extent %@", NSStringFromRect(image.extent));
    for (int empty = 0; empty < 2; empty++) {
        NSBitmapImageRep *to = make();
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:to];
        [image drawInRect:NSMakeRect(0, 0, 4, 4) fromRect:empty ? NSZeroRect : image.extent operation:NSCompositingOperationCopy fraction:1];
        [NSGraphicsContext restoreGraphicsState];
        out(@"  drawn %@", [NSData dataWithBytes:to.bitmapData length:to.bytesPerRow * 4]);
    }
}

int
main(void)
{
    @autoreleasepool {
        print_image();
        [NSApplication sharedApplication];
        menus();
        functions();
        detection();
        core_image();
    }
    return 0;
}
