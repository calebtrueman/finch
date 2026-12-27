/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-surface-sharing-test: an IOSurface that two processes have (pixels, seeds, use counts,
 * attachments, locks, a user that dies), and surfaces and images as layers' contents, whole and
 * in part. Compared with Apple's IOSurface and QuartzCore.
 */
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <QuartzCore/QuartzCore.h>
#include <mach/mach.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>

extern char **environ;
extern kern_return_t bootstrap_check_in(mach_port_t bootstrap, const char *name, mach_port_t *port);
extern kern_return_t bootstrap_look_up(mach_port_t bootstrap, const char *name, mach_port_t *port);

typedef struct {
    mach_msg_header_t head;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t port;
} Message;

static double now(void) { return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }
static void go(int fd) { write(fd, "x", 1); }
static void wait_for(int fd) { char c; read(fd, &c, 1); }

static NSString *
value(IOSurfaceRef s, CFStringRef key)
{
    return [CFBridgingRelease(IOSurfaceCopyValue(s, key)) description];
}

/* The process that makes the surface; each step waits for the other's. */
static int
maker(const char *service, int in, int out)
{
    mach_port_t to;
    if (bootstrap_look_up(bootstrap_port, service, &to)) return 1;
    IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @16, (id)kIOSurfaceHeight : @16, (id)kIOSurfaceBytesPerElement : @4});
    IOSurfaceSetValue(s, CFSTR("before"), CFSTR("yes"));
    Message m = {.head = {.msgh_bits = MACH_MSGH_BITS_SET(MACH_MSG_TYPE_COPY_SEND, 0, 0, MACH_MSGH_BITS_COMPLEX), .msgh_size = sizeof m, .msgh_remote_port = to},
                 .body = {1},
                 .port = {.name = IOSurfaceCreateMachPort(s), .disposition = MACH_MSG_TYPE_MOVE_SEND, .type = MACH_MSG_PORT_DESCRIPTOR}};
    mach_msg(&m.head, MACH_SEND_MSG, sizeof m, 0, 0, 0, 0);
    IOSurfaceIncrementUseCount(s);
    IOSurfaceLock(s, 0, NULL);
    ((int *)IOSurfaceGetBaseAddress(s))[0] = 7;
    IOSurfaceSetValue(s, CFSTR("after"), CFSTR("too"));
    go(out), wait_for(in);
    IOSurfaceUnlock(s, 0, NULL);
    go(out), wait_for(in);
    printf("there: seed %u, value %s\n", IOSurfaceGetSeed(s), value(s, CFSTR("back")).UTF8String);
    IOSurfaceDecrementUseCount(s);
    go(out), wait_for(in);
    IOSurfaceIncrementUseCount(s);
    IOSurfaceLock(s, 0, NULL);
    go(out), wait_for(in);
    raise(SIGKILL);
    return 0;
}

static void
two_processes(char *self)
{
    char service[64];
    mach_port_t from;
    snprintf(service, sizeof service, "org.finch.test.surface.%d", getpid());
    if (bootstrap_check_in(bootstrap_port, service, &from)) {
        printf("no service\n");
        return;
    }
    int a[2], b[2];
    pipe(a), pipe(b);
    char in[12], out[12];
    snprintf(in, sizeof in, "%d", b[0]), snprintf(out, sizeof out, "%d", a[1]);
    char *args[] = {self, service, in, out, NULL};
    pid_t pid;
    if (posix_spawn(&pid, self, NULL, NULL, args, environ)) return;
    struct {
        Message m;
        char trailer[64];
    } r;
    if (mach_msg(&r.m.head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof r, from, 10000, 0)) {
        printf("nothing came\n");
        return;
    }
    IOSurfaceRef s = IOSurfaceLookupFromMachPort(r.m.port.name);
    mach_port_deallocate(mach_task_self(), r.m.port.name);
    wait_for(a[0]);
    printf("here: pixel %d, in use %d, values %s %s\n", *(int *)IOSurfaceGetBaseAddress(s), IOSurfaceIsInUse(s), value(s, CFSTR("before")).UTF8String,
           value(s, CFSTR("after")).UTF8String);
    double t = now();
    kern_return_t k = IOSurfaceLock(s, 0, NULL);
    printf("locked there: lock %d, waited %d\n", k, now() - t > 0.1);
    IOSurfaceUnlock(s, 0, NULL);
    go(b[1]), wait_for(a[0]);
    printf("seed %u\n", IOSurfaceGetSeed(s));
    IOSurfaceSetValue(s, CFSTR("back"), CFSTR("from here"));
    go(b[1]), wait_for(a[0]);
    printf("given up there: in use %d\n", IOSurfaceIsInUse(s));
    go(b[1]), wait_for(a[0]);
    printf("used again: %d\n", IOSurfaceIsInUse(s));
    go(b[1]);
    waitpid(pid, NULL, 0);
    for (int i = 0; i < 100 && IOSurfaceIsInUse(s); i++) usleep(10000);
    t = now();
    k = IOSurfaceLock(s, 0, NULL);
    printf("its user killed: in use %d, lock %d, waited %d\n", IOSurfaceIsInUse(s), k, now() - t > 0.1);
    IOSurfaceUnlock(s, 0, NULL);
    printf("by the ID of one that isn't global: %d\n", IOSurfaceLookup(0x7e57ab1e) != NULL);
}

