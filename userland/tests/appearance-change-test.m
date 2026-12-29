/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The user's choice of Day or Night reaches apps that are running, as on macOS: the app and its windows say
 * another effectiveAppearance (and their observers hear it), views hear viewDidChangeEffectiveAppearance and draw
 * again, but for what has an appearance of its own.
 * (Finch-only: compare with appearance-change-test.expected)
 *
 *   finch-appearance-change-test FINCH-WINDOWSERVER
 */
#include "desktop-test.h"
#include <dlfcn.h>

@interface Pane : NSView
@end

static NSMutableString *heard;

@implementation Pane
- (void)viewDidChangeEffectiveAppearance { [heard appendFormat:@" %@", self.identifier]; }
- (void)drawRect:(NSRect)r
{
    [NSColor.textBackgroundColor set];
    NSRectFill(self.bounds);
}
@end

@interface Watcher : NSObject
@end

@implementation Watcher
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    [heard appendFormat:@" %s", object == NSApp ? "app" : "window"];
}
@end

static NSString *
name_of(id<NSAppearanceCustomization> a)
{
    return [a.effectiveAppearance.name stringByReplacingOccurrencesOfString:@"NSAppearanceName" withString:@""];
}

static void
run(double seconds)
{
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

/* How light the middle of a window is on the screen, 0 to 255. */
static int
light(NSWindow *w)
{
    NSRect f = w.frame, s = w.screen.frame;
    CGImageRef im = FWSCopyScreenImage();
    double scale = CGImageGetWidth(im) / s.size.width;
    CGImageRef part = CGImageCreateWithImageInRect(im, CGRectMake(NSMidX(f) * scale, (s.size.height - NSMidY(f)) * scale, 1, 1));
    uint8_t p[4] = {0};
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(p, 1, 1, 8, 4, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextDrawImage(c, CGRectMake(0, 0, 1, 1), part);
    CGContextRelease(c);
    CGColorSpaceRelease(rgb);
    CGImageRelease(part);
    CGImageRelease(im);
    return (p[0] + p[1] + p[2]) / 3;
}

static void
say(const char *when, NSWindow *w, NSWindow *own)
{
    printf("%s: the app %s, its window %s, one with its own %s; drawn %s and %s; heard:%s\n", when, name_of(NSApp).UTF8String, name_of(w).UTF8String,
           name_of(own).UTF8String, light(w) > 128 ? "light" : "dark", light(own) > 128 ? "light" : "dark", heard.UTF8String);
    [heard setString:@""];
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        if (argc < 2)
            return 2;
        pid_t server = start_desktop(argv[1]);
        void *sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        void (*set)(bool) = (void (*)(bool))dlsym(sky, "SLSSetAppearanceThemeLegacy");
        bool (*get)(void) = (bool (*)(void))dlsym(sky, "SLSGetAppearanceThemeLegacy");
        /* (before anything is set: it must be Finch's, whose preferences are the temporary home's) */
        Dl_info info = {0};
        if (!set || !get || !dladdr((void *)set, &info) || !dlsym(sky, "SLSHWCaptureWindowListInRect") ||
            (!strstr(info.dli_fname, "build/root") && access("/etc/finch", F_OK) != 0)) {
            printf("not Finch's SkyLight\n");
            kill(server, SIGTERM);
            return 1;
        }
        heard = [NSMutableString new];
        [NSApplication sharedApplication];
        [NSApp finishLaunching];
        NSWindow *w[2];
        for (int i = 0; i < 2; i++) {
            w[i] = [[NSWindow alloc] initWithContentRect:NSMakeRect(60 + 320 * i, 200, 260, 160) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
            w[i].releasedWhenClosed = NO;
            Pane *p = [Pane new], *sub = [[Pane alloc] initWithFrame:NSMakeRect(0, 0, 20, 20)];
            p.identifier = i ? @"own" : @"pane";
            sub.identifier = i ? @"own-sub" : @"sub";
            [p addSubview:sub];
            w[i].contentView = p;
            if (i)
                w[i].appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
            [w[i] orderFront:nil];
        }
        Watcher *watcher = [Watcher new];
        [NSApp addObserver:watcher forKeyPath:@"effectiveAppearance" options:0 context:NULL];
        [w[0] addObserver:watcher forKeyPath:@"effectiveAppearance" options:0 context:NULL];
        run(1);
        [heard setString:@""];
        say("at first", w[0], w[1]);
        for (int i = 0; i < 2; i++) {
            set(!i);
            for (int k = 0; k < 200 && !heard.length; k++)
                run(0.05);
            run(1);
            printf("chosen: %s, in the preferences %s\n", get() ? "Night" : "Day",
                   [([[NSUserDefaults new] persistentDomainForName:NSGlobalDomain][@"AppleInterfaceStyle"] ?: @"nothing") UTF8String]);
            say(i ? "Day again" : "Night", w[0], w[1]);
        }
        set(false);
        run(1);
        say("the same again", w[0], w[1]);
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        run(1);
        say("the app's own is Night", w[0], w[1]);
        set(true);
        run(1);
        say("the user's too", w[0], w[1]);
        NSApp.appearance = nil;
        run(1);
        say("the app's own is gone", w[0], w[1]);
        kill(server, SIGTERM);
        [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
    }
    return 0;
}
