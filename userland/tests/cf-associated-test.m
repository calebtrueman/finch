// SPDX-License-Identifier: MIT OR Apache-2.0
// What the Objective-C runtime keeps about CF's objects goes when they do: associated objects are
// released, weak references are cleared, and an object made at the same address starts with neither.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <stdio.h>

@interface Told : NSObject { @public const char *name; } @end
@implementation Told
- (void)dealloc { printf("  %s: let go\n", name); [super dealloc]; }
@end

extern id objc_initWeak(id *location, id object);
extern id objc_loadWeak(id *location);
extern void objc_destroyWeak(id *location);

static char key;

static CFTypeRef make(int kind) {
    CFRunLoopSourceContext source = {0};
    CFRunLoopTimerContext timer = {0};
    switch (kind) {
    case 0: return CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    case 1: return CFDataCreateMutable(NULL, 0);
    case 2: return CFStringCreateMutable(NULL, 0);
    case 3: return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    case 4: return CFSetCreateMutable(NULL, 0, &kCFTypeSetCallBacks);
    case 5: return CFUUIDCreate(NULL);
    case 6: return CFRunLoopSourceCreate(NULL, 0, &source);
    case 7: return CFRunLoopTimerCreate(NULL, 0, 0, 0, 0, NULL, &timer);
    case 8: return CFAttributedStringCreateMutable(NULL, 0);
    case 9: return CFURLCreateWithString(NULL, CFSTR("https://example.com/"), NULL);
    case 10: return CFErrorCreate(NULL, kCFErrorDomainPOSIX, 2, NULL);
    case 11: return CFCharacterSetCreateMutable(NULL);
    case 12: return CFLocaleCreate(NULL, CFSTR("fr_FR"));
    case 13: return CFBagCreateMutable(NULL, 0, &kCFTypeBagCallBacks);
    default: return NULL;
    }
}

static const char *names[] = {"array", "data", "string", "dictionary", "set", "UUID", "run loop source", "timer",
    "attributed string", "URL", "error", "character set", "locale", "bag"};

int main(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    NSAutoreleasePool *outer = [NSAutoreleasePool new];
    for (int kind = 0; kind < 14; kind++) {
        printf("%s\n", names[kind]);
        id object = (id)make(kind);
        Told *told = [Told new];
        told->name = "associated";
        objc_setAssociatedObject(object, &key, told, OBJC_ASSOCIATION_RETAIN);
        [told release];
        id weak = nil;
        objc_initWeak(&weak, object);
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        printf("  weak reference there %d\n", objc_loadWeak(&weak) == object);
        [pool drain];
        CFRetain(object);
        CFRelease(object);
        printf("  released once of twice\n");
        CFRelease(object);
        printf("  released\n");
        pool = [NSAutoreleasePool new];
        printf("  weak reference gone %d\n", objc_loadWeak(&weak) == nil);
        [pool drain];
        objc_destroyWeak(&weak);
        // New objects, some at the address of the last, have nothing attached.
        int left = 0;
        for (int i = 0; i < 200; i++) {
            id next = (id)make(kind);
            if (objc_getAssociatedObject(next, &key)) left++;
            CFRelease(next);
        }
        printf("  new ones with something attached: %d\n", left);
    }
    // Constant objects can carry associated objects too, and are never freed.
    Told *told = [Told new];
    told->name = "on a constant string";
    objc_setAssociatedObject(@"constant", &key, told, OBJC_ASSOCIATION_RETAIN);
    [told release];
    printf("constant string has it %d\n", objc_getAssociatedObject(@"constant", &key) == told);
    objc_setAssociatedObject(@"constant", &key, nil, OBJC_ASSOCIATION_RETAIN);
    // One released from another thread while weak references are being read.
    __block int wrong = 0;
    for (int i = 0; i < 2000; i++) {
        id object = (id)CFDataCreateMutable(NULL, 0);
        id *weak = calloc(1, sizeof(id));
        objc_initWeak(weak, object);
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            NSAutoreleasePool *pool = [NSAutoreleasePool new];
            id found = objc_loadWeak(weak);
            if (found && CFGetTypeID(found) != CFDataGetTypeID()) wrong++;
            [pool drain];
            dispatch_semaphore_signal(done);
        });
        CFRelease(object);
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        dispatch_release(done);
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        if (objc_loadWeak(weak)) wrong++;
        [pool drain];
        objc_destroyWeak(weak);
        free(weak);
    }
    printf("read while released: wrong %d\n", wrong);
    [outer drain];
    return 0;
}
