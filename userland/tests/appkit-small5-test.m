/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Small public parts of AppKit: the spell checker's correction indicator, colours from NeXT archives, glyphs shown
   through a layout manager with an affine transform, and CloudKit shares in item providers; compared with Apple's. */
#import <AppKit/AppKit.h>
#import <CloudKit/CloudKit.h>
#include <dlfcn.h>

#define P(...) printf("%s\n", [NSString stringWithFormat:__VA_ARGS__].UTF8String)

static void
spin(double seconds)
{
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static void
correction_indicator(void)
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(300, 300, 400, 200) styleMask:NSWindowStyleMaskTitled
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.alphaValue = .01;
    NSTextView *t = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 400, 200)];
    [w.contentView addSubview:t];
    t.string = @"teh word";
    [w orderFront:nil];
    NSSpellChecker *checker = NSSpellChecker.sharedSpellChecker;
    NSRect r = NSMakeRect(20, 20, 30, 15);
    [checker dismissCorrectionIndicatorForView:t];
    for (NSInteger type = 0; type < 3; type++) {
        P(@"indicator of type %ld", (long)type);
        [checker showCorrectionIndicatorOfType:type primaryString:@"the" alternativeStrings:@[ @"tech", @"ten" ] forStringInRect:r view:t
                             completionHandler:^(NSString *s) { P(@"  accepted %@", s); }];
        spin(.3);
        if (type == 1) {
            [checker showCorrectionIndicatorOfType:0 primaryString:@"new" alternativeStrings:@[] forStringInRect:r view:t
                                 completionHandler:^(NSString *s) { P(@"  the second accepted %@", s); }];
            spin(.3);
        }
        [checker dismissCorrectionIndicatorForView:t];
        P(@"  dismissed");
        spin(.3);
    }
    P(@"%@", t.string);
}

/* An old archive that holds one colour, of a kind and with or without alpha. */
@interface OldColor : NSCoder {
@public
    int kind, alpha, count;
    NSMutableString *asked;
}
@end
@implementation OldColor
- (void)decodeValueOfObjCType:(const char *)type at:(void *)data size:(NSUInteger)size
{
    static const unsigned short parts[] = { 13107, 26214, 39321, 52428, 60000, 7 };
    BOOL first = count == 0 && ![asked containsString:@"s"];
    [asked appendFormat:@"%s ", type];
    if (*type == 's') *(unsigned short *)data = parts[count++ % 6];
    else if (*type == 'c') *(char *)data = (char)(first ? kind : alpha);
    else if (*type == '@') *(void **)data = NULL;
    else memset(data, 0, size);
}
- (void)decodeValueOfObjCType:(const char *)type at:(void *)data { [self decodeValueOfObjCType:type at:data size:0]; }
- (NSInteger)versionForClassName:(NSString *)name { return 1; }
- (BOOL)allowsKeyedCoding { return NO; }
- (void *)decodeBytesWithReturnedLength:(NSUInteger *)n { *n = 0; return NULL; }
@end

static void
old_colors(void)
{
    for (int kind = -3; kind < 12; kind++)
        for (int alpha = 0; alpha < 2; alpha++) {
            OldColor *c = [[OldColor alloc] init];
            c->kind = kind;
            c->alpha = alpha;
            c->asked = [NSMutableString string];
            @try {
                NSColor *color = [c decodeNXColor];
                P(@"old colour %d %d: %@", kind, alpha, color);
            } @catch (NSException *e) {
                P(@"old colour %d %d: %@", kind, alpha, e.name);
            }
        }
}

@interface Manager : NSLayoutManager
@end
@implementation Manager
- (void)showCGGlyphs:(const CGGlyph *)g positions:(const CGPoint *)p count:(NSInteger)n font:(NSFont *)f textMatrix:(CGAffineTransform)m
          attributes:(NSDictionary *)a inContext:(CGContextRef)c
{
    P(@"shows %ld with %g %g %g %g %g %g", (long)n, m.a, m.b, m.c, m.d, m.tx, m.ty);
    [super showCGGlyphs:g positions:p count:n font:f textMatrix:m attributes:a inContext:c];
}
@end