/* red, green over blue, yellow */
static IOSurfaceRef
quarters(void)
{
    IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @32, (id)kIOSurfaceHeight : @32, (id)kIOSurfaceBytesPerElement : @4,
                                                                 (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
    static const uint32_t c[] = {0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffff00};
    uint32_t *p = IOSurfaceGetBaseAddress(s);
    for (size_t y = 0; y < 32; y++)
        for (size_t x = 0; x < 32; x++) p[y * IOSurfaceGetBytesPerRow(s) / 4 + x] = c[y / 16 * 2 + x / 16];
    return s;
}

/* What a layer draws, in 8 x 8 squares seen at their middles. */
static void
draw(const char *name, CALayer *l)
{
    static uint32_t p[64 * 64];
    memset(p, 0, sizeof p);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(p, 64, 64, 8, 256, space, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    [l renderInContext:cg];
    CGContextRelease(cg);
    CGColorSpaceRelease(space);
    printf("%s:", name);
    for (int y = 4; y < 64; y += 8) {
        printf(" ");
        for (int x = 4; x < 64; x += 8) {
            uint32_t v = p[y * 64 + x];
            int r = (v >> 16 & 255) > 127, g = (v >> 8 & 255) > 127, b = (v & 255) > 127;
            printf("%c", v >> 24 < 128 ? '.' : r && g ? 'y' : r ? 'r' : g ? 'g' : b ? 'b' : 'k');
        }
    }
    printf("\n");
}

static void
contents(void)
{
    IOSurfaceRef s = quarters();
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(IOSurfaceGetBaseAddress(s), 32, 32, 8, IOSurfaceGetBytesPerRow(s), space,
                                            (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGImageRef image = CGBitmapContextCreateImage(cg);
    CGContextRelease(cg);
    CGColorSpaceRelease(space);
    for (int i = 0; i < 4; i++) {
        CALayer *l = [CALayer layer];
        l.geometryFlipped = i % 2;
        l.frame = CGRectMake(0, 0, 64, 64);
        l.contents = i / 2 ? (__bridge id)s : (__bridge id)image;
        printf("%s, %s\n", i / 2 ? "a surface" : "an image", i % 2 ? "flipped" : "not flipped");
        draw("  whole", l);
        l.contentsRect = CGRectMake(0, 0, 0.5, 0.5);
        draw("  a quarter", l);
        l.contentsRect = CGRectMake(0.25, 0.5, 0.5, 0.5);
        draw("  another", l);
        l.contentsRect = CGRectMake(-0.5, 0, 2, 1);
        draw("  more than there is", l);
        l.contentsRect = CGRectMake(0, 0.5, 1, 0.5);
        for (NSString *g in @[ kCAGravityTopLeft, kCAGravityBottomRight, kCAGravityCenter, kCAGravityResizeAspect, kCAGravityResizeAspectFill ]) {
            l.contentsGravity = g;
            draw([@"  half, " stringByAppendingString:g].UTF8String, l);
        }
    }
    CGImageRelease(image);
    CFRelease(s);
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (argc == 4) return maker(argv[1], atoi(argv[2]), atoi(argv[3]));
        two_processes(argv[0]);
        contents();
    }
    return 0;
}
