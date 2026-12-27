/* SPDX-License-Identifier: MIT OR Apache-2.0
 * LocalAuthenticationEmbeddedUI: LAAuthenticationView's sizes and properties. No policy is
 * evaluated and there's no window, so nothing asks for a finger or a password. */
#import <AppKit/AppKit.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <LocalAuthenticationEmbeddedUI/LocalAuthenticationEmbeddedUI.h>
#import <objc/runtime.h>
#include <dlfcn.h>

static void show(NSString *title, LAAuthenticationView *v)
{
    printf("%s: frame %s, fitting %s, intrinsic %s\n", title.UTF8String, NSStringFromRect(v.frame).UTF8String,
        NSStringFromSize(v.fittingSize).UTF8String, NSStringFromSize(v.intrinsicContentSize).UTF8String);
    printf("  size %lu, translates %d, opaque %d, flipped %d, hidden %d, first responder %d, layer %d, tooltip %s, subviews %lu\n",
        (unsigned long)v.controlSize, v.translatesAutoresizingMaskIntoConstraints, v.opaque, v.flipped, v.hidden, v.acceptsFirstResponder,
        v.wantsLayer, v.toolTip.UTF8String ?: "none", v.subviews.count);
    for (NSLayoutConstraint *c in v.constraints)
        printf("  %s %ld %ld %s %ld x%g +%g @%g %d %s\n", c.firstItem == v ? "self" : "other", (long)c.firstAttribute, (long)c.relation,
            c.secondItem == v ? "self" : c.secondItem ? "other" : "nothing", (long)c.secondAttribute, c.multiplier, c.constant, c.priority, c.active,
            c.identifier.UTF8String ?: "");
}

int main(void)
{
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge void *)[LAAuthenticationView class], &info);
        printf("%s\n", info.dli_fname);
        LAContext *context = [LAContext new];
        LAAuthenticationView *v = [[LAAuthenticationView alloc] initWithContext:context];
        printf("superclass %s, context %d\n", class_getName(class_getSuperclass([LAAuthenticationView class])), v.context == context);
        show(@"plain", v);
        for (NSUInteger size = 0; size < 8; size++)
            show([NSString stringWithFormat:@"size %lu", size], [[LAAuthenticationView alloc] initWithContext:context controlSize:size]);
        show(@"huge", [[LAAuthenticationView alloc] initWithContext:context controlSize:NSUIntegerMax]);

        NSView *parent = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 200, 100)];
        [parent addSubview:v];
        [NSLayoutConstraint activateConstraints:@[
            [v.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor constant:10], [v.topAnchor constraintEqualToAnchor:parent.topAnchor constant:5]
        ]];
        [parent layoutSubtreeIfNeeded];
        show(@"in a view", v);
        [v removeFromSuperview];
        show(@"out of it", v);
        printf("two views, one context: %d\n", [[LAAuthenticationView alloc] initWithContext:context].context == v.context);
        context = nil;
        printf("keeps the context: %d\n", v.context != nil);
        v = nil;
    }
    return 0;
}