static void
glyphs(void)
{
    NSBitmapImageRep *r = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:100 pixelsHigh:30 bitsPerSample:8 samplesPerPixel:4
                                                                    hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
                                                                 bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *g = [NSGraphicsContext graphicsContextWithBitmapImageRep:r];
    NSGraphicsContext.currentContext = g;
    CGGlyph q[2] = { 40, 41 };
    NSPoint at[2] = { { 5, 5 }, { 15, 5 } };
    NSAffineTransform *m = [NSAffineTransform transform];
    [[NSFont fontWithName:@"Menlo" size:12] setInContext:g]; /* (as a layout manager does before it shows any) */
    [[[Manager alloc] init] showCGGlyphs:q positions:at count:2 font:[NSFont fontWithName:@"Menlo" size:12] matrix:m
                              attributes:@{ NSForegroundColorAttributeName : NSColor.redColor } inContext:g];
    BOOL ink = NO;
    for (NSInteger i = 0; i < r.bytesPerRow * r.pixelsHigh; i++)
        ink |= r.bitmapData[i] != 0;
    P(@"ink %d", ink);
}

static void
cloud_shares(void)
{
    NSItemProvider *p = [[NSItemProvider alloc] init];
    [p registerCloudKitShareWithPreparationHandler:^(void (^done)(CKShare *, CKContainer *, NSError *)) {
        P(@"prepares");
        done(nil, nil, [NSError errorWithDomain:@"x" code:3 userInfo:nil]);
    }];
    P(@"registered %@", p.registeredTypeIdentifiers);
    for (NSString *t in p.registeredTypeIdentifiers) {
        P(@"%d", [p hasItemConformingToTypeIdentifier:t]);
        dispatch_semaphore_t s = dispatch_semaphore_create(0);
        [p loadDataRepresentationForTypeIdentifier:t completionHandler:^(NSData *d, NSError *e) {
            P(@"%@ %@ %ld", d, e.domain, (long)e.code);
            dispatch_semaphore_signal(s);
        }];
        dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
    }
}

/* A window's limits: of the four ways to say how its size may change, the last one set is the one it has. */
static void
window_limits(void)
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 300, 200)
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                                backing:NSBackingStoreBuffered defer:YES];
    w.releasedWhenClosed = NO;
    void (^say)(const char *) = ^(const char *what) {
      NSSize all[] = {w.aspectRatio, w.contentAspectRatio, w.resizeIncrements, w.contentResizeIncrements,
                      w.minSize, w.contentMinSize, w.maxSize, w.contentMaxSize};
      printf("%s:", what);
      for (int i = 0; i < 8; i++)
          printf(" %gx%g", all[i].width, all[i].height);
      printf("\n");
    };
    say("new");
    w.aspectRatio = NSMakeSize(3, 2), say("aspect ratio");
    w.resizeIncrements = NSMakeSize(10, 20), say("then increments");
    w.contentAspectRatio = NSMakeSize(4, 3), say("then the content's ratio");
    w.contentResizeIncrements = NSMakeSize(5, 6), say("then the content's increments");
    w.aspectRatio = NSZeroSize, say("then no ratio");
    w.minSize = NSMakeSize(200, 150), say("least");
    w.contentMinSize = NSMakeSize(100, 90), say("the content's least");
    w.contentMaxSize = NSMakeSize(500, 400), say("the content's most");
    w.maxSize = NSMakeSize(600, 450), say("most");
    w.minSize = NSMakeSize(400, 400);
    printf("a frame under the least stays: %s\n", NSStringFromRect(w.frame).UTF8String);
    printf("live resize: %d %d, keeps content %d\n", w.inLiveResize, w.contentView.inLiveResize, w.preservesContentDuringLiveResize);
    w.preservesContentDuringLiveResize = NO;
    printf("keeps content %d\n", w.preservesContentDuringLiveResize);
}

int main(void)
{
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge const void *)[NSView class], &info);
        printf("%s\n", info.dli_fname);
        [NSApplication sharedApplication];
        window_limits();
        correction_indicator();
        old_colors();
        glyphs();
        cloud_shares();
    }
    return 0;
}
